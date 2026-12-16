# flutter_rust_image_decoder

A decode-only image pipeline written in Rust, for Flutter. Any format to RGBA8
or a `ui.Image`, nothing encoded, no `ui.Image` round trips on the decode path.

```
JPEG · PNG · WebP (static + animated) · GIF · APNG · BMP · AVIF · JPEG XL · SVG
```

## Why another one

`just_image` proved the shape that matters for Flutter: the decoder is a native
library shipped as a Native Assets code asset, and the release publishes
prebuilt binaries so a consumer never needs Rust. This package keeps that shape
and drops the parts that made the alternative heavyweight:

- **No encode path.** Encoding is what pulls in `libwebp`, `libavif`, `libjxl`
  C toolchains and their licence surface. Decoding is enough for a viewer.
- **Frames stay in Rust.** An animated picture is opened as a handle and a
  frame is copied out when it is displayed (`RustAnimationHandle`), so a
  100-frame GIF never sits on the Dart heap. Total held bytes are capped.
- **No Rust needed to consume.** `hook/build.dart` downloads the verified
  binary for the target from the GitHub Release; only a target nobody published
  compiles the crate.

## Use

```yaml
dependencies:
  flutter_rust_image_decoder:
    git:
      url: https://github.com/HDYOU/flutter_rust_image_decoder.git
      ref: v0.1.0
```

```dart
import 'package:flutter_rust_image_decoder/flutter_rust_image_decoder.dart';

final image = await RustImageDecoder.decodeAsync(bytes, maxDimension: 720);

// Already on a background isolate: no extra hop.
final rgba = RustImageDecoder.decodeRgba(bytes, maxDimension: 720);

// Animated: one frame at a time, resized once on open.
final animation = RustAnimationHandle.open(
  await RustImageDecoder.decodeAnyHandleAsync(bytes, maxDimension: 720),
);
```

`decodeAsync` hands the bytes to a worker isolate; the UI thread only receives
the finished `ui.Image`. `decode`/`decodeRgba` are synchronous and belong on a
worker, never in a build method.

## How the native library arrives

`hook/build.dart` runs at `flutter build` time:

1. **Download.** If `lib/src/hook/binary_hashes.dart` has a hash for this
   target, the hook fetches `releases/download/v<version>/<asset>` into the
   build output, checks the SHA-256, and registers it as the code asset. The
   hash is committed by the release workflow *into the commit it tags*, so the
   hashes a consumer reads always describe that tag's artifacts. A mismatch is
   deleted, never loaded.
2. **Compile.** No published hash (a version still being built, a target with
   no release) → `cargo build --release` with the toolchain resolved per target
   in `hook/toolchain.dart`: Android NDK clang with 16 KiB page segments, iOS
   SDK paths, host `cc` otherwise.

If both fail the hook registers nothing and prints why. The app still builds
and falls back to Skia, which loses animated WebP, AVIF and JPEG XL. An app that
must not ship without the decoder should assert on the packaged binary — see
[Verifying a packaged artifact](#verifying-a-packaged-artifact).

Assets (one release holds all of them, so names are per-target):

| target | asset |
| --- | --- |
| android arm / arm64 / x64 | `librust-image-decoder-android-arm.so`, `…-arm64.so`, `…-x64.so` |
| iOS device | `librust-image-decoder-ios-arm64.dylib` |
| iOS simulator arm64 / x64 | `librust-image-decoder-ios-simulator-arm64.dylib`, `…-x64.dylib` |
| macOS arm64 / x64 | `librust-image-decoder-macos-arm64.dylib`, `…-x64.dylib` |
| Linux arm64 / x64 | `librust-image-decoder-linux-arm64.so`, `…-x64.so` |
| Windows arm64 / x64 | `rust-image-decoder-windows-arm64.dll`, `…-x64.dll` |

## Releasing

```bash
gh workflow run release -f version=0.2.0
```

The workflow builds every target, collects the artifacts, writes their hashes
into `lib/src/hook/binary_hashes.dart`, commits that, tags the commit, and
publishes the release. `pubspec.yaml`'s version must match the input.

To build locally, one target at a time, exactly as CI does:

```bash
dart run tool/build_release_bins.dart host      # this machine
dart run tool/build_release_bins.dart android-arm64
dart run tool/build_release_bins.dart all       # everything this host can cross-compile
```

Output lands in `build/release-bins/` under the release asset names.

The Linux and Android jobs run on `ubuntu-22.04`, not `ubuntu-latest`: the
runner's glibc is the floor of the shipped library, and a newer runner produces
one that will not load on older machines (`GLIBC_2.43 not found`). macOS and
iOS are a separate job, off by default (`include_apple`) because not every
account can allocate macOS runners; when they are skipped, `v<version>` simply
carries `'PENDING'` for those targets and they compile from source.

## Tests

```bash
flutter test test/artifacts_test.dart test/toolchain_test.dart   # no native library
flutter test                                                     # needs one
```

The decoding tests load the library from `LIVE_IMAGE_CODEC_LIB`, then the
Native Assets asset, then `build/release-bins/`, then `rust/target/release/`.

To check a published release the way a consumer experiences it — download,
verify, load, decode — run:

```bash
flutter test --dart-define=RELEASE=0.1.0 test/release_download_test.dart
```

## Verifying a packaged artifact

```bash
python3 tool/verify_native_libs.py path/to/app.apk
python3 tool/verify_native_libs.py path/to/bundle
```

Exits non-zero when an ABI that carries `libflutter.so` has no decoder next to
it, which is the failure that otherwise looks like "the app runs but animated
WebP is grey".

## Limits

- Decode only: no encoding, no transcoding.
- SVG: `usvg` without its `text`/`system-fonts` features, so `<text>` does not
  render. Output is tiny-skia's premultiplied alpha and is never upscaled.
- BMP: palette and 16-bit images have no dedicated row writer and go through
  the planar path.
- JPEG: 4-component (CMYK/YCCK) images go through `image`, not
  `libjpeg-turbo-rs`.
- Animated WebP frames are decoded on demand: a seek backwards re-decodes from
  the nearest keyframe.
