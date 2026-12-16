#!/bin/bash
# Build QingyunCam.dylib directly with Xcode clang (no Theos required).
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
    -framework QuartzCore
    -framework Accelerate
)

SRCS=(Sources/*.m)
OUTPUTS=()
for arch in $ARCHS; do
    out="$OUT/QingyunCam-$arch.dylib"
    echo "==> compiling $arch (iOS $MIN_IOS)"
    xcrun --sdk iphoneos clang \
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
        -install_name "@rpath/QingyunCam.dylib" \
        "${FRAMEWORKS[@]}" \
        -o "$out" \
        "${SRCS[@]}"
    OUTPUTS+=("$out")
done

if [ "${#OUTPUTS[@]}" -gt 1 ]; then
    lipo -create "${OUTPUTS[@]}" -output "$OUT/QingyunCam.dylib"
else
    cp "${OUTPUTS[0]}" "$OUT/QingyunCam.dylib"
fi

if command -v codesign >/dev/null 2>&1; then
    codesign --force --sign - "$OUT/QingyunCam.dylib" || \
        echo "warning: ad-hoc codesign failed; TrollFools may sign it for you, or use ldid -S"
fi
if command -v ldid >/dev/null 2>&1; then
    ldid -S "$OUT/QingyunCam.dylib" || true
fi

echo "built: $OUT/QingyunCam.dylib"
file "$OUT/QingyunCam.dylib" || true
