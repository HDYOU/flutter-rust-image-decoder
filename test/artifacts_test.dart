import 'package:flutter_rust_image_decoder/src/hook/artifacts.dart';
import 'package:flutter_rust_image_decoder/src/hook/binary_hashes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('binaryFileName', () {
    test('every target gets the name the release uploads', () {
      expect(
        binaryFileName('android', 'arm64'),
        'librust-image-decoder-android-arm64.so',
      );
      expect(
        binaryFileName('linux', 'x64'),
        'librust-image-decoder-linux-x64.so',
      );
      expect(
        binaryFileName('macos', 'arm64'),
        'librust-image-decoder-macos-arm64.dylib',
      );
      expect(
        binaryFileName('windows', 'x64'),
        'rust-image-decoder-windows-x64.dll',
        reason: 'a DLL carries no lib prefix',
      );
    });

    test('the iOS simulator does not borrow the device name', () {
      expect(
        binaryFileName('ios', 'arm64'),
        'librust-image-decoder-ios-arm64.dylib',
      );
      expect(
        binaryFileName('ios', 'arm64', simulator: true),
        'librust-image-decoder-ios-simulator-arm64.dylib',
      );
    });

    test('one release holds every target, so the names are unique', () {
      const targets = <(String, String, bool)>[
        ('android', 'arm', false),
        ('android', 'arm64', false),
        ('android', 'x64', false),
        ('ios', 'arm64', false),
        ('ios', 'arm64', true),
        ('ios', 'x64', true),
        ('linux', 'arm64', false),
        ('linux', 'x64', false),
        ('macos', 'arm64', false),
        ('macos', 'x64', false),
        ('windows', 'arm64', false),
        ('windows', 'x64', false),
      ];
      final names = targets
          .map(
            (target) =>
                binaryFileName(target.$1, target.$2, simulator: target.$3),
          )
          .toList();
      expect(names.toSet(), hasLength(names.length));
      expect(names.toSet(), equals(binaryHashes.keys.toSet()));
    });
  });

  group('published hashes', () {
    test('a PENDING hash means "compile from source", not "download"', () {
      // The placeholder table ships with every commit before a release.
      for (final name in binaryHashes.keys) {
        if (binaryHashes[name] == 'PENDING') {
          expect(publishedHash(name), isNull);
          expect(hasPublishedBinary(name), isFalse);
        }
      }
    });

    test('an unknown target is never downloadable', () {
      expect(publishedHash('librust-image-decoder-plan9-x64.so'), isNull);
      expect(hasPublishedBinary('librust-image-decoder-plan9-x64.so'), isFalse);
    });

    test('the download URL is the release asset for that tag', () {
      final uri = binaryDownloadUri('librust-image-decoder-linux-x64.so');
      expect(uri.host, 'github.com');
      expect(
        uri.pathSegments,
        containsAllInOrder(<String>[
          'HDYOU',
          'flutter-rust-image-decoder',
          'releases',
          'download',
          binaryReleaseTag,
          'librust-image-decoder-linux-x64.so',
        ]),
      );
    });
  });
}
