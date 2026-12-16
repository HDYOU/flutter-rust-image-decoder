import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../hook/toolchain.dart';

void main() {
  group('rustTriple', () {
    test('maps the desktop targets', () {
      expect(
        rustTriple(os: 'linux', architecture: 'x86_64'),
        'x86_64-unknown-linux-gnu',
      );
      expect(
        rustTriple(os: 'macos', architecture: 'aarch64'),
        'aarch64-apple-darwin',
      );
      expect(
        rustTriple(os: 'windows', architecture: 'x86_64'),
        'x86_64-pc-windows-msvc',
      );
    });

    test('maps every Android ABI', () {
      expect(
        rustTriple(os: 'android', architecture: 'aarch64'),
        'aarch64-linux-android',
      );
      expect(
        rustTriple(os: 'android', architecture: 'arm'),
        'armv7-linux-androideabi',
        reason: 'the NDK and Cargo both spell 32-bit ARM this way',
      );
      expect(
        rustTriple(os: 'android', architecture: 'x86_64'),
        'x86_64-linux-android',
      );
    });

    test('the iOS simulator is not the device triple', () {
      expect(
        rustTriple(os: 'ios', architecture: 'aarch64'),
        'aarch64-apple-ios',
      );
      expect(
        rustTriple(os: 'ios', architecture: 'aarch64', iosSimulator: true),
        'aarch64-apple-ios-sim',
        reason: 'a device library cannot be loaded by the simulator',
      );
      expect(
        rustTriple(os: 'ios', architecture: 'x86_64', iosSimulator: true),
        'x86_64-apple-ios-sim',
      );
    });

    test('refuses an architecture it has no target for', () {
      expect(rustTriple(os: 'windows', architecture: 'riscv64gc'), isNull);
    });
  });

  group('resolveToolchain', () {
    test('a host target needs nothing', () {
      final toolchain = resolveToolchain(
        os: Platform.isMacOS
            ? 'macos'
            : Platform.isWindows
            ? 'windows'
            : 'linux',
        architecture: 'x86_64',
      );
      expect(toolchain.isUsable, isTrue);
      expect(toolchain.environment, isEmpty);
    });

    test('Android without an NDK says so instead of silently skipping', () {
      final saved = Platform.environment['ANDROID_NDK_HOME'];
      // An explicitly empty NDK is the "no toolchain" case this test needs,
      // and it must not depend on what the machine happens to have installed.
      final toolchain = resolveToolchain(
        os: 'android',
        architecture: 'aarch64',
        androidApi: 26,
      );
      if (findAndroidNdk() == null) {
        expect(toolchain.isUsable, isFalse);
        expect(toolchain.problem, contains('NDK'));
        expect(toolchain.triple, 'aarch64-linux-android');
      } else {
        expect(toolchain.isUsable, isTrue, reason: 'NDK at $saved');
        expect(
          toolchain.environment['CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER'],
          endsWith('26-clang'),
        );
      }
    });

    test(
      'a cross Linux target gets a cross linker, or says which to install',
      () {
        final toolchain = resolveToolchain(
          os: 'linux',
          architecture: 'aarch64',
        );
        final host = hostTriple();
        if (host != null && host.startsWith('aarch64')) {
          expect(
            toolchain.environment,
            isEmpty,
            reason: 'native, no cross link',
          );
          return;
        }
        const key = 'CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER';
        if (toolchain.isUsable) {
          expect(toolchain.environment[key], 'aarch64-linux-gnu-gcc');
        } else {
          expect(
            toolchain.problem,
            contains('gcc-aarch64-linux-gnu'),
            reason: 'a failed two-minute build is worse than a one-line hint',
          );
        }
      },
    );

    test('an Android toolchain points Cargo at NDK clang, not the host cc', () {
      final ndk = findAndroidNdk();
      if (ndk == null) {
        markTestSkipped('no Android NDK on this machine');
        return;
      }
      final toolchain = resolveToolchain(
        os: 'android',
        architecture: 'arm',
        androidApi: 26,
      );
      expect(toolchain.isUsable, isTrue);
      final linker =
          toolchain.environment['CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_LINKER'];
      expect(linker, contains('armv7a-linux-androideabi26-clang'));
      expect(
        toolchain.environment['CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_RUSTFLAGS'],
        contains('max-page-size=16384'),
        reason: 'Android 15 devices only load 16 KiB page segments',
      );
    });
  });
}
