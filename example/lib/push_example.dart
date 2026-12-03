// End-to-end encrypted ("sealed") push in every app state, with CatzPush.
//
//   flutter run -t lib/push_example.dart \
//     --dart-define=CATZ_PUBLISHABLE_KEY=pk_… \
//     --dart-define=CATZ_KEYCHAIN_GROUP=group.com.example.app
//
// Needs Firebase in the app (google-services.json / GoogleService-Info.plist,
// e.g. with `flutterfire configure`) and, on iOS, the Notification Service
// Extension from ../ios_extension with the same keychain group (see the
// package README, "Push in every app state").
//
// The app registers this device (FCM token + public key) with the push
// project's publishable key. Send it a push sealed to its key from your
// backend; it shows in the foreground, in the background and when the app
// is terminated, and taps are listed on screen.

import 'dart:async';

import 'package:catzconnect/catzconnect.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
// package:flutter/material.dart is deprecated from Flutter 3.50 (material_ui).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

const String kPublishableKey = String.fromEnvironment('CATZ_PUBLISHABLE_KEY');
const String kKeychainGroup = String.fromEnvironment('CATZ_KEYCHAIN_GROUP');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // With flutterfire's firebase_options.dart:
  // await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  await Firebase.initializeApp();
  // Background and terminated (Android). Top-level and annotated, so it runs
  // in Firebase Messaging's background isolate.
  FirebaseMessaging.onBackgroundMessage(catzPushBackgroundHandler);
  runApp(const PushExampleApp());
}

class PushExampleApp extends StatelessWidget {
  const PushExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Catz Connect push',
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      home: const PushPage(),
    );
  }
}

class PushPage extends StatefulWidget {
  const PushPage({super.key});

  @override
  State<PushPage> createState() => _PushPageState();
}

class _PushPageState extends State<PushPage> {
  final List<String> _log = <String>[];
  StreamSubscription<CatzPushTap>? _tapSub;
  StreamSubscription<String>? _tokenSub;
  String? _publicKey;

  @override
  void initState() {
    super.initState();
    unawaited(_setUp());
  }

  @override
  void dispose() {
    unawaited(_tapSub?.cancel());
    unawaited(_tokenSub?.cancel());
    super.dispose();
  }

  void _add(String line) {
    if (!mounted) return;
    setState(() => _log.insert(0, line));
  }

  Future<void> _setUp() async {
    try {
      final DeviceKeys keys = await CatzPush.init(
        keyStore: CatzPushKeyStore(iosAccessGroup: kKeychainGroup.isEmpty ? null : kKeychainGroup),
        options: const CatzPushNotificationOptions(
          androidChannelName: 'Messages',
          androidChannelDescription: 'Notifications from Catz Connect',
        ),
      );
      setState(() => _publicKey = keys.publicKey);

      // A tap that launched the app, then later taps.
      final CatzPushTap? launch = CatzPush.launchTap;
      if (launch != null) _add('launched by: $launch');
      _tapSub = CatzPush.taps.where((CatzPushTap t) => !t.launchedApp).listen((CatzPushTap t) => _add('tap: $t'));

      final bool allowed = await CatzPush.requestPermission();
      _add(allowed ? 'notifications allowed' : 'notifications not allowed');

      // Catz Connect registers the FCM registration token (not the
      // installation id that firebase_messaging 17.1's register() reports).
      // ignore: deprecated_member_use
      final String? token = await FirebaseMessaging.instance.getToken();
      if (token != null) await _register(token, keys);
      // ignore: deprecated_member_use
      _tokenSub = FirebaseMessaging.instance.onTokenRefresh.listen((String t) => unawaited(_register(t, keys)));
    } on Object catch (e) {
      _add('setup failed: $e');
    }
  }

  Future<void> _register(String token, DeviceKeys keys) async {
    if (kPublishableKey.isEmpty) {
      _add('FCM token: $token (set CATZ_PUBLISHABLE_KEY to register it)');
      return;
    }
    try {
      final Map<String, dynamic> res = await CatzConnect().pushDevices.register(
            publishableKey: kPublishableKey,
            token: token,
            platform: defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android',
            deviceKey: keys.publicKey,
          );
      _add('registered: $res');
    } on CatzException catch (e) {
      _add('register failed: ${e.message}');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Sealed push')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          SelectableText('Device public key: ${_publicKey ?? '…'}'),
          const SizedBox(height: 16),
          for (final String line in _log)
            Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text(line)),
        ],
      ),
    );
  }
}
