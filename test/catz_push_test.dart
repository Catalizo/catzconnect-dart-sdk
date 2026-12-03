// CatzPush's pure parts: the key store's stored format (which the iOS
// Notification Service Extension reads), options, tap payloads. Showing
// notifications needs a device.

import 'dart:convert';

import 'package:catzconnect/catzconnect.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show NotificationResponse, NotificationResponseType;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/host_sodium.dart';

const String _pk = 'xE5CklF3Hsdhl8eh+OoomhjKPden4QK6fMhN9rVcvho=';
const String _sk = 'TzcNYUbekZzBzkcol3ddmmwoNMUJ4I4U78srUhiPlK4=';

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  final HostSodium? host = await installHostSodium();
  final String? skip = host == null ? kNoSodium : null;

  setUp(() => FlutterSecureStorage.setMockInitialValues(<String, String>{}));

  group('CatzPushKeyStore', () {
    test('stores the JSON the iOS extension reads, under the default key', () async {
      const CatzPushKeyStore store = CatzPushKeyStore(iosAccessGroup: 'group.com.example.app');
      expect(await store.load(), isNull);
      await store.save(const DeviceKeys(publicKey: _pk, privateKey: _sk));
      final String? raw = await const FlutterSecureStorage().read(key: CatzPushKeyStore.defaultKey);
      expect(jsonDecode(raw!), <String, dynamic>{'publicKey': _pk, 'privateKey': _sk});
      final DeviceKeys? loaded = await store.load();
      expect(loaded?.publicKey, _pk);
      expect(loaded?.privateKey, _sk);
      await store.delete();
      expect(await store.load(), isNull);
    });

    test('normalises keys to standard padded base64 and refuses wrong lengths', () async {
      const CatzPushKeyStore store = CatzPushKeyStore(key: 'k');
      final String urlSafe = _sk.replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
      await store.save(DeviceKeys(publicKey: _pk, privateKey: urlSafe));
      expect((await store.load())?.privateKey, _sk);
      expect(() => store.save(const DeviceKeys(publicKey: 'AAAA', privateKey: _sk)), throwsA(isA<CatzException>()));
    });

    test('a stored value that is not a keypair loads as null', () async {
      FlutterSecureStorage.setMockInitialValues(<String, String>{'k': 'not json', 'j': '{"publicKey":"AAAA"}'});
      expect(await const CatzPushKeyStore(key: 'k').load(), isNull);
      expect(await const CatzPushKeyStore(key: 'j').load(), isNull);
    });

    test('settings round-trip through JSON', () {
      const CatzPushKeyStore s = CatzPushKeyStore(key: 'a', iosService: 'b', iosAccessGroup: 'c');
      final CatzPushKeyStore back = CatzPushKeyStore.fromJson(s.toJson());
      expect(back.key, 'a');
      expect(back.iosService, 'b');
      expect(back.iosAccessGroup, 'c');
      final CatzPushKeyStore defaults = CatzPushKeyStore.fromJson(const <String, dynamic>{});
      expect(defaults.key, CatzPushKeyStore.defaultKey);
      expect(defaults.iosService, CatzPushKeyStore.defaultIosService);
      expect(defaults.iosAccessGroup, isNull);
    });

    test('loadOrCreate generates once, then returns the stored pair', () async {
      const CatzPushKeyStore store = CatzPushKeyStore();
      final DeviceKeys first = await store.loadOrCreate();
      final DeviceKeys second = await store.loadOrCreate();
      expect(second.publicKey, first.publicKey);
      expect(second.privateKey, first.privateKey);
    }, skip: skip);
  });

  test('CatzPushNotificationOptions round-trip through JSON', () {
    const CatzPushNotificationOptions o = CatzPushNotificationOptions(
      androidChannelId: 'news',
      androidChannelName: 'News',
      androidChannelDescription: 'Headlines',
      androidSmallIcon: '@drawable/ic_stat',
      androidHighImportance: false,
      showImages: false,
      maxImageBytes: 1000,
      imageTimeout: Duration(seconds: 3),
      showInForeground: false,
    );
    final CatzPushNotificationOptions back = CatzPushNotificationOptions.fromJson(
        jsonDecode(jsonEncode(o.toJson())) as Map<String, dynamic>);
    expect(back.toJson(), o.toJson());
    expect(CatzPushNotificationOptions.fromJson(const <String, dynamic>{}).toJson(),
        const CatzPushNotificationOptions().toJson());
  });

  test('isCatzMessage', () {
    expect(CatzPush.isCatzMessage(<String, dynamic>{'catz_v': '1', 'catz_sealed': 'x'}), isTrue);
    expect(CatzPush.isCatzMessage(<String, dynamic>{'catz_type': 'call'}), isFalse);
    expect(CatzPush.isCatzMessage(null), isFalse);
  });

  test('background: other messages are left alone', () async {
    expect(await CatzPush.handleBackgroundData(<String, dynamic>{'catz_type': 'call', 'call_id': 'c'}), isFalse);
  });

  test('taps on notifications CatzPush showed become CatzPushTaps', () async {
    final List<CatzPushTap> taps = <CatzPushTap>[];
    final sub = CatzPush.taps.listen(taps.add);
    final bool handled = CatzPush.handleNotificationResponse(
      NotificationResponse(
        notificationResponseType: NotificationResponseType.selectedNotification,
        payload: jsonEncode(<String, dynamic>{
          'catz': 1,
          'link': 'https://example.com/o/42',
          'data': <String, String>{'order': '42'},
          'id': 'p-1',
        }),
      ),
      launchedApp: true,
    );
    expect(handled, isTrue);
    expect(
      CatzPush.handleNotificationResponse(
        const NotificationResponse(
            notificationResponseType: NotificationResponseType.selectedNotification, payload: '{"mine":1}'),
      ),
      isFalse,
    );
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    expect(taps, hasLength(1));
    expect(taps.single.link, 'https://example.com/o/42');
    expect(taps.single.data, <String, String>{'order': '42'});
    expect(taps.single.messageId, 'p-1');
    expect(taps.single.launchedApp, isTrue);
    expect(CatzPush.launchTap?.messageId, 'p-1');
  });
}
