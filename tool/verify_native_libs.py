#!/usr/bin/env python3
"""Refuses a package that ships without the Rust image decoder.

`live_image_codec` is a Native Assets code asset: `hook/build.dart` compiles
`rust/` and Flutter copies the result into the bundle. When that hook cannot
compile (no Rust toolchain, no NDK for an Android ABI, a Rust target that was
never `rustup target add`ed) it registers nothing, the app falls back to Skia,
and the only symptom is that covers decode slower and animated WebP, AVIF and
JXL quietly stop working. A packaged build has no console, so this checks the
artifact itself.

usage: python3 tools/release/verify_native_libs.py ARTIFACT [ARTIFACT ...]
  ARTIFACT  a bundle directory (Linux/Windows release dir), a .tar.gz/.zip,
            a .app, an .ipa or an .apk

Exit 1 (with the same advice the hook prints) when the library is missing.
"""
import argparse
import subprocess
import sys
import tarfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

# The library's name inside a bundle, with or without the release asset's
# platform suffix (`liblive_image_codec-android-arm64.so`): a Native Assets
# code asset keeps the file name it was registered with, and a hand-copied
# build keeps the plain name.
LIBRARY_PREFIXES = (
    'librust-image-decoder',
    'rust-image-decoder',
    # A bundle copied from a plain `cargo build`.
    'liblive_image_codec',
    'live_image_codec',
)

LIBRARY_SUFFIXES = ('.so', '.dylib', '.dll')

ADVICE = """\
the Rust image decoder is not in this package: it will decode through Skia
(no animated WebP, no AVIF/JXL, slower covers). Either
  - build the target locally: `dart run tool/build_release_bins.dart <target>`, or
  - publish it: `gh workflow run release -f version=<version>`.
The build hook prints its reason during `flutter build` as
"flutter_rust_image_decoder: NO LIBRARY for ..."."""


def is_library(name: str) -> bool:
    base = Path(name).name
    return base.endswith(LIBRARY_SUFFIXES) and base.startswith(LIBRARY_PREFIXES)


def inside_directory(root: Path) -> list[str]:
    return [str(p.relative_to(root)) for p in root.rglob('*') if p.is_file() and is_library(p.name)]


def inside_archive(path: Path) -> list[str]:
    if path.suffix == '.apk' or path.suffix == '.zip' or path.suffix == '.ipa':
        with zipfile.ZipFile(path) as archive:
            return [n for n in archive.namelist() if is_library(n)]
    if path.name.endswith(('.tar.gz', '.tgz', '.tar.xz')):
        with tarfile.open(path) as archive:
            return [m.name for m in archive.getmembers() if m.isfile() and is_library(m.name)]
    raise SystemExit(f'{path}: not a directory, .tar.gz, .zip, .ipa or .apk')


def abi_entries(found: list[str]) -> dict[str, str]:
    """`lib/<abi>/<library>` → {abi: entry}."""
    abis = {}
    for entry in found:
        parts = entry.replace('\\', '/').split('/')
        if len(parts) >= 3 and parts[-3] == 'lib':
            abis[parts[-2]] = entry
    return abis


def check_android(path: Path, found: list[str]) -> list[str]:
    """An APK/IPA must carry the library for every ABI it carries Flutter for."""
    abis = abi_entries(found)
    if not abis:
        return [f'{path.name}: no lib/<abi>/<library>']
    problems = []
    if path.suffix == '.apk':
        with zipfile.ZipFile(path) as archive:
            names = archive.namelist()
        flutter_abis = {
            n.split('/')[1] for n in names if n.startswith('lib/') and n.count('/') >= 2
        }
        missing = sorted(flutter_abis - set(abis))
        if missing:
            problems.append(f'{path.name}: no decoder for {", ".join(missing)}')
    return problems


def check_one(path: Path) -> list[str]:
    if path.is_dir():
        found = inside_directory(path)
    else:
        found = inside_archive(path)
    if path.suffix == '.apk':
        problems = check_android(path, found)
        if problems:
            return problems
    if path.suffix == '.ipa':
        abis = abi_entries(found)
        # An .ipa is a zip of Runner.app: `Frameworks/` or the app root holds
        # the dylib, so accept a bare name too.
        if not abis and not found:
            return [f'{path.name}: no <library> inside Payload']
    if not found:
        return [f'{path.name}: no decoder library anywhere']
    for entry in sorted(found):
        print(f'  {path.name}: {entry}')
    return []


def macos_universal(path: Path) -> list[str]:
    """The dylib must be fat when the app binary is: a thin slice breaks the
    other architecture at launch, which `lipo -info` on the app would not show."""
    dylibs = [p for p in path.rglob('*') if p.is_file() and is_library(p.name) and p.suffix == '.dylib']
    if not dylibs:
        return []
    problems = []
    for dylib in dylibs:
        info = subprocess.run(['lipo', '-info', str(dylib)], capture_output=True, text=True)
        if info.returncode != 0:
            problems.append(f'{dylib}: lipo cannot read it')
            continue
        if 'arm64' not in info.stdout or 'x86_64' not in info.stdout:
            problems.append(f'{dylib}: not universal ({info.stdout.strip()})')
    return problems


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('artifacts', nargs='+', help='bundle dir, tar.gz, zip, .app, .ipa or .apk')
    parser.add_argument(
        '--universal-macos',
        action='store_true',
        help='also require the macOS dylib to carry both arm64 and x86_64',
    )
    args = parser.parse_args()

    problems = []
    for name in args.artifacts:
        artifact = Path(name)
        if not artifact.exists():
            problems.append(f'{artifact}: does not exist')
            continue
        print(f'checking {artifact}')
        problems.extend(check_one(artifact))
        if args.universal_macos and artifact.suffix == '.app':
            problems.extend(macos_universal(artifact))

    if problems:
        for problem in problems:
            print(f'FAIL {problem}', file=sys.stderr)
        print(f'\n{ADVICE}', file=sys.stderr)
        return 1
    print('ok: the Rust image decoder is bundled')
    return 0


if __name__ == '__main__':
    sys.exit(main())
