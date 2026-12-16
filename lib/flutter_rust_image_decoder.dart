/// A decode-only image pipeline written in Rust, for Flutter.
///
/// Any format to RGBA8 or a `ui.Image`, nothing encoded. `RustImageDecoder`
/// is the entry point; the animated-picture types (`RustAnimation`,
/// `RustAnimationHandle`) hand out frames one at a time instead of copying a
/// whole sequence onto the Dart heap.
///
/// The native library is a Native Assets code asset: `hook/build.dart`
/// downloads the prebuilt binary published for this version and verifies its
/// SHA-256, so a consumer needs no Rust toolchain. A machine without a
/// published binary (a new target, a version whose binaries are still being
/// built) compiles `rust/` instead, and that does need Rust.
library;

export 'src/bindings.dart' show PliImageInfo, PliNative;
export 'src/animation_handle.dart'
    show OpenedAnimation, RustAnimationHandle, openAnimationRaw;
export 'src/decoder.dart'
    show
        AnimationFrame,
        DecodedAnimation,
        DecodedImage,
        DecodedStill,
        ImageCodecException,
        RgbaImage,
        RustAnimation,
        RustImageDecoder;
export 'src/workers.dart' show DecodeWorkers;
