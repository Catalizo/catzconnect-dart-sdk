// End-to-end encrypted ("sealed") push, shown in every app state.
//
// The server sends a sealed push as
//   - Android / web: a high-priority DATA-ONLY message
//       {"catz_v": "1", "catz_sealed": "<base64 crypto_box_seal>", "catz_id": "<uuid>"}
//     The system shows nothing by itself, so the app opens the box and shows
//     the notification: CatzPush in the foreground (FirebaseMessaging.onMessage)
//     and catzPushBackgroundHandler in the background or when terminated
//     (FirebaseMessaging.onBackgroundMessage).
//   - iOS: an ALERT whose only visible text is the project's neutral fallback
//     title, with mutable-content: 1 and the same data keys. The Notification
//     Service Extension (ios_extension/) opens the box and replaces the
//     content before iOS shows it, in the background and when terminated. In
//     the foreground CatzPush shows it with flutter_local_notifications.
//
// Taps arrive from flutter_local_notifications (notifications CatzPush
// showed) and from FirebaseMessaging.onMessageOpenedApp / getInitialMessage
// (iOS notifications the extension showed); both become a CatzPushTap.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show DartPluginRegistrant;

import 'package:firebase_messaging/firebase_messaging.dart'
    show AuthorizationStatus, FirebaseMessaging, NotificationSettings, RemoteMessage;
import 'package:flutter/foundation.dart' show TargetPlatform, debugPrint, defaultTargetPlatform, kIsWeb;
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show
        AndroidFlutterLocalNotificationsPlugin,
        AndroidInitializationSettings,
        AndroidNotificationChannel,
        AndroidNotificationDetails,
        BigPictureStyleInformation,
        BigTextStyleInformation,
        ByteArrayAndroidBitmap,
        DarwinInitializationSettings,
        DarwinNotificationAttachment,
        DarwinNotificationDetails,
        FlutterLocalNotificationsPlugin,
        Importance,
        InitializationSettings,
        NotificationAppLaunchDetails,
        NotificationDetails,
        NotificationResponse,
        Priority,
        StyleInformation;
import 'package:flutter_secure_storage/flutter_secure_storage.dart'
    show FlutterSecureStorage, IOSOptions, KeychainAccessibility;

import '../core/errors.dart';
import '../push.dart';
import 'image_fetch_stub.dart' if (dart.library.io) 'image_fetch_io.dart' as img;
import 'key_store.dart';

/// How [CatzPush] shows a sealed notification.
///
/// The options given to [CatzPush.init] are saved on the device, so the
/// background handler ([catzPushBackgroundHandler]) uses the same ones.
class CatzPushNotificationOptions {
  /// Notification settings; every value has a default.
  const CatzPushNotificationOptions({
    this.androidChannelId = defaultAndroidChannelId,
    this.androidChannelName = defaultAndroidChannelName,
    this.androidChannelDescription,
    this.androidSmallIcon = defaultAndroidSmallIcon,
    this.androidHighImportance = true,
    this.showImages = true,
    this.maxImageBytes = defaultMaxImageBytes,
    this.imageTimeout = defaultImageTimeout,
    this.showInForeground = true,
  });

  /// Restores options from [toJson]'s output; missing values take their
  /// defaults.
  factory CatzPushNotificationOptions.fromJson(Map<String, dynamic> json) {
    String str(String k, String d) {
      final Object? v = json[k];
      return v is String && v.isNotEmpty ? v : d;
    }

    bool flag(String k) {
      final Object? v = json[k];
      return v is bool ? v : true;
    }

    int number(String k, int d) {
      final Object? v = json[k];
      return v is int && v > 0 ? v : d;
    }

    final Object? description = json['androidChannelDescription'];
    return CatzPushNotificationOptions(
      androidChannelId: str('androidChannelId', defaultAndroidChannelId),
      androidChannelName: str('androidChannelName', defaultAndroidChannelName),
      androidChannelDescription: description is String && description.isNotEmpty ? description : null,
      androidSmallIcon: str('androidSmallIcon', defaultAndroidSmallIcon),
      androidHighImportance: flag('androidHighImportance'),
      showImages: flag('showImages'),
      maxImageBytes: number('maxImageBytes', defaultMaxImageBytes),
      imageTimeout: Duration(milliseconds: number('imageTimeoutMs', defaultImageTimeout.inMilliseconds)),
      showInForeground: flag('showInForeground'),
    );
  }

  /// The default Android notification channel id.
  static const String defaultAndroidChannelId = 'catz_push';

  /// The default Android notification channel name (shown in the system
  /// settings).
  static const String defaultAndroidChannelName = 'Notifications';

  /// The default small icon: the launcher icon. Use a white-on-transparent
  /// drawable (for example `@drawable/ic_notification`) for a proper status
  /// bar icon.
  static const String defaultAndroidSmallIcon = '@mipmap/ic_launcher';

  /// The default largest image downloaded for a notification: 1 MiB.
  static const int defaultMaxImageBytes = 1024 * 1024;

  /// The default time allowed for an image download.
  static const Duration defaultImageTimeout = Duration(seconds: 8);

  /// The Android notification channel the notifications are posted to. It
  /// is created on first use; a channel's settings cannot be changed after
  /// that, so use a new id to change [androidHighImportance].
  final String androidChannelId;

  /// The channel's name in the Android system settings.
  final String androidChannelName;

  /// The channel's description in the Android system settings.
  final String? androidChannelDescription;

  /// The Android small icon resource (`@mipmap/…` or `@drawable/…`).
  final String androidSmallIcon;

  /// Heads-up notifications on Android (channel importance high, priority
  /// high). `false` uses the default importance.
  final bool androidHighImportance;

  /// Downloads the notification's `image` (https only) and shows it: a big
  /// picture on Android, an attachment on iOS. The notification is shown
  /// without it when the download fails.
  final bool showImages;

  /// The largest image downloaded, in bytes.
  final int maxImageBytes;

  /// The time allowed for the image download.
  final Duration imageTimeout;

  /// Shows sealed notifications that arrive while the app is in the
  /// foreground. `false` leaves them to your own `FirebaseMessaging.onMessage`
  /// handler.
  final bool showInForeground;

  /// These options as JSON, for [CatzPushNotificationOptions.fromJson].
  Map<String, dynamic> toJson() => <String, dynamic>{
        'androidChannelId': androidChannelId,
        'androidChannelName': androidChannelName,
        'androidChannelDescription': ?androidChannelDescription,
        'androidSmallIcon': androidSmallIcon,
        'androidHighImportance': androidHighImportance,
        'showImages': showImages,
        'maxImageBytes': maxImageBytes,
        'imageTimeoutMs': imageTimeout.inMilliseconds,
        'showInForeground': showInForeground,
      };

  @override
  String toString() => 'CatzPushNotificationOptions(${toJson()})';
}

/// The user tapped a sealed notification.
class CatzPushTap {
  /// A tap on a notification with [link] and [data].
  const CatzPushTap({this.link, this.data = const <String, String>{}, this.messageId, this.launchedApp = false});

  /// The notification's `link` (from `send()`), when it had one: open it.
  final String? link;

  /// The notification's `data` (from `send()`).
  final Map<String, String> data;

  /// The message id (`catz_id`), for `catz.pushDevices.opened(messageId: …)`.
  final String? messageId;

  /// True when the tap started the app (it was not running).
  final bool launchedApp;

  @override
  String toString() => 'CatzPushTap(link: $link, data: $data, messageId: $messageId, launchedApp: $launchedApp)';
}

/// Shows end-to-end encrypted ("sealed") Catz Connect notifications in
/// every app state, and reports taps.
///
/// ```dart
/// Future<void> main() async {
///   WidgetsFlutterBinding.ensureInitialized();
///   await Firebase.initializeApp();
///   FirebaseMessaging.onBackgroundMessage(catzPushBackgroundHandler);
///   final DeviceKeys keys = await CatzPush.init(
///     keyStore: const CatzPushKeyStore(iosAccessGroup: 'group.com.example.app'),
///     onTap: (CatzPushTap tap) => openLink(tap.link),
///   );
///   await CatzPush.requestPermission();
///   // send keys.publicKey to your backend with the FCM token
///   runApp(const MyApp());
/// }
/// ```
///
/// Android and iOS only; on other platforms [init] throws an
/// [UnsupportedError] and the background handler does nothing. On iOS the
/// background and terminated states need the Notification Service Extension
/// in `ios_extension/` (see the README).
abstract final class CatzPush {
  static final StreamController<CatzPushTap> _taps = StreamController<CatzPushTap>.broadcast();
  static final List<StreamSubscription<RemoteMessage>> _subscriptions = <StreamSubscription<RemoteMessage>>[];
  static DeviceKeys? _keys;
  static CatzPushNotificationOptions _options = const CatzPushNotificationOptions();
  static void Function(CatzPushTap tap)? _onTap;
  static CatzPushTap? _launchTap;
  static Future<void>? _localReady;
  static bool _listening = false;

  /// Taps on sealed notifications, while the app runs. A tap that launched
  /// the app is delivered to `onTap` and kept in [launchTap]; listen here for
  /// the later ones.
  static Stream<CatzPushTap> get taps => _taps.stream;

  /// The tap that launched the app, if one did (set by [init]).
  static CatzPushTap? get launchTap => _launchTap;

  /// The keys [init] loaded, created or was given.
  static DeviceKeys? get keys => _keys;

  /// True for a Catz Connect sealed push (`catz_v` "1" with `catz_sealed`):
  /// pass it a `RemoteMessage.data`. Other messages (yours, call ringing)
  /// are not touched by [CatzPush].
  static bool isCatzMessage(Map<String, dynamic>? data) => isSealedPush(data);

  /// Sets up sealed notifications in the foreground and taps, and returns
  /// this device's keys — send `publicKey` to your backend with the FCM
  /// token (as `device_key`).
  ///
  /// - [keys]: this device's keys. When `null`, the keys stored in
  ///   [keyStore] are used, or a new pair is generated and stored. Keys
  ///   given here are saved to [keyStore] too, because the background
  ///   handler and the iOS extension read them from there.
  /// - [keyStore]: where the keys live. On iOS give it the keychain access
  ///   group the extension shares.
  /// - [options]: channel, icon and image settings; saved for the
  ///   background handler.
  /// - [onTap]: called for every tap on a sealed notification, including the
  ///   one that launched the app (before [init] returns). Also see [taps].
  /// - [initializeLocalNotifications]: `false` when your app initialises
  ///   flutter_local_notifications itself (it has a single tap callback);
  ///   then forward responses with [handleNotificationResponse].
  ///
  /// Call it after `Firebase.initializeApp()`. Calling it again updates the
  /// keys, options and [onTap].
  static Future<DeviceKeys> init({
    DeviceKeys? keys,
    CatzPushKeyStore keyStore = const CatzPushKeyStore(),
    CatzPushNotificationOptions options = const CatzPushNotificationOptions(),
    void Function(CatzPushTap tap)? onTap,
    bool initializeLocalNotifications = true,
  }) async {
    if (!_supported) {
      throw UnsupportedError('CatzPush runs on Android and iOS. Elsewhere use openPushPayload.');
    }
    final DeviceKeys k;
    if (keys != null) {
      await keyStore.save(keys);
      k = keys;
    } else {
      k = await keyStore.loadOrCreate();
    }
    await _CatzPushConfig(keyStore: keyStore, options: options).save();
    _keys = k;
    _options = options;
    _onTap = onTap;

    final FlutterLocalNotificationsPlugin plugin = FlutterLocalNotificationsPlugin();
    if (initializeLocalNotifications) {
      await plugin.initialize(
        settings: _initializationSettings(options),
        onDidReceiveNotificationResponse: (NotificationResponse r) {
          handleNotificationResponse(r);
        },
      );
    }
    // With initializeLocalNotifications: false the app initialises the plugin.
    _localReady = Future<void>.value();
    await _createChannel(options);

    if (!_listening) {
      _listening = true;
      _subscriptions
        ..add(FirebaseMessaging.onMessage.listen((RemoteMessage m) {
          if (_options.showInForeground && isSealedPush(m.data)) unawaited(_showQuietly(m.data));
        }))
        ..add(FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage m) {
          unawaited(_remoteOpened(m, launchedApp: false));
        }));

      final RemoteMessage? initial = await FirebaseMessaging.instance.getInitialMessage();
      if (initial != null) await _remoteOpened(initial, launchedApp: true);

      if (initializeLocalNotifications) {
        final NotificationAppLaunchDetails? details = await plugin.getNotificationAppLaunchDetails();
        final NotificationResponse? response = details?.notificationResponse;
        if (details != null && details.didNotificationLaunchApp && response != null) {
          handleNotificationResponse(response, launchedApp: true);
        }
      }
    }
    return k;
  }

  /// Asks for permission to show notifications (iOS, Android 13+) through
  /// `FirebaseMessaging.requestPermission`. True when granted (or
  /// provisional on iOS).
  static Future<bool> requestPermission() async {
    final NotificationSettings s = await FirebaseMessaging.instance.requestPermission();
    return s.authorizationStatus == AuthorizationStatus.authorized ||
        s.authorizationStatus == AuthorizationStatus.provisional;
  }

  /// Opens a sealed message's [data] with the keys from [init] and shows it.
  /// Returns false when [data] is not a sealed push or cannot be opened (for
  /// example it was sealed to another key). For apps that route
  /// `FirebaseMessaging.onMessage` themselves
  /// (`CatzPushNotificationOptions.showInForeground: false`).
  ///
  /// Throws a [StateError] before [init].
  static Future<bool> show(Map<String, dynamic> data) async {
    final DeviceKeys? k = _keys;
    if (k == null) throw StateError('Call CatzPush.init() first');
    if (!isSealedPush(data)) return false;
    return _display(data, k, _options);
  }

  /// Shows a sealed message that arrived in the background (Android; on iOS
  /// the Notification Service Extension does this). Returns false, doing
  /// nothing, for messages that are not Catz Connect sealed pushes, so you
  /// can call it first from your own background handler:
  ///
  /// ```dart
  /// @pragma('vm:entry-point')
  /// Future<void> onBackground(RemoteMessage m) async {
  ///   if (await CatzPush.handleBackground(m)) return;
  ///   // your messages
  /// }
  /// ```
  ///
  /// Reads the key store and options [init] saved on the device.
  static Future<bool> handleBackground(RemoteMessage message) => handleBackgroundData(message.data);

  /// [handleBackground] for a message's `data` map.
  static Future<bool> handleBackgroundData(Map<String, dynamic> data) async {
    if (!isSealedPush(data) || !_supported) return false;
    // Background isolates register Dart-side plugin implementations here.
    DartPluginRegistrant.ensureInitialized();
    DeviceKeys? k = _keys;
    CatzPushNotificationOptions options = _options;
    if (k == null) {
      final _CatzPushConfig config = await _CatzPushConfig.load();
      options = config.options;
      k = await config.keyStore.load();
    }
    if (k == null) {
      debugPrint('CatzPush: no device keys stored; call CatzPush.init() in the app first');
      return false;
    }
    return _display(data, k, options);
  }

  /// Turns a flutter_local_notifications response into a [CatzPushTap] and
  /// delivers it (to `onTap` and [taps]). Returns false for notifications
  /// [CatzPush] did not show. Call it from your own
  /// `onDidReceiveNotificationResponse` when you passed
  /// `initializeLocalNotifications: false` to [init]; with [launchedApp] for
  /// the response from `getNotificationAppLaunchDetails`.
  static bool handleNotificationResponse(NotificationResponse response, {bool launchedApp = false}) {
    final CatzPushTap? tap = _tapFromPayload(response.payload, launchedApp: launchedApp);
    if (tap == null) return false;
    _deliver(tap);
    return true;
  }

  /// Stops listening to Firebase Messaging and forgets the keys (they stay
  /// in the key store). The background handler keeps working.
  static Future<void> dispose() async {
    for (final StreamSubscription<RemoteMessage> s in _subscriptions) {
      await s.cancel();
    }
    _subscriptions.clear();
    _listening = false;
    _keys = null;
    _onTap = null;
  }

  // ── internals ──

  static bool get _supported =>
      !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

  static InitializationSettings _initializationSettings(CatzPushNotificationOptions o) => InitializationSettings(
        android: AndroidInitializationSettings(o.androidSmallIcon),
        // Permission is asked by requestPermission (Firebase Messaging).
        iOS: const DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      );

  static Future<void> _ensureLocalNotifications(CatzPushNotificationOptions o) {
    final Future<void> f = _localReady ??= () async {
      await FlutterLocalNotificationsPlugin().initialize(settings: _initializationSettings(o));
      await _createChannel(o);
    }();
    return f.catchError((Object e, StackTrace st) {
      _localReady = null;
      Error.throwWithStackTrace(e, st);
    });
  }

  static Future<void> _createChannel(CatzPushNotificationOptions o) async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    await FlutterLocalNotificationsPlugin()
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(AndroidNotificationChannel(
          o.androidChannelId,
          o.androidChannelName,
          description: o.androidChannelDescription,
          importance: o.androidHighImportance ? Importance.high : Importance.defaultImportance,
        ));
  }

  static Future<void> _showQuietly(Map<String, dynamic> data) async {
    final DeviceKeys? k = _keys;
    if (k == null) return;
    try {
      await _display(data, k, _options);
    } on Object catch (e) {
      debugPrint('CatzPush: notification not shown: $e');
    }
  }

  static Future<bool> _display(Map<String, dynamic> data, DeviceKeys keys, CatzPushNotificationOptions o) async {
    final PushContent content;
    try {
      content = await openPushPayload(data, keys);
    } on CatzException catch (e) {
      debugPrint('CatzPush: ${e.message}');
      return false;
    }
    await _ensureLocalNotifications(o);

    final Object? rawId = data['catz_id'];
    final String? messageId = rawId is String && rawId.isNotEmpty ? rawId : null;
    final int id = _notificationId(messageId);
    final bool ios = defaultTargetPlatform == TargetPlatform.iOS;

    ({Uint8List bytes, String extension})? image;
    final String? imageUrl = content.image;
    if (o.showImages && imageUrl != null && imageUrl.isNotEmpty) {
      image = await img.fetchPushImage(imageUrl, maxBytes: o.maxImageBytes, timeout: o.imageTimeout);
      // iOS attachments take JPEG, PNG and GIF images.
      if (ios && image != null && !<String>['jpg', 'png', 'gif'].contains(image.extension)) image = null;
    }

    String? attachmentPath;
    if (ios && image != null) {
      attachmentPath = await img.writePushImage(image.bytes, 'catz_push_$id.${image.extension}');
    }

    final String payload = _tapPayload(content, messageId);
    NotificationDetails details(bool withImage) {
      final ({Uint8List bytes, String extension})? picture = withImage ? image : null;
      final StyleInformation style = picture != null
          ? BigPictureStyleInformation(
              ByteArrayAndroidBitmap(picture.bytes),
              contentTitle: content.title,
              summaryText: content.body,
              hideExpandedLargeIcon: true,
            )
          : BigTextStyleInformation(content.body, contentTitle: content.title);
      final String? path = withImage ? attachmentPath : null;
      return NotificationDetails(
        android: AndroidNotificationDetails(
          o.androidChannelId,
          o.androidChannelName,
          channelDescription: o.androidChannelDescription,
          importance: o.androidHighImportance ? Importance.high : Importance.defaultImportance,
          priority: o.androidHighImportance ? Priority.high : Priority.defaultPriority,
          styleInformation: style,
          largeIcon: picture != null ? ByteArrayAndroidBitmap(picture.bytes) : null,
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentBanner: true,
          presentList: true,
          presentSound: true,
          attachments: path != null ? <DarwinNotificationAttachment>[DarwinNotificationAttachment(path)] : null,
        ),
      );
    }

    final FlutterLocalNotificationsPlugin plugin = FlutterLocalNotificationsPlugin();
    try {
      await plugin.show(
          id: id, title: content.title, body: content.body, notificationDetails: details(true), payload: payload);
    } on Object catch (e) {
      if (image == null) rethrow;
      // An image the platform refuses must not cost the notification.
      debugPrint('CatzPush: image not shown: $e');
      await plugin.show(
          id: id, title: content.title, body: content.body, notificationDetails: details(false), payload: payload);
    }
    return true;
  }

  static Future<void> _remoteOpened(RemoteMessage m, {required bool launchedApp}) async {
    if (!isSealedPush(m.data)) return;
    final Object? rawId = m.data['catz_id'];
    final String? messageId = rawId is String && rawId.isNotEmpty ? rawId : null;
    PushContent? content;
    final DeviceKeys? k = _keys;
    if (k != null) {
      try {
        content = await openPushPayload(m.data, k);
      } on CatzException catch (e) {
        debugPrint('CatzPush: ${e.message}');
      }
    }
    _deliver(CatzPushTap(
      link: content?.link,
      data: content?.data ?? const <String, String>{},
      messageId: messageId,
      launchedApp: launchedApp,
    ));
  }

  static void _deliver(CatzPushTap tap) {
    if (tap.launchedApp) _launchTap = tap;
    final void Function(CatzPushTap tap)? cb = _onTap;
    if (cb != null) {
      try {
        cb(tap);
      } on Object catch (e) {
        debugPrint('CatzPush: onTap threw: $e');
      }
    }
    _taps.add(tap);
  }

  static String _tapPayload(PushContent c, String? messageId) => jsonEncode(<String, dynamic>{
        'catz': 1,
        'link': ?c.link,
        'data': c.data,
        'id': ?messageId,
      });

  static CatzPushTap? _tapFromPayload(String? payload, {required bool launchedApp}) {
    if (payload == null || payload.isEmpty) return null;
    final Object? parsed;
    try {
      parsed = jsonDecode(payload);
    } on FormatException {
      return null;
    }
    if (parsed is! Map || parsed['catz'] != 1) return null;
    final Object? link = parsed['link'];
    final Object? id = parsed['id'];
    final Object? rawData = parsed['data'];
    final Map<String, String> data = <String, String>{};
    if (rawData is Map) {
      rawData.forEach((Object? k, Object? v) {
        if (k != null && v != null) data[k.toString()] = v.toString();
      });
    }
    return CatzPushTap(
      link: link is String && link.isNotEmpty ? link : null,
      data: data,
      messageId: id is String && id.isNotEmpty ? id : null,
      launchedApp: launchedApp,
    );
  }

  /// A stable notification id from the message id (FNV-1a, 31 bits), so a
  /// message delivered twice replaces itself; a time-based id without one.
  static int _notificationId(String? messageId) {
    if (messageId == null) return DateTime.now().millisecondsSinceEpoch & 0x7fffffff;
    int h = 0x811c9dc5;
    for (final int unit in messageId.codeUnits) {
      h ^= unit;
      h = (h * 0x01000193) & 0xffffffff;
    }
    return h & 0x7fffffff;
  }
}

/// The background handler for sealed notifications. Register it before
/// `runApp`:
///
/// ```dart
/// FirebaseMessaging.onBackgroundMessage(catzPushBackgroundHandler);
/// ```
///
/// It opens sealed Catz Connect messages with the keys [CatzPush.init]
/// stored and shows them; every other message is ignored. With a background
/// handler of your own, call [CatzPush.handleBackground] from it instead.
@pragma('vm:entry-point')
Future<void> catzPushBackgroundHandler(RemoteMessage message) async {
  try {
    await CatzPush.handleBackground(message);
  } on Object catch (e) {
    debugPrint('CatzPush: background notification not shown: $e');
  }
}

/// The key store and notification options [CatzPush.init] used, saved for
/// the background isolate (it has no other way to learn them). Not secret;
/// kept in secure storage to avoid another dependency.
class _CatzPushConfig {
  const _CatzPushConfig({required this.keyStore, required this.options});

  static const String _key = 'catz_push_config';
  static const FlutterSecureStorage _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accountName: 'catzconnect.push.config',
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );

  final CatzPushKeyStore keyStore;
  final CatzPushNotificationOptions options;

  Future<void> save() => _storage.write(
        key: _key,
        value: jsonEncode(<String, dynamic>{'keyStore': keyStore.toJson(), 'options': options.toJson()}),
      );

  static Future<_CatzPushConfig> load() async {
    Map<String, dynamic> store = const <String, dynamic>{};
    Map<String, dynamic> opts = const <String, dynamic>{};
    try {
      final String? raw = await _storage.read(key: _key);
      final Object? parsed = raw == null ? null : jsonDecode(raw);
      if (parsed is Map) {
        final Object? s = parsed['keyStore'];
        final Object? o = parsed['options'];
        if (s is Map) store = Map<String, dynamic>.from(s);
        if (o is Map) opts = Map<String, dynamic>.from(o);
      }
    } on Object catch (e) {
      debugPrint('CatzPush: saved settings not readable, using defaults: $e');
    }
    return _CatzPushConfig(
      keyStore: CatzPushKeyStore.fromJson(store),
      options: CatzPushNotificationOptions.fromJson(opts),
    );
  }
}
