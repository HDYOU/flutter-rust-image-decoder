// Names and addresses of the prebuilt native library.
//
// `hook/build.dart` asks this file three questions: what the artifact for a
// target is called, whether a release published it, and where to fetch it.
// Everything is a plain function of (os, arch, simulator), so a new target is
// one more case in [binaryFileName] plus one more row in the release matrix.

import 'binary_hashes.dart';

/// Where the artifacts live: one GitHub Release per version, tagged
/// `v<version>`, each platform's file uploaded under its [binaryFileName].
Uri binaryDownloadUri(String fileName) => Uri.parse(
  'https://github.com/HDYOU/flutter-rust-image-decoder/releases/download/'
  '$binaryReleaseTag/$fileName',
);

/// The SHA-256 the release published for [fileName], or `null` when this
/// version has no binary for that target yet.
String? publishedHash(String fileName) {
  final hash = binaryHashes[fileName];
  if (hash == null || hash.isEmpty || hash == 'PENDING') return null;
  return hash;
}

/// Whether a consumer build can download [fileName] instead of compiling.
bool hasPublishedBinary(String fileName) => publishedHash(fileName) != null;

/// What the library is called on disk, in every place it lands: the release
/// asset, the bundled file, the code asset's name.
///
/// `rust-image-decoder`, not the crate's `live_image_codec`: the crate name is
/// an implementation detail (the C symbols are `pli_*` on purpose), the file
/// name is what a user sees in a package listing or an APK.
const String libraryBaseName = 'rust-image-decoder';

/// The release asset name for a target.
///
/// Suffixed rather than plain (`librust-image-decoder.so`) for two reasons: one
/// release holds every platform, so the names have to be unique, and a
/// developer's `rust/target/release/` build keeps the plain name, so the two
/// never shadow each other.
String binaryFileName(String os, String arch, {bool simulator = false}) {
  const base = libraryBaseName;
  if (os == 'windows') return '$base-windows-$arch.dll';
  final extension = (os == 'ios' || os == 'macos') ? 'dylib' : 'so';
  if (os == 'ios' && simulator) {
    return 'lib$base-ios-simulator-$arch.$extension';
  }
  return 'lib$base-$os-$arch.$extension';
}
