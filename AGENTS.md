# libavif-cocoa

Native-compiled [libavif](https://github.com/AOMediaCodec/libavif) decoder with [dav1d](https://code.videolan.org/videolan/dav1d) as a static XCFramework for Apple platforms, distributed via Swift Package Manager. Sibling repositories with the same shape: `libjpeg-turbo-cocoa` and `libjxl-cocoa`.

Exposes one library:
- **avif** — libavif's public API (`avif.h`) plus dav1d's public headers as an explicit submodule (`avif.dav1d`). One binary contains both.

The binary exports the public `avif*` and `dav1d_*` symbols unmodified. Consumers must link only one copy of libavif/dav1d per app.

## Build

Requires Xcode and cmake (`brew install cmake`). Meson, Ninja and NASM are **not** installed: `build.sh` downloads pinned Meson and Ninja tarballs, runs Meson with the `python3` from Xcode's command line tools, builds Ninja itself when the installed version differs, and builds x86_64 dav1d from C.

```sh
sh build.sh all          # all platforms, combined xcframework, zip + checksum
sh build.sh macos        # quickest local validation (also ios, maccatalyst)
sh build.sh xcframework  # assemble build-combined/avif-static.xcframework from built platforms
sh build.sh package      # zip + checksum
sh build.sh version      # pinned libavif version, used by CI
```

Each slice directory is wiped before it is rebuilt, so there is no clean step. Delete `build-sources/` to force the tarballs to be unpacked again.

## Project structure

- `build.sh` — the entire build. Pinned versions and SHA-256 digests are at the top.
- `build-downloads/` — cached source tarballs (git-ignored)
- `build-sources/` — unpacked libavif, dav1d, Meson and Ninja (git-ignored)
- `build-tools/ninja/` — Ninja built from source when needed (git-ignored)
- `build-{ios,macos,maccatalyst}/{triple}/` — per-slice Meson/CMake trees, `install/` prefix and merged `avif.a`, plus `{triple}.log` (git-ignored)
- `build-{platform}/frameworks/{staging}/avif.framework` — staged frameworks (git-ignored)
- `build-combined/avif-static.xcframework` — the combined XCFramework (git-ignored)
- `output/` — final zip artifact (git-ignored)

## Naming conventions

- Framework bundle: `avif.framework`, binary `avif`, bundle identifier `org.aomedia.avif`
- Slice triples: `arm64-apple-ios16.0`, `arm64-apple-ios16.0-simulator`, `x86_64-apple-ios16.0-macabi`, `arm64-apple-macos13.0`, and so on
- Combined xcframework: `avif-static.xcframework` in `build-combined/`
- **Zip artifact**: `libavif-v{version}-xcframework-avif-static.zip`
- Package version tracks libavif; dav1d's version goes in the release notes

## SPM products

| Product | Type | Target |
|---------|------|--------|
| `avif` | static | `avif` binary target |

A dynamic `avif-dynamic` variant is a planned follow-up. It needs libavif and dav1d linked into one dylib with the public symbols visible; nothing in the current script does that yet.

## How the build works

Per slice (`build_slice`, run in parallel per platform by `build_slices`):
1. dav1d via Meson with a generated cross file. `enable_asm` is on for arm64 only.
2. libavif via CMake with `-DAVIF_CODEC_DAV1D=SYSTEM` pointed at the dav1d just installed; AOM, libyuv, libsharpyuv and libxml2 off; static, Release.
3. `libtool -static -D` merges `libavif.a` and `libdav1d.a` into one `avif.a`, and `nm` confirms `REQUIRED_SYMBOLS` are exported.

Per platform (`make_framework`): `lipo` the per-arch archives, copy `avif.h` and `dav1d/*.h` into `Headers/`, write the module map and `Info.plist`.

Then `build_xcframework` runs `xcodebuild -create-xcframework`, sorts the manifest, and copies the two upstream license files into the XCFramework root.

## Headers and module maps

- `write_module_map` lists `Headers/*.h` in the top-level module and `Headers/dav1d/*.h` in `explicit module dav1d`, and fails if the count of declared headers differs from the count on disk. Keep it glob-based so a new upstream header can't become an undeclared include under `-fmodules`.
- dav1d's headers include each other with quoted paths (`#include "common.h"`). The script rewrites those to `#include <avif/dav1d/common.h>` so they resolve through the framework. Without this, module builds fail with "file not found".
- The submodule is explicit so `import avif` alone does not leak dav1d's types (`Dav1dPicture` etc.) into Swift. Consumers opt in with `import avif.dav1d` or `#include <avif/dav1d/dav1d.h>`.

## Symbols

Besides `avif*` and `dav1d_*`, the archive exports about 30 unprefixed symbols from libavif's built-in scaler (`ScalePlane`, `CopyPlane`, `InterpolateRow_C`, …). They are libavif's trimmed copy of libyuv, compiled in because `AVIF_LIBYUV=OFF`. They only matter if an app also links a static libyuv. If that ever bites, the fix is an `ld -r` + `nmedit -s` pass over `avif.a` that keeps only `_avif*` and `_dav1d*` global.

## Reproducibility

`ZERO_AR_DATE=1`, `-ffile-prefix-map={BASE_PATH}=.` on both compilers, `libtool -D`, and a sorted `AvailableLibraries` array in the XCFramework manifest. `xcodebuild -create-xcframework` emits that array in neither input nor sorted order, so the script reorders it with PlistBuddy. Two runs with Xcode 27.1 (27A9275) and CMake 4.2.3 were byte-identical. The zip itself is not reproducible (it carries mtimes), which is why CI recomputes the checksum.

## Verifying a build locally

`sh build.sh macos && sh build.sh xcframework` is enough to validate header staging and the module map. Smoke-test with a scratch SwiftPM package whose `binaryTarget` points by path at a copy of `avif-static.xcframework`: a C target including `<avif/avif.h>` and `<avif/dav1d/dav1d.h>` that calls `avifDecoderCreate` and `dav1d_parse_sequence_header`, a Swift file with `import avif` calling `avifVersion()`, one with `import avif.dav1d`, and a Swift Testing target asserting the version strings. Run `swift test` for macOS and `xcodebuild test -scheme <pkg>-Package -destination 'platform=iOS Simulator,id=<udid>'` for the simulator. Also type-check a file with only `import avif` that references `Dav1dPicture`: it must fail, proving the submodule doesn't leak. Check `nm -gU` on the `ios-arm64` slice shows `_avif*` and `_dav1d_*` and no `_IIK_` names (the prefix the ImageIOKit-era build used).

## CI

GitHub Actions workflow at `.github/workflows/build.yml`, triggered manually with a `version` input (the libavif version, which is also this repo's release tag). Runs on `macos-26`, installs cmake via brew, refuses to run if the input doesn't match `sh build.sh version`, builds, rewrites the version and checksum in `Package.swift`, commits with `git pull --rebase` before `git push`, and creates a GitHub release with `output/*.zip`.

- The checksum step matches on the stable suffix `xcframework-avif-static.zip` in `Package.swift`, because the URL contains Swift string interpolation `\(version)` that won't match a literal filename.
- `Package.swift` is only bumped by CI. The pinned versions in `build.sh` and the README tables are bumped by hand when moving to a new upstream release.
- Only iOS, macOS and Mac Catalyst are built. tvOS and visionOS would need extra cases in `build_platform` plus `xcodebuild -downloadPlatform` steps in the workflow, as the sibling repos do.
