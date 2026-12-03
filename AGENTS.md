# libavif-cocoa

Native-compiled [libavif](https://github.com/AOMediaCodec/libavif) decoder with [dav1d](https://code.videolan.org/videolan/dav1d) as a static XCFramework for Apple platforms, distributed via Swift Package Manager. Sibling repositories with the same shape: `libjpeg-turbo-cocoa` and `libjxl-cocoa`.

Exposes one library:
- **avif** — libavif's public API (`avif.h`) plus dav1d's public headers as an explicit submodule (`avif.dav1d`). One binary contains both.

The binary exports the public `avif*` and `dav1d_*` symbols unmodified. Consumers must link only one copy of libavif/dav1d per app.

## Build

Requires Xcode and cmake (`brew install cmake`). Meson, Ninja and NASM do **not** need to be installed: `build.sh` downloads pinned Meson and Ninja tarballs, runs Meson with the first `python3` on `PATH` (the one in Xcode's command line tools is enough), builds Ninja itself when the installed version differs, and builds x86_64 dav1d from C.

```sh
sh build.sh all          # all platforms, combined xcframework, zip + checksum
sh build.sh macos        # quickest local validation (also ios, maccatalyst)
sh build.sh xcframework  # assemble build-combined/avif-static.xcframework from built platforms
sh build.sh package      # zip + checksum
sh build.sh test         # smoke-test build-combined/avif-static.xcframework with SmokeTest/
sh build.sh version      # pinned libavif version, used by CI
sh build.sh dav1d-version   # pinned dav1d version, used by CI for the release notes
```

Each slice directory is wiped before it is rebuilt, so there is no clean step. Delete `build-sources/` to force the tarballs to be unpacked again.

## Project structure

- `build.sh` — the entire build. Pinned versions and SHA-256 digests are at the top.
- `SmokeTest/` — a Swift package that consumes the built XCFramework; run by `sh build.sh test`. The copy of the XCFramework it tests and its `.build/` are git-ignored.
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
3. `libtool -static -D` merges `libavif.a` and `libdav1d.a` into one `avif.a`, `normalize_archive` resets the owner, group and mode in every member header, and `nm` confirms `REQUIRED_SYMBOLS` are exported.

Per platform (`make_framework`): `lipo` the per-arch archives, copy `avif.h` and `dav1d/*.h` into `Headers/`, write the module map and `Info.plist`.

Then `build_xcframework` runs `xcodebuild -create-xcframework`, sorts the manifest, and copies the two upstream license files into the XCFramework root.

## Headers and module maps

- `write_module_map` lists `Headers/*.h` in the top-level module and `Headers/dav1d/*.h` in `explicit module dav1d`, and fails if the count of declared headers differs from the count on disk. Keep it glob-based so a new upstream header can't become an undeclared include under `-fmodules`.
- dav1d's headers include each other with quoted paths (`#include "common.h"`). The script rewrites those to `#include <avif/dav1d/common.h>` so they resolve through the framework. Without this, module builds fail with "file not found".
- Only `avif.h` is copied from libavif's install. `avif_cxx.h`, its C++ wrapper, is left out on purpose: the top-level module is C, and shipping it would need a `requires cplusplus` submodule.
- The submodule is explicit so `import avif` alone does not leak dav1d's types (`Dav1dPicture` etc.) into Swift. Consumers opt in with `import avif.dav1d` or `#include <avif/dav1d/dav1d.h>`.

## Symbols

Besides `avif*` and `dav1d_*`, the archive exports about 30 unprefixed symbols from libavif's built-in scaler (`ScalePlane`, `CopyPlane`, `InterpolateRow_C`, …). They are libavif's trimmed copy of libyuv, compiled in because `AVIF_LIBYUV=OFF`. They only matter if an app also links a static libyuv. If that ever bites, the fix is an `ld -r` + `nmedit -s` pass over `avif.a` that keeps only `_avif*` and `_dav1d*` global.

## Reproducibility

`ZERO_AR_DATE=1`, `-ffile-prefix-map={BASE_PATH}=.` on both compilers, `libtool -D`, `normalize_archive`, and a sorted `AvailableLibraries` array in the XCFramework manifest. `xcodebuild -create-xcframework` emits that array in neither input nor sorted order, so the script reorders it with PlistBuddy.

`normalize_archive` exists because `ar` records each member's owner, group and mode, and `libtool -D` only resets them for loose object files, not for members copied out of `libavif.a` and `libdav1d.a`. Without it, a build under `/tmp` (group `wheel`) differs from one under a home directory (group `staff`). dav1d's archive has duplicate member names (`*_tmpl.c.o`, once per bit depth), so extracting and re-archiving the objects is not an option.

Two `sh build.sh all` runs with Xcode 26.3 (17C519) and CMake 4.1.1, in two directories with different groups, were byte-identical across all four XCFramework slices. Re-measure with `diff -qr` on the two `avif-static.xcframework` directories after changing anything in this list. The zip itself is not reproducible (it carries mtimes), which is why CI recomputes the checksum.

## Verifying a build locally

`sh build.sh macos && sh build.sh xcframework && sh build.sh test` is the quickest check; after `sh build.sh all`, `sh build.sh test` covers every slice that was built.

`smoke_test` copies the XCFramework into `SmokeTest/`, because SwiftPM rejects a binary target outside the package. Then:

- `swift test` on macOS, with `LIBAVIF_VERSION` and `DAV1D_VERSION` passed from the pins. `CSmoke` is a C target that includes `<avif/avif.h>` and `<avif/dav1d/dav1d.h>`; the Swift Testing target has one file with `import avif` and one with `import avif.dav1d`. The tests decode `Fixtures/Gradient10.avif` (256×64, 10-bit, 432 bytes, from ImageIOKit's sample images) to RGBA, check the version strings, and call `dav1d_parse_sequence_header`.
- `swift build --build-tests --arch x86_64` links the Intel macOS slice without running it.
- A file with only `import avif` that references `Dav1dPicture` is type-checked and must fail with "cannot find type", proving the submodule doesn't leak.
- `xcodebuild build-for-testing` with `generic/platform=…` destinations and `ONLY_ACTIVE_ARCH=NO` compiles and links the test bundle for iOS, iOS Simulator and Mac Catalyst. Nothing runs, so no simulator has to be booted.

When bumping a pin the tests need no edits; they read the expected versions from the environment. To run the simulator slice for real, use `xcodebuild test -scheme SmokeTest-Package -destination 'platform=iOS Simulator,id=<udid>'` inside `SmokeTest/`.

Check `nm -gU` on the `ios-arm64` slice shows `_avif*` and `_dav1d_*` and no `_IIK_` names (the prefix the ImageIOKit-era build used).

## CI

GitHub Actions workflow at `.github/workflows/build.yml`, triggered manually with a `version` input (the libavif version, which is also this repo's release tag). Runs on `macos-26`, installs cmake via brew, refuses to run if the input doesn't match `sh build.sh version`, builds, runs `sh build.sh test`, rewrites the version and checksum in `Package.swift`, commits with `git pull --rebase` before `git push`, and creates a GitHub release with `output/*.zip`. The release body names the dav1d version, read from `sh build.sh dav1d-version`.

- The checksum step matches on the stable suffix `xcframework-avif-static.zip` in `Package.swift`, because the URL contains Swift string interpolation `\(version)` that won't match a literal filename.
- `Package.swift` is only bumped by CI. The pinned versions in `build.sh` and the README tables are bumped by hand when moving to a new upstream release.
- Only iOS, macOS and Mac Catalyst are built. tvOS and visionOS would need extra cases in `build_platform` plus `xcodebuild -downloadPlatform` steps in the workflow, as the sibling repos do.
