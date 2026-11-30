#!/bin/bash
# Builds MPVCore.xcframework: MPVKit's LGPL build of mpv, FFmpeg and their libraries, linked into one
# dynamic framework per platform.
#
# Why: MPVKit ships static libraries (wrapped as frameworks), so an app using it links mpv and FFmpeg
# into its own binary. The LGPL wants users to be able to replace those libraries; a dynamic
# framework can be replaced. One framework rather than one per library, because the static libraries
# reference each other in cycles (libavutil and libavcodec, gnutls and libcrypto) and define some
# internal symbols twice, which a split into separate dynamic libraries would have to untangle.
#
# The linker is asked for the public API only (mpv_*, av*, swr_*, sws_*), which pulls in exactly the
# objects those need, as the static link into an app does. Every global symbol pulled in stays
# exported.
#
#   Scripts/build-mpvcore.sh [MPVKit version]     (default 1.0.0)
#
# Output: build/MPVCore.xcframework and build/MPVCore.xcframework.zip with its SwiftPM checksum.

set -euo pipefail

VERSION="${1:-1.0.0}"
MIN_OS="26.0"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/build/mpvcore"
# Kept between runs: SwiftPM updates it in place, and its read-only files are awkward to delete.
FETCH="$ROOT/build/mpvkit-fetch"
OUT="$ROOT/build"
NAME="MPVCore"

# The libraries of MPVKit's LGPL product ("MPVKit"); Libluajit is only part of it on macOS.
LIBS=(Libmpv Libavcodec Libavdevice Libavfilter Libavformat Libavutil Libswresample Libswscale
      Libssl Libcrypto Libass Libfreetype Libfribidi Libharfbuzz MoltenVK Libshaderc_combined lcms2
      Libplacebo Libdovi Libunibreak gmp nettle hogweed gnutls Libdav1d Libuavs3d Libuchardet Libbluray)
# Headers for the modules clients import. The rest are internal to the framework.
HEADER_LIBS=(Libavcodec Libavformat Libavutil Libswresample Libswscale)

# slice name | SDK | architectures | target triple suffix | MPVKit slice name pattern
SLICES=(
  "ios-arm64|iphoneos|arm64|ios$MIN_OS|ios-arm64"
  "ios-simulator|iphonesimulator|arm64 x86_64|ios$MIN_OS-simulator|ios-*-simulator"
  "macos|macosx|arm64 x86_64|macos$MIN_OS|macos-*"
  "xros-arm64|xros|arm64|xros$MIN_OS|xros-arm64"
  "xros-simulator|xrsimulator|arm64|xros$MIN_OS-simulator|xros-*-simulator"
  "tvos-arm64|appletvos|arm64|tvos$MIN_OS|tvos-arm64*"
  "tvos-simulator|appletvsimulator|arm64 x86_64|tvos$MIN_OS-simulator|tvos-*-simulator"
)

rm -rf "$WORK"
mkdir -p "$WORK"

# MARK: Fetch MPVKit's prebuilt libraries through SwiftPM, which verifies their checksums.
echo "Fetching MPVKit $VERSION"
mkdir -p "$FETCH/Sources/Fetch"
cat > "$FETCH/Package.swift" <<EOF
// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "Fetch",
    dependencies: [.package(url: "https://github.com/mpvkit/MPVKit.git", exact: "$VERSION")],
    targets: [.target(name: "Fetch", dependencies: [.product(name: "MPVKit", package: "MPVKit")])]
)
EOF
touch "$FETCH/Sources/Fetch/Fetch.swift"
swift package --package-path "$FETCH" resolve >/dev/null
ARTIFACTS="$FETCH/.build/artifacts/mpvkit"
[ -d "$ARTIFACTS/Libmpv" ] || { echo "MPVKit's libraries were not downloaded to $ARTIFACTS" >&2; exit 1; }

# The static library of one MPVKit library in one slice: a framework binary or a plain .a.
library_in() {
  local lib="$1" pattern="$2" dir
  for dir in "$ARTIFACTS/$lib/$lib.xcframework"/$pattern; do
    [ -d "$dir" ] || continue
    if [ -f "$dir/$lib.framework/$lib" ]; then echo "$dir/$lib.framework/$lib"; return; fi
    if [ -f "$dir/$lib.framework/Versions/A/$lib" ]; then echo "$dir/$lib.framework/Versions/A/$lib"; return; fi
    local archive; archive=$(ls "$dir"/*.a 2>/dev/null | head -1)
    if [ -n "$archive" ]; then echo "$archive"; return; fi
  done
}

headers_in() {
  local lib="$1" pattern="$2" dir
  for dir in "$ARTIFACTS/$lib/$lib.xcframework"/$pattern; do
    for headers in "$dir/$lib.framework/Headers" "$dir/$lib.framework/Versions/A/Headers"; do
      [ -d "$headers" ] && { echo "$headers"; return; }
    done
  done
}

# Public API symbols of all libraries in a slice, as linker requests.
api_requests() {
  local pattern="$1" arch="$2" lib file
  for lib in "${LIBS[@]}"; do
    file=$(library_in "$lib" "$pattern")
    [ -n "$file" ] || continue
    nm -g --defined-only -arch "$arch" "$file" 2>/dev/null | awk 'NF==3 {print $3}'
  done | grep -E '^_(mpv_|av|swr_|sws_|swscale_|swresample_)' | grep -v '^_avpriv_' | sort -u \
       | sed 's/^/-Wl,-u,/'
}

write_info_plist() {
  local file="$1" platform="$2"
  local minimum_key="MinimumOSVersion"
  [ "$platform" = "macosx" ] && minimum_key="LSMinimumSystemVersion"
  cat > "$file" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>wtf.map.$NAME</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>$minimum_key</key><string>$MIN_OS</string>
</dict>
</plist>
EOF
}

# Headers in one folder per library. FFmpeg's headers include each other as "libavutil/x.h", which
# only resolved because each sat in a framework of that name; here they become relative paths.
copy_headers() {
  local pattern="$1" destination="$2" lib headers folder
  mkdir -p "$destination"
  cp -R "$(headers_in Libmpv "$pattern")/mpv" "$destination/mpv"
  for lib in "${HEADER_LIBS[@]}"; do
    headers=$(headers_in "$lib" "$pattern")
    folder=$(echo "$lib" | sed 's/^Lib/lib/')
    mkdir -p "$destination/$folder"
    cp "$headers"/*.h "$destination/$folder/"
  done
  find "$destination" -name '*.h' -exec sed -i '' -E 's@#include "(libav[a-z]+|libsw[a-z]+)/@#include "../\1/@' {} +
}

# One submodule per library, listing its headers: umbrella directories don't resolve inside a
# framework's Headers folder. Swift clients import the submodules (import MPVCore.avformat).
write_module_map() {
  local file="$1" headers="$2" sdk="$3" target="$4" folder header
  mkdir -p "$(dirname "$file")"
  {
    echo "framework module $NAME [system] {"
    for folder in mpv $(for lib in "${HEADER_LIBS[@]}"; do echo "$lib" | sed 's/^Lib/lib/'; done); do
      echo "    module ${folder#lib} {"
      for header in $(cd "$headers" && ls "$folder"/*.h); do
        # Headers for other platforms' APIs (Direct3D, VA-API, CUDA, ...) don't compile here.
        if xcrun --sdk "$sdk" clang -fsyntax-only -target "$target" -x c "$headers/$header" 2>/dev/null; then
          echo "        header \"$header\""
        fi
      done
      echo "        export *"
      echo "    }"
    done
    echo "}"
  } > "$file"
}

# mpv's macOS build contains Swift, which needs the Swift libraries' search paths.
TOOLCHAIN="$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain"
FRAMEWORK_ARGS=()
for slice in "${SLICES[@]}"; do
  IFS='|' read -r name sdk archs triple pattern <<< "$slice"
  echo "Linking $name"
  sysroot=$(xcrun --sdk "$sdk" --show-sdk-path)
  slice_dir="$WORK/$name"
  mkdir -p "$slice_dir"

  thin_binaries=()
  for arch in $archs; do
    arch_dir="$slice_dir/$arch"
    mkdir -p "$arch_dir"
    archives=()
    for lib in "${LIBS[@]}" $([ "$sdk" = macosx ] && echo Libluajit); do
      file=$(library_in "$lib" "$pattern")
      [ -n "$file" ] || { echo "  $lib has no $pattern slice" >&2; exit 1; }
      if [ "$(lipo -archs "$file")" != "$arch" ]; then
        lipo -thin "$arch" "$file" -output "$arch_dir/$lib.a"
        file="$arch_dir/$lib.a"
      fi
      archives+=("$file")
    done
    api_requests "$pattern" "$arch" > "$arch_dir/requests.txt"

    frameworks=(AVFoundation CoreAudio AudioToolbox CoreVideo CoreFoundation CoreMedia Metal VideoToolbox
                Foundation IOSurface QuartzCore CoreGraphics CoreText Security)
    if [ "$sdk" = macosx ]; then frameworks+=(AppKit IOKit OpenGL); else frameworks+=(UIKit OpenGLES); fi
    framework_flags=()
    for framework in "${frameworks[@]}"; do framework_flags+=(-framework "$framework"); done

    install_name="@rpath/$NAME.framework/$NAME"
    [ "$sdk" = macosx ] && install_name="@rpath/$NAME.framework/Versions/A/$NAME"
    xcrun --sdk "$sdk" clang -dynamiclib -target "$arch-apple-$triple" -isysroot "$sysroot" \
      -install_name "$install_name" -compatibility_version 1 -current_version 1 \
      @"$arch_dir/requests.txt" "${archives[@]}" "${framework_flags[@]}" \
      -lbz2 -liconv -lexpat -lresolv -lxml2 -lz -lc++ \
      -L "$TOOLCHAIN/usr/lib/swift/$sdk" -L "$sysroot/usr/lib/swift" \
      -Wl,-no_warn_duplicate_libraries \
      -o "$arch_dir/$NAME"
    thin_binaries+=("$arch_dir/$NAME")
  done

  framework="$slice_dir/$NAME.framework"
  if [ "$sdk" = macosx ]; then
    # macOS frameworks are versioned bundles.
    mkdir -p "$framework/Versions/A/Resources"
    lipo -create "${thin_binaries[@]}" -output "$framework/Versions/A/$NAME"
    copy_headers "$pattern" "$framework/Versions/A/Headers" "$sdk" "arm64-apple-$triple"
    write_module_map "$framework/Versions/A/Modules/module.modulemap" "$framework/Versions/A/Headers" "$sdk" "arm64-apple-$triple"
    write_info_plist "$framework/Versions/A/Resources/Info.plist" "$sdk"
    ln -s A "$framework/Versions/Current"
    for item in "$NAME" Headers Modules Resources; do ln -s "Versions/Current/$item" "$framework/$item"; done
  else
    mkdir -p "$framework"
    lipo -create "${thin_binaries[@]}" -output "$framework/$NAME"
    copy_headers "$pattern" "$framework/Headers"
    write_module_map "$framework/Modules/module.modulemap" "$framework/Headers" "$sdk" "arm64-apple-$triple"
    write_info_plist "$framework/Info.plist" "$sdk"
  fi
  FRAMEWORK_ARGS+=(-framework "$framework")
done

rm -rf "$OUT/$NAME.xcframework" "$OUT/$NAME.xcframework.zip"
xcodebuild -create-xcframework "${FRAMEWORK_ARGS[@]}" -output "$OUT/$NAME.xcframework" >/dev/null
(cd "$OUT" && ditto -c -k --norsrc --keepParent "$NAME.xcframework" "$NAME.xcframework.zip")
echo "Built $OUT/$NAME.xcframework"
echo "Checksum: $(swift package compute-checksum "$OUT/$NAME.xcframework.zip")"
