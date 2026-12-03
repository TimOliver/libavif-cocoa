#!/bin/bash
#
# Build libavif (decoder only) with dav1d as a static XCFramework for Apple platforms.
#
#   sh build.sh all          # every platform, combined xcframework, zip + SPM checksum
#   sh build.sh ios          # one platform: ios, macos or maccatalyst
#   sh build.sh xcframework  # assemble build-combined/avif-static.xcframework from built platforms
#   sh build.sh package      # zip the combined xcframework and print its checksum
#   sh build.sh test         # smoke-test the combined xcframework with the SmokeTest package
#   sh build.sh version      # print the pinned libavif version (used by CI)
#   sh build.sh dav1d-version   # print the pinned dav1d version (used by CI)
#
# Requires Xcode, cmake and curl. dav1d has no build system other than Meson, so a
# pinned Meson release is downloaded and run with the first python3 on PATH (the
# one in Xcode's command line tools is enough); nothing is installed on the
# machine. Ninja is built from a pinned release unless the installed one already
# matches. x86_64 slices use dav1d's C kernels, so NASM is not needed either.

set -e
set -o pipefail
export LC_ALL=C

LIBAVIF_VERSION="1.4.2"
DAV1D_VERSION="1.5.3"
MESON_VERSION="1.6.1"
NINJA_VERSION="1.12.1"

# SHA-256 of each GitHub codeload tarball.
LIBAVIF_SHA256="2b645287340ba5a631d268b551dc2d72bd73ac33335962dd36dcdb6d8366921d"
DAV1D_SHA256="cbe212b02faf8c6eed5b6d55ef8a6e363aaab83f15112e960701a9c3df813686"
MESON_SHA256="4889795777b536ea1a351982f3ef7c7b06a786ccb47036daba63cc5757c59edb"
NINJA_SHA256="821bdff48a3f683bc4bb3b6f0b5fe7b2d647cf65d52aeb63328c91a6c6df285a"

NAME="avif"
BUNDLE_ID="org.aomedia.avif"
JOBS=4

BASE_PATH="$(cd "$(dirname "$0")" && pwd)"
DOWNLOADS_DIR="${BASE_PATH}/build-downloads"
SOURCES_DIR="${BASE_PATH}/build-sources"
TOOLS_DIR="${BASE_PATH}/build-tools"
COMBINED_DIR="${BASE_PATH}/build-combined"
OUTPUT_DIR="${BASE_PATH}/output"
XCFRAMEWORK="${COMBINED_DIR}/${NAME}-static.xcframework"
ZIP_NAME="libavif-v${LIBAVIF_VERSION}-xcframework-${NAME}-static.zip"
MESON="${SOURCES_DIR}/meson-${MESON_VERSION}/meson.py"

# A few entry points every slice must export, as a check that the public
# libavif and dav1d APIs survived the merge.
REQUIRED_SYMBOLS="_avifDecoderCreate _avifDecoderParse _avifVersion _dav1d_open _dav1d_parse_sequence_header _dav1d_version"

# Static archives carry no timestamps, so two builds of the same sources are byte-identical.
export ZERO_AR_DATE=1

fail() {
  echo "error: $*" >&2
  exit 1
}

# fetch_source <directory name> <github repository> <tag> <sha256>
# Downloads the tarball once into build-downloads/, verifies it, and unpacks it into build-sources/.
fetch_source() {
  local name="$1" repo="$2" tag="$3" sha="$4"
  local archive="${DOWNLOADS_DIR}/${name}.tar.gz"
  mkdir -p "${DOWNLOADS_DIR}"
  if [ ! -f "${archive}" ]; then
    echo "Downloading ${name}"
    curl -fsSL -o "${archive}" "https://codeload.github.com/${repo}/tar.gz/refs/tags/${tag}"
  fi
  local actual
  actual="$(shasum -a 256 "${archive}" | cut -d' ' -f1)"
  [ "${actual}" = "${sha}" ] || fail "SHA-256 mismatch for ${archive}; delete it to download again"
  if [ ! -d "${SOURCES_DIR}/${name}" ]; then
    mkdir -p "${SOURCES_DIR}/${name}"
    tar -xzf "${archive}" -C "${SOURCES_DIR}/${name}" --strip-components 1
  fi
}

fetch_sources() {
  command -v cmake >/dev/null || fail "cmake is required (brew install cmake)"
  command -v python3 >/dev/null || fail "python3 is required to run Meson; it ships with Xcode's command line tools"
  fetch_source "libavif-${LIBAVIF_VERSION}" AOMediaCodec/libavif "v${LIBAVIF_VERSION}" "${LIBAVIF_SHA256}"
  fetch_source "dav1d-${DAV1D_VERSION}" videolan/dav1d "${DAV1D_VERSION}" "${DAV1D_SHA256}"
  fetch_source "meson-${MESON_VERSION}" mesonbuild/meson "${MESON_VERSION}" "${MESON_SHA256}"
  fetch_source "ninja-${NINJA_VERSION}" ninja-build/ninja "v${NINJA_VERSION}" "${NINJA_SHA256}"
}

# Meson and CMake both drive Ninja. Use the pinned release unless it is already installed.
ensure_ninja() {
  if command -v ninja >/dev/null && [ "$(ninja --version)" = "${NINJA_VERSION}" ]; then
    return
  fi
  if [ ! -x "${TOOLS_DIR}/ninja/ninja" ]; then
    echo "Building Ninja ${NINJA_VERSION}"
    cmake -S "${SOURCES_DIR}/ninja-${NINJA_VERSION}" -B "${TOOLS_DIR}/ninja" -G "Unix Makefiles" \
      -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF
    cmake --build "${TOOLS_DIR}/ninja" --parallel "${JOBS}" --target ninja
  fi
  export PATH="${TOOLS_DIR}/ninja:${PATH}"
}

# normalize_archive <static library>
# ar records the owner, group and mode of every member, and libtool -D only resets
# them for loose object files, not for members it copies out of another archive.
# Reset them here so the binary is the same whoever builds it, and wherever.
normalize_archive() {
  python3 - "$1" <<'EOF'
import sys

path = sys.argv[1]
with open(path, "rb") as file:
    data = bytearray(file.read())
if data[:8] != b"!<arch>\n":
    sys.exit(f"{path} is not an ar archive")
offset = 8
while offset < len(data):
    header = data[offset:offset + 60]
    if len(header) != 60 or header[58:60] != b"`\n":
        sys.exit(f"{path}: bad member header at byte {offset}")
    # Fixed-width fields: name 16, date 12, owner 6, group 6, mode 8, size 10.
    data[offset + 28:offset + 48] = b"0     0     100644  "
    size = int(header[48:58])
    offset += 60 + size + (size & 1)
with open(path, "wb") as file:
    file.write(data)
EOF
}

# build_slice <platform> <sdk> <target os> <arch>
# Builds dav1d, then libavif against it, for one architecture, and merges the two
# static libraries into one archive at build-<platform>/<triple>/avif.a.
build_slice() {
  local platform="$1" sdk="$2" target_os="$3" arch="$4"
  local target="${arch}-apple-${target_os}"
  local slice_dir="${BASE_PATH}/build-${platform}/${target}"
  local prefix="${slice_dir}/install"
  local sysroot system family asm
  sysroot="$(xcrun --sdk "${sdk}" --show-sdk-path)"
  rm -rf "${slice_dir}"
  mkdir -p "${slice_dir}"

  # Same flags for both build systems. The prefix map keeps BASE_PATH out of the binaries.
  local meson_flags="'-target', '${target}', '-isysroot', '${sysroot}', '-fno-common', '-ffile-prefix-map=${BASE_PATH}=.'"
  if [ "${sdk}" = "macosx" ]; then system="darwin"; else system="ios"; fi
  if [ "${arch}" = "arm64" ]; then family="aarch64"; else family="${arch}"; fi
  cat > "${slice_dir}/cross.ini" <<EOF
[binaries]
c = 'clang'
ar = 'ar'
strip = 'strip'
[host_machine]
system = '${system}'
cpu_family = '${family}'
cpu = '${arch}'
endian = 'little'
[built-in options]
c_args = [${meson_flags}]
c_link_args = [${meson_flags}]
[properties]
needs_exe_wrapper = true
EOF

  # arm64 keeps dav1d's NEON kernels. x86_64 uses the portable C paths, which is
  # also why NASM is not required.
  if [ "${arch}" = "arm64" ]; then asm="true"; else asm="false"; fi
  python3 "${MESON}" setup "${slice_dir}/dav1d" "${SOURCES_DIR}/dav1d-${DAV1D_VERSION}" \
    --cross-file "${slice_dir}/cross.ini" --prefix "${prefix}" --libdir lib \
    --default-library static --buildtype release \
    -Denable_tests=false -Denable_tools=false -Denable_examples=false -Denable_docs=false \
    -Denable_asm="${asm}"
  ninja -C "${slice_dir}/dav1d" -j"${JOBS}" install

  cmake -G Ninja -S "${SOURCES_DIR}/libavif-${LIBAVIF_VERSION}" -B "${slice_dir}/libavif" \
    -DCMAKE_SYSTEM_NAME=Darwin -DCMAKE_OSX_SYSROOT="${sysroot}" -DCMAKE_OSX_DEPLOYMENT_TARGET= \
    -DCMAKE_C_COMPILER_TARGET="${target}" -DCMAKE_OSX_ARCHITECTURES="${arch}" \
    -DCMAKE_C_FLAGS="-fno-common -ffile-prefix-map=${BASE_PATH}=." \
    -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
    -DAVIF_CODEC_DAV1D=SYSTEM -DAVIF_CODEC_AOM=OFF -DAVIF_LIBYUV=OFF -DAVIF_LIBSHARPYUV=OFF -DAVIF_LIBXML2=OFF \
    -DCMAKE_INSTALL_PREFIX="${prefix}" -DDAV1D_INCLUDE_DIR="${prefix}/include" -DDAV1D_LIBRARY="${prefix}/lib/libdav1d.a"
  cmake --build "${slice_dir}/libavif" --parallel "${JOBS}" --target install

  # One archive per slice. The public libavif and dav1d APIs are exported as built.
  xcrun libtool -static -D -o "${slice_dir}/${NAME}.a" "${prefix}/lib/libavif.a" "${prefix}/lib/libdav1d.a"
  normalize_archive "${slice_dir}/${NAME}.a"
  xcrun nm -gUj "${slice_dir}/${NAME}.a" > "${slice_dir}/symbols.txt"
  local symbol
  for symbol in ${REQUIRED_SYMBOLS}; do
    grep -qx "${symbol}" "${slice_dir}/symbols.txt" || fail "${target} does not export ${symbol}"
  done
}

# build_slices <platform> <sdk> <target os> <arch>...
# Builds the architectures in parallel, each logging to build-<platform>/<triple>.log.
build_slices() {
  local platform="$1" sdk="$2" target_os="$3"
  shift 3
  local arch pid pids="" failed=0
  mkdir -p "${BASE_PATH}/build-${platform}"
  for arch in "$@"; do
    echo "Building ${arch}-apple-${target_os}"
    ( build_slice "${platform}" "${sdk}" "${target_os}" "${arch}" ) \
      > "${BASE_PATH}/build-${platform}/${arch}-apple-${target_os}.log" 2>&1 &
    pids="${pids} $!"
  done
  for pid in ${pids}; do
    wait "${pid}" || failed=1
  done
  if [ "${failed}" = 1 ]; then
    for arch in "$@"; do
      tail -40 "${BASE_PATH}/build-${platform}/${arch}-apple-${target_os}.log"
    done
    fail "a ${platform} slice failed; see build-${platform}/*.log"
  fi
}

# write_module_map <Headers dir> <module map path>
# Declares every header so nothing is an undeclared include under -fmodules.
# dav1d's headers go in an explicit submodule so `import avif` alone exposes
# libavif only; callers opt in with `import avif.dav1d`.
write_module_map() {
  local headers="$1" modulemap="$2" header
  {
    echo "framework module ${NAME} {"
    for header in $(cd "${headers}" && ls ./*.h); do echo "  header \"${header#./}\""; done
    echo "  export *"
    echo
    echo "  explicit module dav1d {"
    for header in $(cd "${headers}/dav1d" && ls ./*.h); do echo "    header \"dav1d/${header#./}\""; done
    echo "    export *"
    echo "  }"
    echo "}"
  } > "${modulemap}"
  local declared found
  declared="$(grep -c 'header "' "${modulemap}")"
  found="$(find "${headers}" -name '*.h' | wc -l | tr -d ' ')"
  [ "${declared}" = "${found}" ] || fail "${found} headers under ${headers} but only ${declared} declared in the module map"
}

# make_framework <platform> <staging name> <bundle platform> <minimum os> <triple>...
# Assembles one avif.framework from the slices that share a platform.
make_framework() {
  local platform="$1" staging="$2" bundle_platform="$3" minimum="$4"
  shift 4
  local bundle="${BASE_PATH}/build-${platform}/frameworks/${staging}/${NAME}.framework"
  local headers="${bundle}/Headers"
  local include="${BASE_PATH}/build-${platform}/$1/install/include"
  local targets="$*" target
  rm -rf "${bundle}"
  mkdir -p "${headers}" "${bundle}/Modules"

  set --
  for target in ${targets}; do
    set -- "$@" "${BASE_PATH}/build-${platform}/${target}/${NAME}.a"
  done
  xcrun lipo -create "$@" -output "${bundle}/${NAME}"

  cp "${include}/avif/avif.h" "${headers}/avif.h"
  cp -R "${include}/dav1d" "${headers}/dav1d"
  # dav1d's public headers include each other with quoted paths. Under the
  # framework they must be framework-qualified for Clang modules to resolve them.
  sed -i '' -E "s|^#include \"([^\"]+\.h)\"|#include <${NAME}/dav1d/\1>|" "${headers}"/dav1d/*.h
  write_module_map "${headers}" "${bundle}/Modules/module.modulemap"

  cat > "${bundle}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>${NAME}</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${NAME}</string>
  <key>CFBundlePackageType</key>
  <string>FMWK</string>
  <key>CFBundleShortVersionString</key>
  <string>${LIBAVIF_VERSION}</string>
  <key>CFBundleSupportedPlatforms</key>
  <array>
    <string>${bundle_platform}</string>
  </array>
  <key>CFBundleVersion</key>
  <string>${LIBAVIF_VERSION}</string>
  <key>MinimumOSVersion</key>
  <string>${minimum}</string>
</dict>
</plist>
EOF
  plutil -lint -s "${bundle}/Info.plist"
  echo "Created ${bundle#${BASE_PATH}/}"
}

# Platform definitions: SDK, clang target OS suffix, deployment target, architectures.
build_platform() {
  case "$1" in
    ios)
      build_slices ios iphoneos ios16.0 arm64
      make_framework ios ios iPhoneOS 16.0 arm64-apple-ios16.0
      build_slices ios iphonesimulator ios16.0-simulator arm64 x86_64
      make_framework ios ios-simulator iPhoneSimulator 16.0 arm64-apple-ios16.0-simulator x86_64-apple-ios16.0-simulator
      ;;
    macos)
      build_slices macos macosx macos13.0 arm64 x86_64
      make_framework macos macos MacOSX 13.0 arm64-apple-macos13.0 x86_64-apple-macos13.0
      ;;
    maccatalyst)
      build_slices maccatalyst macosx ios16.0-macabi arm64 x86_64
      make_framework maccatalyst mac-catalyst MacOSX 16.0 arm64-apple-ios16.0-macabi x86_64-apple-ios16.0-macabi
      ;;
    *)
      fail "unknown platform '$1' (expected ios, macos or maccatalyst)"
      ;;
  esac
}

# sort_manifest <xcframework Info.plist>
# xcodebuild writes AvailableLibraries in a non-deterministic order, even for
# identical inputs. Sort the entries by LibraryIdentifier so two builds of the
# same sources produce the same manifest.
sort_manifest() {
  local manifest="$1" buddy="/usr/libexec/PlistBuddy"
  local count i k identifier
  count="$("${buddy}" -c "Print :AvailableLibraries" "${manifest}" | grep -c "LibraryIdentifier")"
  i=0
  while [ "${i}" -lt "${count}" ]; do
    echo "$("${buddy}" -c "Print :AvailableLibraries:${i}:LibraryIdentifier" "${manifest}") ${i}"
    i=$((i + 1))
  done | sort > "${manifest}.order"
  "${buddy}" -c "Add :Sorted array" "${manifest}"
  k=0
  while read -r identifier i; do
    "${buddy}" -c "Copy :AvailableLibraries:${i} :Sorted:${k}" "${manifest}"
    k=$((k + 1))
  done < "${manifest}.order"
  rm "${manifest}.order"
  "${buddy}" -c "Delete :AvailableLibraries" "${manifest}"
  "${buddy}" -c "Copy :Sorted :AvailableLibraries" "${manifest}"
  "${buddy}" -c "Delete :Sorted" "${manifest}"
}

# Combines every staged framework into build-combined/avif-static.xcframework.
build_xcframework() {
  local bundle
  set --
  for bundle in "${BASE_PATH}"/build-*/frameworks/*/"${NAME}.framework"; do
    [ -d "${bundle}" ] || continue
    set -- "$@" -framework "${bundle}"
  done
  [ $# -gt 0 ] || fail "no frameworks have been built; run 'sh build.sh all' or a platform first"
  rm -rf "${XCFRAMEWORK}"
  mkdir -p "${COMBINED_DIR}"
  xcodebuild -create-xcframework "$@" -output "${XCFRAMEWORK}"
  sort_manifest "${XCFRAMEWORK}/Info.plist"
  # The upstream redistribution notices travel with the binaries.
  cp "${SOURCES_DIR}/libavif-${LIBAVIF_VERSION}/LICENSE" "${XCFRAMEWORK}/LICENSE.libavif"
  cp "${SOURCES_DIR}/dav1d-${DAV1D_VERSION}/COPYING" "${XCFRAMEWORK}/LICENSE.dav1d"
  echo "Created ${XCFRAMEWORK#${BASE_PATH}/}"
}

# Zips the combined xcframework the way Swift Package Manager expects and prints its checksum.
package() {
  [ -d "${XCFRAMEWORK}" ] || fail "${XCFRAMEWORK#${BASE_PATH}/} does not exist; run 'sh build.sh xcframework' first"
  mkdir -p "${OUTPUT_DIR}"
  rm -f "${OUTPUT_DIR}/${ZIP_NAME}"  # zip -r would otherwise update the stale archive in place
  (cd "${COMBINED_DIR}" && zip -q -r -y -X "${OUTPUT_DIR}/${ZIP_NAME}" "${NAME}-static.xcframework")
  echo "${ZIP_NAME}: $(swift package compute-checksum "${OUTPUT_DIR}/${ZIP_NAME}")"
}

# Consumes the combined xcframework the way an app would, through the SwiftPM
# package in SmokeTest/. macOS runs the tests, including a real decode. The other
# platforms compile and link the test bundle for every architecture, which needs
# no booted simulator.
smoke_test() {
  local package="${BASE_PATH}/SmokeTest"
  local copy="${package}/${NAME}-static.xcframework"
  [ -d "${XCFRAMEWORK}/macos-arm64_x86_64" ] || fail "${XCFRAMEWORK#${BASE_PATH}/} has no macOS slice; run 'sh build.sh all' first"
  # SwiftPM only accepts a binary target inside the package, so test a copy.
  rm -rf "${copy}"
  cp -R "${XCFRAMEWORK}" "${copy}"

  echo "Testing on macOS"
  (cd "${package}" && LIBAVIF_VERSION="${LIBAVIF_VERSION}" DAV1D_VERSION="${DAV1D_VERSION}" swift test)
  (cd "${package}" && swift build --build-tests --arch x86_64)

  # dav1d is an explicit submodule: `import avif` alone must not expose its types.
  local probe="${package}/.build/dav1d-leak.swift"
  printf 'import avif\nlet size = MemoryLayout<Dav1dPicture>.size\n' > "${probe}"
  if xcrun swiftc -typecheck -F "${copy}/macos-arm64_x86_64" "${probe}" 2> "${probe}.log"; then
    fail "'import avif' exposes Dav1dPicture; dav1d must stay in the explicit avif.dav1d submodule"
  fi
  grep -q "cannot find type 'Dav1dPicture'" "${probe}.log" || { cat "${probe}.log" >&2; fail "the submodule check failed for an unexpected reason"; }

  local slice destination
  for slice in "ios-arm64|generic/platform=iOS" \
               "ios-arm64_x86_64-simulator|generic/platform=iOS Simulator" \
               "ios-arm64_x86_64-maccatalyst|generic/platform=macOS,variant=Mac Catalyst"; do
    destination="${slice#*|}"
    slice="${slice%%|*}"
    if [ ! -d "${copy}/${slice}" ]; then
      echo "Skipping ${slice}: not built"
      continue
    fi
    echo "Linking for ${slice}"
    (cd "${package}" && xcodebuild build-for-testing -quiet -scheme SmokeTest-Package \
      -destination "${destination}" -derivedDataPath .build/xcode \
      ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO)
  done
  echo "Smoke test passed"
}

usage() {
  sed -n '3,11p' "$0" | sed 's/^# \{0,1\}//'
}

case "${1:-}" in
  all)
    fetch_sources
    ensure_ninja
    build_platform ios
    build_platform macos
    build_platform maccatalyst
    build_xcframework
    package
    ;;
  ios|macos|maccatalyst)
    fetch_sources
    ensure_ninja
    build_platform "$1"
    ;;
  xcframework)
    fetch_sources
    build_xcframework
    ;;
  package)
    package
    ;;
  test)
    smoke_test
    ;;
  version)
    echo "${LIBAVIF_VERSION}"
    ;;
  dav1d-version)
    echo "${DAV1D_VERSION}"
    ;;
  *)
    usage
    exit 1
    ;;
esac
