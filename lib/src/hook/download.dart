// Download a verified prebuilt native library from the GitHub Release.
//
// The hash comes from `binary_hashes.dart`, which the release workflow writes
// into the same commit it tags, so a package pinned to `v0.1.0` carries the
// hashes of `v0.1.0`'s artifacts. A download that does not match is deleted,
// not used: a corrupted `.so` would otherwise crash inside the decoder with no
// trace of why.

import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'artifacts.dart';
import 'binary_hashes.dart';

/// Downloads [fileName] into [cacheDir], verifying its SHA-256.
///
/// Returns the cached file when it is already there and still matches, so a
/// rebuilt app does not download 20 MiB again.
///
/// [uri] and [expectedSha256] default to the published release and its
/// committed hash; they exist so a test can point at a local server.
Future<File> downloadBinary({
  required String fileName,
  required Directory cacheDir,
  Uri? uri,
  String? expectedSha256,
}) async {
  final expected = expectedSha256 ?? publishedHash(fileName);
  if (expected == null) {
    throw StateError('no published hash for $fileName');
  }
  final address = uri ?? binaryDownloadUri(fileName);
  await cacheDir.create(recursive: true);
  final target = File('${cacheDir.path}/${binaryHashesVersion}_$fileName');

  if (target.existsSync()) {
    if (sha256.convert(await target.readAsBytes()).toString() == expected) {
      return target;
    }
    await target.delete();
  }

  final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
  final partial = File('${target.path}.partial');
  try {
    final request = await client.getUrl(address);
    request.headers.set(
      HttpHeaders.userAgentHeader,
      'flutter_rust_image_decoder',
    );
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('GET $address answered ${response.statusCode}');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      bytes.add(chunk);
    }
    final data = bytes.takeBytes();
    final actual = sha256.convert(data).toString();
    if (actual != expected) {
      throw HttpException(
        '$fileName does not match its published SHA-256 '
        '(expected $expected, got $actual)',
      );
    }
    await partial.parent.create(recursive: true);
    await partial.writeAsBytes(data, flush: true);
    await partial.rename(target.path);
    return target;
  } finally {
    client.close(force: true);
    if (partial.existsSync()) await partial.delete();
  }
}
