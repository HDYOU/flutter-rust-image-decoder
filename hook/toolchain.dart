// Cross-compilation detail for the Rust decoder, shared by the Native Assets
// hook (`hook/build.dart`) and the manual build script
// (`tools/build_native.dart`).
//
// Both need the same answers — which Rust triple a Flutter target maps to, and
// which compiler the target needs — so they live here instead of in two places
// that drift apart. Nothing here touches `package:hooks` or
// `package:code_assets`: it takes plain strings, so a command-line build can use
// it without pretending to be a hook.

import 'dart:io';

/// A build target and the environment Cargo needs for it.
final class TargetToolchain {
  const TargetToolchain({
    required this.triple,
    required this.environment,
    this.problem,
  });

  /// The Rust target triple.
  final String triple;

  /// Environment variables to add for Cargo.
  final Map<String, String> environment;

  /// Why the toolchain is unusable, or `null` when [environment] is enough.
  final String? problem;

  /// Whether the target can be built here.
  bool get isUsable => problem == null;
}

/// Rust triple plus Cargo environment for one target.
///
/// [os] is a `dart:io`-style name (`linux`, `macos`, `windows`, `android`,
/// `ios`); [architecture] is Rust's own spelling (`x86_64`, `aarch64`, `arm`,
/// `i686`, `riscv64gc`).
TargetToolchain resolveToolchain({
  required String os,
  required String architecture,
  bool iosSimulator = false,
  int androidApi = 26,
}) {
  final triple = rustTriple(
    os: os,
    architecture: architecture,
    iosSimulator: iosSimulator,
  );
  if (triple == null) {
    return TargetToolchain(
      triple: '$architecture-$os',
      environment: const <String, String>{},
      problem: 'no Rust target for $architecture on $os',
    );
  }
  return switch (os) {
    'android' => _android(triple, architecture, androidApi),
    'ios' => _apple(triple, simulator: iosSimulator),
    'linux' => _linux(triple, architecture),
    _ => TargetToolchain(triple: triple, environment: const <String, String>{}),
  };
}

/// The Rust triple a Flutter target maps to.
String? rustTriple({
  required String os,
  required String architecture,
  bool iosSimulator = false,
}) {
  final arch = architecture;
  return switch (os) {
    'linux' => '$arch-unknown-linux-gnu',
    'macos' => '$arch-apple-darwin',
    'windows' => switch (architecture) {
      'x86_64' => 'x86_64-pc-windows-msvc',
      'aarch64' => 'aarch64-pc-windows-msvc',
      'i686' => 'i686-pc-windows-msvc',
      _ => null,
    },
    'android' => switch (architecture) {
      'arm' => 'armv7-linux-androideabi',
      _ => '$arch-linux-android',
    },
    // The simulator links against a different slice of the SDK; using the
    // device triple there produces a library the simulator cannot load.
    'ios' => iosSimulator ? '$arch-apple-ios-sim' : '$arch-apple-ios',
    _ => null,
  };
}

/// Linux is the one desktop target that is routinely cross-built (x64 CI
/// machine → arm64 bundle), and the host `cc` cannot link it: Cargo would hand
/// an AArch64 link to an x86 `cc` and get `--fix-cortex-a53-843419 is only
/// supported on AArch64`. A cross `gcc` fixes it, and its absence is worth
/// saying out loud before a two-minute build fails.
TargetToolchain _linux(String triple, String architecture) {
  // `Platform.version` ends in the host's own target (`... on "linux_x64"`),
  // which is available even where `rustc` is not.
  final hostArch = _hostArchFromVersion();
  // Native build, or a host this code cannot read: nothing to configure.
  if (hostArch == null || hostArch == architecture) {
    return TargetToolchain(
      triple: triple,
      environment: const <String, String>{},
    );
  }
  final linker = switch (architecture) {
    'aarch64' => 'aarch64-linux-gnu-gcc',
    'i686' => 'i686-linux-gnu-gcc',
    _ => null,
  };
  if (linker == null) {
    return TargetToolchain(
      triple: triple,
      environment: const <String, String>{},
      problem: 'no cross linker known for $architecture Linux',
    );
  }
  if (_which(linker) == null) {
    return TargetToolchain(
      triple: triple,
      environment: const <String, String>{},
      problem:
          'need $linker to cross-build $architecture Linux '
          '(apt-get install gcc-$architecture-linux-gnu)',
    );
  }
  final key = triple.toUpperCase().replaceAll('-', '_');
  return TargetToolchain(
    triple: triple,
    environment: <String, String>{'CARGO_TARGET_${key}_LINKER': linker},
  );
}

/// `x86_64` / `aarch64` / `i686`, read off the running Dart VM.
String? _hostArchFromVersion() {
  final version = Platform.version.toLowerCase();
  if (version.contains('arm64') || version.contains('aarch64')) {
    return 'aarch64';
  }
  if (version.contains('ia32') || version.contains('i686')) return 'i686';
  if (version.contains('x64') || version.contains('x86_64')) return 'x86_64';
  return null;
}

/// The first [name] on `PATH`, if any.
String? _which(String name) {
  for (final entry in (Platform.environment['PATH'] ?? '').split(':')) {
    if (entry.isEmpty) continue;
    final candidate = File('$entry/$name');
    if (candidate.existsSync()) return candidate.path;
  }
  return null;
}

TargetToolchain _android(String triple, String architecture, int api) {
  final ndk = findAndroidNdk();
  if (ndk == null) {
    return TargetToolchain(
      triple: triple,
      environment: const <String, String>{},
      problem:
          'no Android NDK found (set ANDROID_NDK_HOME, or install one under '
          r'$ANDROID_HOME/ndk)',
    );
  }
  final bin = '${ndk.path}/toolchains/llvm/prebuilt/${ndkHostTag()}/bin';
  // The NDK spells armv7's compiler `armv7a-linux-androideabi`, not
  // `armv7-linux-androideabi`; everything else matches the Rust triple.
  final prefix = architecture == 'arm' ? 'armv7a-linux-androideabi' : triple;
  final withApi = File('$bin/$prefix$api-clang');
  final plain = File('$bin/$prefix-clang');
  final compiler = withApi.existsSync()
      ? withApi
      : plain.existsSync()
      ? plain
      : null;
  if (compiler == null) {
    return TargetToolchain(
      triple: triple,
      environment: const <String, String>{},
      problem: 'NDK $bin has no clang for $prefix',
    );
  }
  final upper = triple.toUpperCase().replaceAll('-', '_').replaceAll('.', '_');
  return TargetToolchain(
    triple: triple,
    environment: <String, String>{
      'CARGO_TARGET_${upper}_LINKER': compiler.path,
      'CC_$triple': compiler.path,
      'CXX_$triple': compiler.path.replaceAll(RegExp(r'clang$'), 'clang++'),
      'AR_$triple': '$bin/llvm-ar',
      'RANLIB_$triple': '$bin/llvm-ranlib',
      // Android 15 asks for 16 KiB page sizes; a library linked with the old
      // 4 KiB segments does not load on those devices.
      'CARGO_TARGET_${upper}_RUSTFLAGS':
          '-C link-arg=-Wl,-z,max-page-size=16384 '
          '-C link-arg=-Wl,-z,common-page-size=16384',
      'CARGO_BUILD_TARGET': triple,
    },
  );
}

TargetToolchain _apple(String triple, {required bool simulator}) {
  // The Xcode toolchain is already where rustc looks (`cc` in PATH); the only
  // thing to get right is the SDK, which `xcrun` reports.
  final target = simulator ? 'iphonesimulator' : 'iphoneos';
  final result = Process.runSync('xcrun', <String>[
    '--sdk',
    target,
    '--show-sdk-path',
  ]);
  if (result.exitCode != 0) {
    return TargetToolchain(
      triple: triple,
      environment: const <String, String>{},
      problem: 'xcrun cannot find the $target SDK (install Xcode)',
    );
  }
  return TargetToolchain(
    triple: triple,
    environment: <String, String>{'SDKROOT': (result.stdout as String).trim()},
  );
}

/// The installed Android NDK, newest one, or `null`.
Directory? findAndroidNdk() {
  String? fromEnvironment(String name) {
    final value = Platform.environment[name];
    if (value == null || value.isEmpty) return null;
    return Directory(value).existsSync() ? value : null;
  }

  for (final name in <String>[
    'ANDROID_NDK_HOME',
    'ANDROID_NDK_ROOT',
    'NDK_HOME',
  ]) {
    final found = fromEnvironment(name);
    if (found != null) return Directory(found);
  }

  final roots = <String>{
    for (final name in <String>[
      'ANDROID_HOME',
      'ANDROID_SDK_ROOT',
      'ANDROID_SDK',
    ])
      if (Platform.environment[name] case final value? when value.isNotEmpty)
        value,
    if (Platform.environment['HOME'] case final home?) ...<String>[
      '$home/Android/Sdk',
      '$home/Library/Android/sdk',
      '$home/.android/sdk',
    ],
    if (Platform.environment['LOCALAPPDATA'] case final local?)
      '$local/Android/Sdk',
    '/usr/local/lib/android/sdk',
    '/opt/android-sdk',
  };
  final versions = <Directory>[];
  for (final root in roots) {
    final ndkRoot = Directory('$root/ndk');
    if (!ndkRoot.existsSync()) continue;
    for (final directory in ndkRoot.listSync().whereType<Directory>()) {
      if (File('${directory.path}/source.properties').existsSync()) {
        versions.add(directory);
      }
    }
  }
  if (versions.isEmpty) return null;
  versions.sort((a, b) => _compareVersions(_version(b.path), _version(a.path)));
  return versions.first;
}

/// Orders two `(major, minor, patch)` lists, newest first.
int _compareVersions(List<int> a, List<int> b) {
  for (var i = 0; i < 3; i++) {
    final order = b[i].compareTo(a[i]);
    if (order != 0) return order;
  }
  return 0;
}

/// `26.1.10909125` → `[26, 1, 10909125]`, for ordering NDK directories.
List<int> _version(String path) {
  final match = RegExp(r'(\d+)\.(\d+)\.(\d+)').firstMatch(path);
  if (match == null) return <int>[0, 0, 0];
  return <int>[for (var i = 1; i <= 3; i++) int.tryParse(match.group(i)!) ?? 0];
}

/// The NDK's own host tag, i.e. which `prebuilt/` directory to use.
String ndkHostTag() {
  if (Platform.isMacOS) {
    return Platform.version.contains('arm64')
        ? 'darwin-arm64'
        : 'darwin-x86_64';
  }
  if (Platform.isWindows) return 'windows-x86_64';
  return 'linux-x86_64';
}

/// The machine's own triple, so a native build skips `--target`.
String? hostTriple() {
  try {
    final result = Process.runSync('rustc', <String>['-vV']);
    if (result.exitCode != 0) return null;
    for (final line in (result.stdout as String).split('\n')) {
      if (line.startsWith('host:')) return line.substring(5).trim();
    }
    return null;
  } on ProcessException {
    return null;
  }
}

/// `cargo` from `PATH`, then the rustup default: Flutter's test runner does not
/// always inherit a shell's `PATH`, and `~/.cargo/bin` is where rustup puts it.
List<String> cargoCandidates() {
  final home = Platform.environment['HOME'];
  final profile = Platform.environment['USERPROFILE'];
  return <String>[
    'cargo',
    if (home != null) '$home/.cargo/bin/cargo',
    if (profile != null) '$profile/.cargo/bin/cargo.exe',
  ];
}
