// Proves a published release works without compiling anything: fetch the hash
// table committed in the tag, download this platform's library the way
// `hook/build.dart` does, verify it, load it, and decode a real image.
//
//   flutter test --dart-define=RELEASE=0.1.0 test/release_download_test.dart
//
// Skipped otherwise: the default suite must not depend on the network or on a
// release existing.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_image_decoder/flutter_rust_image_decoder.dart';
import 'package:flutter_rust_image_decoder/src/hook/artifacts.dart';
import 'package:flutter_rust_image_decoder/src/hook/download.dart';
import 'package:flutter_test/flutter_test.dart';

const String _version = String.fromEnvironment('RELEASE');

void main() {
  final os = Platform.isMacOS
      ? 'macos'
      : Platform.isWindows
      ? 'windows'
      : 'linux';
  final arch =
      Platform.version.contains('aarch64') || Platform.version.contains('arm64')
      ? 'arm64'
      : 'x64';
  final asset = binaryFileName(os, arch);

  test('the published $asset downloads, verifies and decodes', () async {
    final source = await _fetch(
      Uri.parse(
        'https://raw.githubusercontent.com/HDYOU/flutter-rust-image-decoder/'
        'v$_version/lib/src/hook/binary_hashes.dart',
      ),
    );
    final match = RegExp("'$asset': '([0-9a-f]{64})'").firstMatch(source);
    expect(
      match,
      isNotNull,
      reason:
          'v$_version has no published $asset: consumers on this platform '
          'compile `rust/` instead',
    );
    final expected = match!.group(1)!;

    final cacheDir = Directory.systemTemp.createTempSync('frid_release_');
    addTearDown(() => cacheDir.delete(recursive: true));
    final file = await downloadBinary(
      fileName: asset,
      cacheDir: cacheDir,
      expectedSha256: expected,
    );
    expect(file.lengthSync(), greaterThan(1024 * 1024));

    expect(RustImageDecoder.load(path: file.path), isTrue);
    final corpus = File('benchmark/corpus/cover_1920x1080.jpg');
    if (!corpus.existsSync()) {
      markTestSkipped('no corpus: run python3 benchmark/make_corpus.py');
      return;
    }
    final watch = Stopwatch()..start();
    final image = await RustImageDecoder.decodeAsync(corpus.readAsBytesSync());
    watch.stop();
    expect(image.width, 1920);
    expect(image.height, 1080);
    // ignore: avoid_print
    print(
      '$asset ${(file.lengthSync() / 1048576).toStringAsFixed(1)} MiB, '
      '1920x1080 in ${watch.elapsedMilliseconds} ms, '
      'threads ${RustImageDecoder.threads}',
    );
  }, skip: _version.isEmpty ? 'set --dart-define=RELEASE=<version>' : false);
}

Future<String> _fetch(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
  try {
    final request = await client.getUrl(uri);
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('GET $uri answered ${response.statusCode}');
    }
    return await response.transform(utf8.decoder).join();
  } finally {
    client.close(force: true);
  }
}
