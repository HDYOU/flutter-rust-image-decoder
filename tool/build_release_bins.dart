// Builds one release artifact: `build/release-bins/<asset name>`.
//
// This is what the release workflow runs (one job per target), and what a
// maintainer runs locally to check a target before tagging. The output name is
// the release asset name from `lib/src/hook/artifacts.dart`, so a directory of
// this script's output can be uploaded and hashed as-is.
//
//   dart run tool/build_release_bins.dart host             # this machine
//   dart run tool/build_release_bins.dart android-arm64    # needs NDK + rustup target
//   dart run tool/build_release_bins.dart all              # everything this host can
//
// The compiler per target comes from `hook/toolchain.dart`, the same code the
// build hook uses when it falls back to compiling.

import 'dart:io';

import '../hook/toolchain.dart';

import 'package:flutter_rust_image_decoder/src/hook/artifacts.dart';

/// One thing this script can build.
final class _Preset {
  const _Preset({
    required this.name,
    required this.os,
    required this.arch,
    this.simulator = false,
  });

  final String name;

  /// `dart:io`-style OS name.
  final String os;

  /// Rust's architecture spelling.
  final String arch;
  final bool simulator;
}

const List<_Preset> _presets = <_Preset>[
  _Preset(name: 'android-arm64', os: 'android', arch: 'aarch64'),
  _Preset(name: 'android-arm', os: 'android', arch: 'arm'),
  _Preset(name: 'android-x64', os: 'android', arch: 'x86_64'),
  _Preset(name: 'ios-arm64', os: 'ios', arch: 'aarch64'),
  _Preset(
    name: 'ios-simulator-arm64',
    os: 'ios',
    arch: 'aarch64',
    simulator: true,
  ),
  _Preset(
    name: 'ios-simulator-x64',
    os: 'ios',
    arch: 'x86_64',
    simulator: true,
  ),
  _Preset(name: 'macos-arm64', os: 'macos', arch: 'aarch64'),
  _Preset(name: 'macos-x64', os: 'macos', arch: 'x86_64'),
  _Preset(name: 'linux-arm64', os: 'linux', arch: 'aarch64'),
  _Preset(name: 'linux-x64', os: 'linux', arch: 'x86_64'),
  _Preset(name: 'windows-arm64', os: 'windows', arch: 'aarch64'),
  _Preset(name: 'windows-x64', os: 'windows', arch: 'x86_64'),
];

Future<void> main(List<String> arguments) async {
  final packageRoot = File.fromUri(Platform.script).parent.parent.path;
  final crate = '$packageRoot/rust';
  if (!File('$crate/Cargo.toml').existsSync()) {
    stderr.writeln('no crate at $crate');
    exit(1);
  }
  final outDir = Directory('$packageRoot/build/release-bins')
    ..createSync(recursive: true);

  final host = _hostPreset();
  final requested = arguments.isEmpty ? <String>['host'] : arguments;
  final presets = <_Preset>[];
  for (final name in requested) {
    if (name == 'host') {
      if (host == null) {
        stderr.writeln('cannot tell what this machine is');
        exit(1);
      }
      presets.add(host);
      continue;
    }
    if (name == 'all') {
      presets.addAll(_presets);
      continue;
    }
    final matches = _presets.where(
      (preset) => preset.name == name || preset.name.split('-').first == name,
    );
    if (matches.isEmpty) {
      stderr.writeln(
        'unknown target "$name"; try: host, all, '
        '${_presets.map((preset) => preset.name).join(', ')}',
      );
      exit(1);
    }
    presets.addAll(matches);
  }

  final hostTripleValue = hostTriple();
  var failed = false;
  for (final preset in presets) {
    final toolchain = resolveToolchain(
      os: preset.os,
      architecture: preset.arch,
      iosSimulator: preset.simulator,
      androidApi: int.tryParse(Platform.environment['ANDROID_API'] ?? '') ?? 26,
    );
    if (!toolchain.isUsable) {
      stderr.writeln('${preset.name}: ${toolchain.problem}');
      failed = true;
      continue;
    }
    final cross =
        hostTripleValue != null && toolchain.triple != hostTripleValue;
    stdout.writeln('${preset.name}: cargo ${toolchain.triple}');
    if (await _cargo(
          crate: crate,
          triple: toolchain.triple,
          cross: cross,
          environment: toolchain.environment,
        ) !=
        0) {
      stderr.writeln(
        '${preset.name}: cargo failed. Cross builds need the target '
        'installed: rustup target add ${toolchain.triple}',
      );
      failed = true;
      continue;
    }
    final plain = switch (preset.os) {
      'windows' => 'live_image_codec.dll',
      'ios' || 'macos' => 'liblive_image_codec.dylib',
      _ => 'liblive_image_codec.so',
    };
    final built = File(
      cross
          ? '$crate/target/${toolchain.triple}/release/$plain'
          : '$crate/target/release/$plain',
    );
    if (!built.existsSync()) {
      stderr.writeln('${preset.name}: cargo succeeded but $built is missing');
      failed = true;
      continue;
    }
    final target = File(
      '${outDir.path}/${binaryFileName(preset.os, _flutterArch(preset.arch), simulator: preset.simulator)}',
    );
    built.copySync(target.path);
    stdout.writeln(
      '${preset.name}: ${target.path} '
      '(${(target.lengthSync() / 1048576).toStringAsFixed(1)} MiB)',
    );
  }
  exit(failed ? 1 : 0);
}

/// Rust's spelling back to Flutter's: the asset names use the latter.
String _flutterArch(String arch) => switch (arch) {
  'aarch64' => 'arm64',
  'x86_64' => 'x64',
  'i686' => 'ia32',
  _ => arch,
};

Future<int> _cargo({
  required String crate,
  required String triple,
  required bool cross,
  required Map<String, String> environment,
}) async {
  for (final cargo in cargoCandidates()) {
    try {
      final result = await Process.start(
        cargo,
        <String>[
          'build',
          '--release',
          '--manifest-path',
          '$crate/Cargo.toml',
          if (cross) ...<String>['--target', triple],
        ],
        environment: <String, String>{
          ...Platform.environment,
          ...environment,
          if (cross) 'CARGO_BUILD_TARGET': triple,
        },
        mode: ProcessStartMode.inheritStdio,
      );
      return await result.exitCode;
    } on ProcessException {
      continue;
    }
  }
  stderr.writeln('no `cargo` on PATH or in ~/.cargo/bin');
  return 1;
}

/// This machine, as a preset.
_Preset? _hostPreset() {
  final os = Platform.isMacOS
      ? 'macos'
      : Platform.isWindows
      ? 'windows'
      : Platform.isLinux
      ? 'linux'
      : null;
  if (os == null) return null;
  final host = hostTriple() ?? '';
  final arch = host.startsWith('aarch64') ? 'aarch64' : 'x86_64';
  return _Preset(name: 'host', os: os, arch: arch);
}
