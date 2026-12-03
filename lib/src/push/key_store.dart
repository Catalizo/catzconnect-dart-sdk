// Where this device's push keypair lives: flutter_secure_storage (the iOS
// keychain, Android's Keystore-backed storage).
//
// On iOS the item is a plain generic-password keychain item, so the app's
// Notification Service Extension (ios_extension/CatzNotificationService.swift)
// reads the same item when both targets share a keychain access group:
//
//   kSecClass            kSecClassGenericPassword
//   kSecAttrService      iosService       (default "catzconnect.push")
//   kSecAttrAccount      key              (default "catz_push_device_keys")
//   kSecAttrAccessGroup  iosAccessGroup   (e.g. "group.com.example.app")
//   kSecAttrAccessible   AfterFirstUnlockThisDeviceOnly
//   kSecValueData        UTF-8 JSON {"publicKey":"<b64>","privateKey":"<b64>"}
//                        (standard base64 with padding, 32 bytes each)

import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart'
    show FlutterSecureStorage, IOSOptions, KeychainAccessibility;

import '../core/base64.dart';
import '../core/errors.dart';
import '../push.dart';

/// Saves, loads and deletes this device's push keypair ([DeviceKeys]) in
/// secure storage, in a format the iOS Notification Service Extension
/// shipped in `ios_extension/` can read.
///
/// On iOS set [iosAccessGroup] to a keychain access group shared by the
/// Runner and the extension (an App Group such as `group.com.example.app`, or
/// a Keychain Sharing group with its team prefix) — the extension cannot
/// open notifications otherwise. On Android nothing needs configuring.
///
/// The item is stored with `first_unlock_this_device` accessibility: it can
/// be read in the background after the first unlock, and it never moves to
/// another device through a backup.
class CatzPushKeyStore {
  /// A store for the keypair under [key].
  const CatzPushKeyStore({
    this.key = defaultKey,
    this.iosService = defaultIosService,
    this.iosAccessGroup,
  });

  /// Restores a store from [toJson]'s output.
  factory CatzPushKeyStore.fromJson(Map<String, dynamic> json) {
    final Object? k = json['key'];
    final Object? s = json['iosService'];
    final Object? g = json['iosAccessGroup'];
    return CatzPushKeyStore(
      key: k is String && k.isNotEmpty ? k : defaultKey,
      iosService: s is String && s.isNotEmpty ? s : defaultIosService,
      iosAccessGroup: g is String && g.isNotEmpty ? g : null,
    );
  }

  /// The default storage key (the keychain item's `kSecAttrAccount` on iOS).
  static const String defaultKey = 'catz_push_device_keys';

  /// The default keychain service (`kSecAttrService`) on iOS.
  static const String defaultIosService = 'catzconnect.push';

  /// The storage key; on iOS the keychain item's `kSecAttrAccount`.
  final String key;

  /// The keychain item's `kSecAttrService` on iOS (flutter_secure_storage's
  /// `accountName`). Ignored on Android.
  final String iosService;

  /// The keychain access group (`kSecAttrAccessGroup`) on iOS, shared with
  /// the Notification Service Extension. `null` keeps the item private to the
  /// app (the extension then cannot read it). Ignored on Android.
  final String? iosAccessGroup;

  FlutterSecureStorage get _storage => FlutterSecureStorage(
        iOptions: IOSOptions(
          accountName: iosService,
          groupId: iosAccessGroup,
          accessibility: KeychainAccessibility.first_unlock_this_device,
        ),
      );

  /// The stored keypair, or `null` when there is none (or the stored value
  /// is not a valid keypair).
  ///
  /// Throws a `PlatformException` when secure storage itself fails — for
  /// example an [iosAccessGroup] the app is not entitled to.
  Future<DeviceKeys?> load() async {
    final String? raw = await _storage.read(key: key);
    if (raw == null || raw.isEmpty) return null;
    final Object? parsed;
    try {
      parsed = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (parsed is! Map) return null;
    final Object? pk = parsed['publicKey'];
    final Object? sk = parsed['privateKey'];
    if (pk is! String || sk is! String || !_isKey32(pk) || !_isKey32(sk)) return null;
    return DeviceKeys(publicKey: pk, privateKey: sk);
  }

  /// Stores [keys], replacing any stored pair. Both keys must be 32 bytes;
  /// they are stored as standard, padded base64.
  Future<void> save(DeviceKeys keys) async {
    final DeviceKeys normalised = DeviceKeys(
      publicKey: encodeBase64(decodeKey32(keys.publicKey)),
      privateKey: encodeBase64(decodeKey32(keys.privateKey)),
    );
    await _storage.write(key: key, value: jsonEncode(normalised.toJson()));
  }

  /// Deletes the stored keypair, for example on logout. Sealed notifications
  /// still on their way can then no longer be opened.
  Future<void> delete() => _storage.delete(key: key);

  /// The stored keypair; when there is none, generates one
  /// ([generateDeviceKeys]), stores it and returns it.
  ///
  /// Send its `publicKey` to your backend with the FCM token whenever either
  /// may have changed (a new pair is generated after a reinstall on Android).
  Future<DeviceKeys> loadOrCreate() async {
    final DeviceKeys? existing = await load();
    if (existing != null) return existing;
    final DeviceKeys created = await generateDeviceKeys();
    await save(created);
    return created;
  }

  /// This store's settings as JSON (no keys), for [CatzPushKeyStore.fromJson].
  Map<String, dynamic> toJson() => <String, dynamic>{
        'key': key,
        'iosService': iosService,
        'iosAccessGroup': ?iosAccessGroup,
      };

  @override
  String toString() => 'CatzPushKeyStore(${toJson()})';
}

bool _isKey32(String b64) {
  try {
    return decodeBase64Lenient(b64).length == 32;
  } on CatzException {
    return false;
  }
}
