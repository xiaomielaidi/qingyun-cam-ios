#!/bin/bash
# Build QingFengCam.dylib directly with Xcode clang (no Theos required).
# Requires macOS + Xcode (iPhoneOS SDK).
set -euo pipefail

cd "$(dirname "$0")/.."
OUT="build"
mkdir -p "$OUT"

if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
    echo "error: Xcode iOS SDK not found (run on macOS with Xcode installed)" >&2
    exit 1
fi
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
ARCHS="${ARCHS:-arm64 arm64e}"
MIN_IOS="${MIN_IOS:-14.0}"

FRAMEWORKS=(
    -framework UIKit
    -framework Foundation
    -framework AVFoundation
    -framework CoreMedia
    -framework CoreVideo
    -framework VideoToolbox
    -framework AudioToolbox
    -framework CoreImage
    -framework CoreGraphics
    -framework CoreFoundation
    -framework QuartzCore
    -framework Accelerate
    -framework PhotosUI
    -framework UniformTypeIdentifiers
)

announce_errors() {
    local log="$1"
    # Surface compiler/linker errors as GitHub Actions annotations (visible without opening raw logs).
    {
        grep -E "error:|fatal error:|ld: |undefined symbol|clang: error" "$log" | head -40
        grep -A30 "Undefined symbols" "$log" | head -40
    } | while IFS= read -r line; do
        [ -z "$line" ] && continue
        line="$(printf '%s' "$line" | sed 's/%/%25/g; s/\r/%0D/g; s/\n/%0A/g')"
        echo "::error::$line"
    done
}

SRCS=(Sources/*.m)
OUTPUTS=()
for arch in $ARCHS; do
    out="$OUT/QingFengCam-$arch.dylib"
    clog="$OUT/clang-$arch.log"
    echo "==> compiling $arch (iOS $MIN_IOS)"
    if ! xcrun --sdk iphoneos clang \
        -arch "$arch" \
        -miphoneos-version-min="$MIN_IOS" \
        -target "${arch}-apple-ios${MIN_IOS}" \
        -isysroot "$SDK" \
        -dynamiclib \
        -fobjc-arc \
        -fobjc-exceptions \
        -O2 \
        -Wall \
        -Wno-deprecated-declarations \
        -Wno-unguarded-availability-new \
        -I Sources \
        -install_name "@rpath/QingFengCam.dylib" \
        "${FRAMEWORKS[@]}" \
        -o "$out" \
        "${SRCS[@]}" >"$clog" 2>&1; then
        cat "$clog"
        announce_errors "$clog"
        echo "::error::clang failed for $arch"
        exit 1
    fi
    cat "$clog"
    OUTPUTS+=("$out")
done

if [ "${#OUTPUTS[@]}" -gt 1 ]; then
    lipo -create "${OUTPUTS[@]}" -output "$OUT/QingFengCam.dylib"
else
    cp "${OUTPUTS[0]}" "$OUT/QingFengCam.dylib"
fi

if command -v codesign >/dev/null 2>&1; then
    codesign --force --sign - "$OUT/QingFengCam.dylib" || \
        echo "warning: ad-hoc codesign failed; TrollFools may sign it for you, or use ldid -S"
fi
if command -v ldid >/dev/null 2>&1; then
    ldid -S "$OUT/QingFengCam.dylib" || true
fi

echo "built: $OUT/QingFengCam.dylib"
file "$OUT/QingFengCam.dylib" || true
