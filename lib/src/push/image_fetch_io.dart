// Downloads a notification's image (https only, size- and time-limited) and
// writes it to a temporary file for an iOS attachment.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

/// Downloads the image at [url]: `null` when it is not https, the server
/// answers with anything but a 200 image, it is larger than [maxBytes], a
/// redirect leaves https, or it takes longer than [timeout] in all.
Future<({Uint8List bytes, String extension})?> fetchPushImage(
  String url, {
  required int maxBytes,
  required Duration timeout,
}) async {
  final Uri? uri = Uri.tryParse(url.trim());
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return null;
  final HttpClient client = HttpClient()..connectionTimeout = timeout;
  try {
    return await _fetch(client, uri, maxBytes).timeout(timeout);
  } on Object {
    // A missing image never stops the notification itself.
    return null;
  } finally {
    client.close(force: true);
  }
}

Future<({Uint8List bytes, String extension})?> _fetch(HttpClient client, Uri uri, int maxBytes) async {
  final HttpClientRequest request = await client.getUrl(uri);
  request.followRedirects = true;
  request.maxRedirects = 3;
  final HttpClientResponse response = await request.close();
  if (response.statusCode != HttpStatus.ok ||
      response.redirects.any((RedirectInfo r) => r.location.hasScheme && r.location.scheme != 'https')) {
    unawaited(response.drain<void>().catchError((Object _) {}));
    return null;
  }
  final ContentType? type = response.headers.contentType;
  final String? extension = _extensionFor(type, uri);
  if (extension == null || response.contentLength > maxBytes) {
    unawaited(response.drain<void>().catchError((Object _) {}));
    return null;
  }
  final BytesBuilder buffer = BytesBuilder(copy: false);
  await for (final List<int> chunk in response) {
    buffer.add(chunk);
    if (buffer.length > maxBytes) return null;
  }
  if (buffer.isEmpty) return null;
  return (bytes: buffer.takeBytes(), extension: extension);
}

String? _extensionFor(ContentType? type, Uri uri) {
  if (type != null) {
    if (type.primaryType != 'image') return null;
    switch (type.subType) {
      case 'jpeg':
      case 'jpg':
      case 'pjpeg':
        return 'jpg';
      case 'png':
        return 'png';
      case 'gif':
        return 'gif';
      case 'webp':
        return 'webp';
    }
  }
  final String path = uri.path.toLowerCase();
  for (final String ext in <String>['jpg', 'jpeg', 'png', 'gif', 'webp']) {
    if (path.endsWith('.$ext')) return ext == 'jpeg' ? 'jpg' : ext;
  }
  // An image/* type the switch does not list: let the platform decode it.
  return type != null ? 'jpg' : null;
}

/// Writes [bytes] to [fileName] in the system temporary directory and
/// returns its path, or `null` when that fails.
Future<String?> writePushImage(Uint8List bytes, String fileName) async {
  try {
    final File file = File('${Directory.systemTemp.path}/$fileName');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  } on Object {
    return null;
  }
}
