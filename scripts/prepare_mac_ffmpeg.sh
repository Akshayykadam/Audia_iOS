#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
FFMPEG_KIT_XCF="$ROOT/build/ffmpeg-kit-mac-xcframeworks"
SOURCE="$ROOT/build/ffmpeg-kit-next"
TAG=v9.0.0
REVISION=a724ed99583dcfe2af497c794fdd6b24ddd54a4e
source "$ROOT/scripts/ffmpeg_frameworks.sh"

# Validate every library rather than accepting an iOS-only cache directory.
has_lame() {
    local lib="$1/fk_libavcodec.xcframework/ios-arm64-maccatalyst/fk_libavcodec.framework/Versions/A/fk_libavcodec"
    [ -f "$lib" ] && strings "$lib" | grep -q "libmp3lame"
}

if python3 "$ROOT/scripts/validate_mac_ffmpeg.py" "$FFMPEG_KIT_XCF" 2>/dev/null && has_lame "$FFMPEG_KIT_XCF"; then
    exit 0
fi
# A previously built staged bundle can populate a fresh local output cache.
if python3 "$ROOT/scripts/validate_mac_ffmpeg.py" "$ROOT/build/ffmpeg-catalyst-staged" 2>/dev/null && has_lame "$ROOT/build/ffmpeg-catalyst-staged"; then
    python3 "$ROOT/scripts/merge_xcframeworks.py" "$ROOT/build/ffmpeg-catalyst-staged" "$FFMPEG_KIT_XCF"
    exit 0
fi
for dependency in gsed pkg-config autoconf automake glibtool; do
    if ! command -v "$dependency" >/dev/null; then
        echo "Missing $dependency. Install build tools with: brew install gnu-sed pkg-config autoconf automake libtool" >&2
        exit 1
    fi
done
mkdir -p "$ROOT/build"
if [ ! -d "$SOURCE/.git" ]; then
    git clone --depth 1 --branch "$TAG" https://github.com/arthenica/ffmpeg-kit-next.git "$SOURCE"
fi
if [ "$(git -C "$SOURCE" rev-parse HEAD)" != "$REVISION" ]; then
    echo "Unexpected FFmpegKit revision in $SOURCE; expected $REVISION" >&2
    exit 1
fi
(
    cd "$SOURCE"
    SED=gsed ./ios.sh -x --spm --enable-lib-openssl --enable-lib-lame \
        --disable-arch-arm64 --disable-arch-arm64-simulator --disable-arch-arm64e \
        --disable-arch-x86-64 --disable-arch-x86-64-mac-catalyst \
        --mac-catalyst-target=16.0
)
# Keep Mac dependencies separate from the tracked iOS binary cache.
STAGED="$ROOT/build/ffmpeg-catalyst-staged"
rm -rf "$STAGED"
cp -R "$SOURCE/prebuilt/bundle-apple-xcframework-ios-16.0" "$STAGED"
FFMPEG_KIT_XCF="$STAGED"
rename_ffmpegkit_frameworks
python3 "$ROOT/scripts/validate_mac_ffmpeg.py" "$STAGED"
python3 "$ROOT/scripts/merge_xcframeworks.py" "$STAGED" "$ROOT/build/ffmpeg-kit-mac-xcframeworks"
python3 "$ROOT/scripts/validate_mac_ffmpeg.py" "$ROOT/build/ffmpeg-kit-mac-xcframeworks"
