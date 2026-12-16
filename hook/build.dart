// Native Assets build hook for `flutter_rust_image_decoder`.
//
// Two ways to get the library, in this order:
//
// 1. **Download.** The release for this package version publishes one verified
//    binary per target (`lib/src/hook/binary_hashes.dart` holds their
//    SHA-256). A consumer needs no Rust, no NDK, no Xcode toolchain setup — the
//    hook fetches the file, checks the hash, caches it in the build output and
//    registers it as the code asset. This is the path a normal `flutter build`
//    takes, and the whole point of publishing a release.
// 2. **Compile.** While a version's binaries are still being built (hashes are
//    `'PENDING'`) or for a target nobody published, `cargo build --release` in
//    `rust/` runs, with the compiler wired up per target in `toolchain.dart`
//    (Android NDK clang with 16 KiB page segments, iOS SDK, host cc).
//
// If neither works the hook registers nothing and says so loudly: the app still
// builds and decodes through Skia, which loses animated WebP, AVIF and JPEG XL.
// This package's release workflow fails on errors, and an app that must not
// ship without the decoder should check the packaged artifact the way PureLive
// does (`tools/release/verify_native_libs.py`).

import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:flutter_rust_image_decoder/src/hook/artifacts.dart';
import 'package:flutter_rust_image_decoder/src/hook/binary_hashes.dart';
import 'package:flutter_rust_image_decoder/src/hook/download.dart';
import 'package:hooks/hooks.dart';

import 'toolchain.dart';

/// The code asset's name: `<base>` in `package:<pkg>/<name>`. Must match
/// `_assetId` in `lib/src/bindings.dart`, and reads as the library's own name
/// so a packaged artifact shows `rust-image-decoder`.
const String _crateName = libraryBaseName;

void main(List<String> arguments) async {
  await build(arguments, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final code = input.config.code;
    final os = code.targetOS.name;
    final arch = code.targetArchitecture.name;
    final simulator = _isSimulator(code);
    final artifact = binaryFileName(os, arch, simulator: simulator);
    final localBuild = input.userDefines['local_build'] as bool? ?? false;

    if (!localBuild && hasPublishedBinary(artifact)) {
      // A published hash is a promise, not a guarantee: the release can be
      // deleted, the network can be down, a mirror can serve garbage. Any of
      // those must fall back to compiling, never fail the consumer's build
      // (`flutter pub get` runs this hook too).
      try {
        final file = await downloadBinary(
          fileName: artifact,
          cacheDir: Directory.fromUri(
            input.outputDirectoryShared.resolve(
              'flutter_rust_image_decoder/$binaryHashesVersion/',
            ),
          ),
        );
        stderr.writeln('flutter_rust_image_decoder: using published $artifact');
        _addCodeAsset(output, input, file);
        return;
      } on Object catch (error) {
        stderr.writeln(
          'flutter_rust_image_decoder: could not fetch $artifact '
          '($error); compiling `rust/` instead',
        );
      }
    }

    final library = await _buildFromSource(
      input: input,
      output: output,
      code: code,
    );
    if (library == null) {
      final triple = resolveToolchain(
        os: os,
        architecture: _rustArch(arch),
        iosSimulator: simulator,
      ).triple;
      stderr.writeln(
        'flutter_rust_image_decoder: NO LIBRARY for $os-$arch.\n'
        '  $artifact is not published for $binaryReleaseTag, and the source '
        'build did not produce one.\n'
        '  The app still builds, but it decodes through Skia: no animated '
        'WebP, no AVIF/JXL, slower covers.\n'
        '  Fix: install Rust and the target (`rustup target add $triple`), or '
        'use a version whose binaries are published.',
      );
      return;
    }
    _addCodeAsset(output, input, library);
  });
}

bool _isSimulator(CodeConfig code) =>
    code.targetOS == OS.iOS && code.iOS.targetSdk == IOSSdk.iPhoneSimulator;

void _addCodeAsset(BuildOutputBuilder output, BuildInput input, File file) {
  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: _crateName,
      linkMode: DynamicLoadingBundled(),
      file: file.uri,
    ),
  );
}

/// `aarch64` for `arm64`, and so on: Rust's spelling of Flutter's names.
String _rustArch(String architecture) => switch (architecture) {
  'arm64' => 'aarch64',
  'x64' => 'x86_64',
  'ia32' => 'i686',
  _ => architecture,
};

/// Compiles the crate, or returns `null` when Cargo is missing or fails.
Future<File?> _buildFromSource({
  required BuildInput input,
  required BuildOutputBuilder output,
  required CodeConfig code,
}) async {
  final cratePath = Directory.fromUri(input.packageRoot.resolve('rust/')).path
      .replaceFirst(RegExp(r'/+$'), '');
  if (!File('$cratePath/Cargo.toml').existsSync()) return null;

  // Re-run the hook when the crate's own files change.
  final manifest = File('$cratePath/Cargo.toml');
  output.dependencies.add(manifest.uri);
  final lock = File('$cratePath/Cargo.lock');
  if (lock.existsSync()) output.dependencies.add(lock.uri);
  await for (final entity in Directory(
    '$cratePath/src',
  ).list(recursive: true, followLinks: false)) {
    if (entity is File) output.dependencies.add(entity.uri);
  }

  final toolchain = resolveToolchain(
    os: code.targetOS.name,
    architecture: _rustArch(code.targetArchitecture.name),
    iosSimulator: _isSimulator(code),
    androidApi: code.targetOS == OS.android ? code.android.targetNdkApi : 26,
  );
  if (!toolchain.isUsable) {
    stderr.writeln(
      'flutter_rust_image_decoder: cannot compile for '
      '${code.targetOS.name}-${code.targetArchitecture.name}: '
      '${toolchain.problem}',
    );
    return null;
  }
  // Cargo writes the crate's name, not the shipped one.
  final libraryName = code.targetOS.libraryFileName(
    'live_image_codec',
    DynamicLoadingBundled(),
  );

  final host = hostTriple();
  final cross = host != null && toolchain.triple != host;
  final arguments = <String>[
    'build',
    '--release',
    '--manifest-path',
    manifest.path,
    if (cross) ...<String>['--target', toolchain.triple],
  ];
  ProcessResult? result;
  for (final cargo in cargoCandidates()) {
    try {
      result = await Process.run(
        cargo,
        arguments,
        environment: <String, String>{
          ...Platform.environment,
          ...toolchain.environment,
          // A cross build must not inherit a target from the parent build.
          if (cross) 'CARGO_BUILD_TARGET': toolchain.triple,
        },
      );
      break;
    } on ProcessException {
      continue;
    }
  }
  if (result == null) {
    stderr.writeln(
      'flutter_rust_image_decoder: no `cargo` on PATH or in ~/.cargo/bin',
    );
    return null;
  }
  if (result.exitCode != 0) {
    final log = '${result.stdout}\n${result.stderr}';
    final logFile = File(
      '${Directory.systemTemp.path}/flutter_rust_image_decoder_cargo.log',
    );
    await logFile.writeAsString(log);
    stderr.writeln(
      'flutter_rust_image_decoder: cargo failed for ${toolchain.triple}: '
      '${_firstError(log)}\n  full log: ${logFile.path}',
    );
    return null;
  }
  final library = File(
    cross
        ? '$cratePath/target/${toolchain.triple}/release/$libraryName'
        : '$cratePath/target/release/$libraryName',
  );
  return library.existsSync() ? library : null;
}

/// The one line of a Cargo log worth printing.
String _firstError(String log) {
  for (final line in log.split('\n')) {
    if (line.startsWith('error')) return line.trim();
  }
  return 'see the log';
}
