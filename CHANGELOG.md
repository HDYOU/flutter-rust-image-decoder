# Changelog

## 0.1.0

First release.

- Decode any format to RGBA8 or `ui.Image`, with no encode path.
- Rust decoders: `image` for the common set, `wpd` for animated WebP,
  `libjpeg-turbo-rs` for JPEG, `av1oxide` for AVIF, `zenjxl-decoder` for JPEG XL,
  `oxideav-bmp` for BMP, `resvg` for SVG; `fast_image_resize` for the resize and
  EXIF orientation applied in the same pass.
- Animated pictures hand out frames one at a time (`RustAnimationHandle`), so a
  hundred-frame GIF never lands on the Dart heap whole.
- Prebuilt native libraries are downloaded from the GitHub Release and verified
  against a committed SHA-256 at build time; a machine without a published
  binary compiles `rust/` instead.
