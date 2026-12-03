// Web and other platforms without dart:io: notification images are skipped.

import 'dart:typed_data';

/// Downloads a notification image; always `null` without `dart:io`.
Future<({Uint8List bytes, String extension})?> fetchPushImage(
  String url, {
  required int maxBytes,
  required Duration timeout,
}) async =>
    null;

/// Writes an image to a temporary file; always `null` without `dart:io`.
Future<String?> writePushImage(Uint8List bytes, String fileName) async => null;
