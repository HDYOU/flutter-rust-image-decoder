import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_rust_image_decoder/src/hook/binary_hashes.dart';
import 'package:flutter_rust_image_decoder/src/hook/download.dart';
import 'package:flutter_test/flutter_test.dart';

/// A server that serves [body] and counts how often it is asked.
final class _Server {
  _Server(this._server, this.body);

  static Future<_Server> start(List<int> body) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final wrapped = _Server(server, body);
    server.listen((request) async {
      wrapped.requests++;
      if (wrapped.status != HttpStatus.ok) {
        request.response.statusCode = wrapped.status;
        await request.response.close();
        return;
      }
      request.response.add(body);
      await request.response.close();
    });
    return wrapped;
  }

  final HttpServer _server;
  final List<int> body;
  int requests = 0;
  int status = HttpStatus.ok;

  Uri get uri => Uri.parse('http://127.0.0.1:${_server.port}/artifact');

  Future<void> stop() => _server.close(force: true);
}

void main() {
  late Directory cacheDir;

  setUp(() async {
    cacheDir = await Directory.systemTemp.createTemp('frid_download_test');
  });

  tearDown(() async {
    if (cacheDir.existsSync()) await cacheDir.delete(recursive: true);
  });

  test('a verified download is written and then reused', () async {
    final server = await _Server.start(<int>[1, 2, 3, 4]);
    addTearDown(server.stop);
    final hash = sha256.convert(server.body).toString();

    final first = await downloadBinary(
      fileName: 'librust-image-decoder-linux-x64.so',
      cacheDir: cacheDir,
      uri: server.uri,
      expectedSha256: hash,
    );
    expect(first.existsSync(), isTrue);
    expect(await first.readAsBytes(), server.body);

    final second = await downloadBinary(
      fileName: 'librust-image-decoder-linux-x64.so',
      cacheDir: cacheDir,
      uri: server.uri,
      expectedSha256: hash,
    );
    expect(second.path, first.path);
    expect(
      server.requests,
      1,
      reason: 'a warm cache must not download 20 MiB again',
    );
  });

  test('a mismatch is refused and leaves nothing behind', () async {
    final server = await _Server.start(<int>[9, 9, 9]);
    addTearDown(server.stop);

    await expectLater(
      downloadBinary(
        fileName: 'librust-image-decoder-linux-x64.so',
        cacheDir: cacheDir,
        uri: server.uri,
        expectedSha256: sha256.convert(<int>[1]).toString(),
      ),
      throwsA(isA<HttpException>()),
    );
    expect(
      cacheDir.listSync(),
      isEmpty,
      reason: 'a half-written or unverified library must not stay on disk',
    );
  });

  test('a stale cache entry is replaced, not trusted', () async {
    final server = await _Server.start(<int>[5, 6, 7]);
    addTearDown(server.stop);
    final hash = sha256.convert(server.body).toString();
    // The same cache key the download will use, holding garbage.
    final stale = File(
      '${cacheDir.path}/${binaryHashesVersion}_librust-image-decoder-linux-x64.so',
    );
    await stale.writeAsBytes(<int>[0]);

    final file = await downloadBinary(
      fileName: 'librust-image-decoder-linux-x64.so',
      cacheDir: cacheDir,
      uri: server.uri,
      expectedSha256: hash,
    );
    // The path is the same one the stale file occupied: it was deleted and
    // re-created from the verified bytes, not reused.
    expect(file.path, stale.path);
    expect(await file.readAsBytes(), server.body);
    expect(
      cacheDir.listSync().map((entry) => entry.path.split('/').last),
      <String>[file.path.split('/').last],
      reason: 'no .partial or second copy may survive',
    );
  });

  test('a 404 is an error, not an empty file', () async {
    final server = await _Server.start(<int>[]);
    addTearDown(server.stop);
    server.status = HttpStatus.notFound;

    await expectLater(
      downloadBinary(
        fileName: 'librust-image-decoder-linux-x64.so',
        cacheDir: cacheDir,
        uri: server.uri,
        expectedSha256: sha256.convert(<int>[]).toString(),
      ),
      throwsA(isA<HttpException>()),
    );
    expect(cacheDir.listSync(), isEmpty);
  });

  test('a target with no published hash is a programming error', () async {
    await expectLater(
      downloadBinary(
        fileName: 'librust-image-decoder-plan9-x64.so',
        cacheDir: cacheDir,
      ),
      throwsA(isA<StateError>()),
    );
  });
}
