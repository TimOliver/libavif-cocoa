# libavif for Apple Platforms

Pre-built [libavif](https://github.com/AOMediaCodec/libavif) AVIF decoder XCFrameworks for Apple platforms, with [dav1d](https://code.videolan.org/videolan/dav1d) as the AV1 codec, distributed via Swift Package Manager.

## Supported Platforms

| Platform | Architectures | Minimum Version |
|----------|--------------|-----------------|
| iOS | arm64 | 16.0 |
| iOS Simulator | arm64, x86_64 | 16.0 |
| Mac Catalyst | arm64, x86_64 | 16.0 |
| macOS | arm64, x86_64 | 13.0 |

## Library

The `avif` product is a **static** XCFramework containing libavif configured as a decoder, with dav1d linked in as its only AV1 codec. It provides AVIF parsing, AV1 decoding, AV1 sequence-header inspection, and conversion from YUV to RGB. No AV1 encoder, libyuv, libsharpyuv or libxml2 is included.

- arm64 slices keep dav1d's NEON kernels.
- x86_64 slices use dav1d's portable C kernels.

Only the C API (`avif.h`) is shipped. libavif's C++ convenience header, `avif_cxx.h`, is left out so the framework stays a plain C module.

An app links only the slice for its own platform and architecture. The arm64 iOS archive is about 1.3 MB before the app's linker runs.

| Component | Version |
|-----------|---------|
| libavif | 1.4.2 |
| dav1d | 1.5.3 |

The package version tracks libavif. The dav1d version is recorded in each release's notes.

## Swift Package Manager

Add this package to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/TimOliver/libavif-cocoa.git", from: "1.4.2")
]
```

Then add the product to your target:

```swift
.target(
    name: "YourTarget",
    dependencies: [
        .product(name: "avif", package: "libavif-cocoa"),
    ]
)
```

Or add it via Xcode: **File > Add Package Dependencies**, and enter the repository URL.

> **Link one copy of libavif and dav1d per app.** The framework exports the public `avif*` and `dav1d_*` symbols as built. If another dependency also bundles libavif or dav1d, the linker reports duplicate symbols.

### Using the dav1d API from `avif`

The framework ships dav1d's public headers alongside `avif.h`, exposed as an explicit submodule so a plain `import avif` doesn't pull dav1d's types into your namespace.

From Swift:

```swift
import avif        // libavif API only (avif*)
import avif.dav1d  // adds the dav1d API (dav1d_*)
```

From C / Objective-C:

```c
#include <avif/avif.h>
#include <avif/dav1d/dav1d.h>
```

Because the headers and the binary come from the same build, the struct layouts and version checks are guaranteed to match.

## Building from Source

### Prerequisites

- Xcode (with command-line tools)
- CMake (`brew install cmake`)

Nothing else needs installing. dav1d only builds with Meson, so the script downloads a pinned Meson release and runs it with the first `python3` on your `PATH`; the one Xcode's command-line tools provide is enough. Ninja is built from a pinned release unless the installed one already matches. NASM is not required because the x86_64 slices use dav1d's C kernels.

### Build Commands

```sh
# Build all platforms, assemble the combined xcframework, zip it and print the checksum
sh build.sh all

# Build a single platform
sh build.sh ios
sh build.sh macos
sh build.sh maccatalyst

# Assemble the combined xcframework from already-built platforms
sh build.sh xcframework

# Zip the combined xcframework and print its SPM checksum
sh build.sh package

# Smoke-test the combined xcframework
sh build.sh test
```

`sh build.sh test` copies the combined XCFramework into the `SmokeTest/` Swift package and consumes it the way an app would. On macOS it runs the tests, which decode a 10-bit AVIF through libavif and dav1d, check both version strings against the pins, and confirm that `import avif` alone does not expose dav1d's types. For iOS, iOS Simulator and Mac Catalyst it compiles and links the test bundle for every architecture, which needs no booted simulator.

The script verifies the SHA-256 digest of each source tarball (libavif, dav1d, Meson and Ninja) before unpacking it. Downloads are cached in `build-downloads/`, so a second run works offline.

### Reproducibility

Two builds with Xcode 26.3 (17C519) and CMake 4.1.1 produced byte-identical XCFrameworks in separate build directories owned by different groups. The script sets `ZERO_AR_DATE=1`, passes `-ffile-prefix-map`, resets the owner, group and mode recorded for each archive member, and sorts the XCFramework manifest to make that possible. A different toolchain may produce different binaries, so a local build is not expected to match a release byte for byte unless it uses the Xcode the release was built with.

### Custom Version

The libavif and dav1d versions are pinned by SHA-256 at the top of `build.sh`. To move to a new release, update `LIBAVIF_VERSION` or `DAV1D_VERSION` and the matching `*_SHA256` value, then rebuild.

## Output

After running `sh build.sh all`, you'll find:

- `build-<platform>/<triple>/` — per-slice dav1d and libavif build trees, with a log per slice alongside
- `build-<platform>/frameworks/` — the staged `avif.framework` bundles for that platform
- `build-combined/avif-static.xcframework` — the combined all-platform XCFramework (this is what SPM uses)
- `output/libavif-v<version>-xcframework-avif-static.zip` — the zipped XCFramework, with its checksum printed at the end of the build

The XCFramework carries the upstream redistribution notices as `LICENSE.libavif` and `LICENSE.dav1d` at its root.

## CI / Releases

Releases are built via a GitHub Actions workflow (`.github/workflows/build.yml`), triggered manually with a libavif version number input. The workflow checks that the input matches the version pinned in `build.sh`, builds all platforms, runs `sh build.sh test`, updates the checksum in `Package.swift`, commits, and uploads the zip as a release asset. The release notes name the dav1d version the build was pinned to.

## License

This build system is released into the public domain (Unlicense). libavif and dav1d are each distributed under the BSD 2-Clause License — see the [libavif license](https://github.com/AOMediaCodec/libavif/blob/main/LICENSE) and the [dav1d license](https://code.videolan.org/videolan/dav1d/-/blob/master/COPYING) for details.
