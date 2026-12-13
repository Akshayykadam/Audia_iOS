#!/bin/bash
# Shared dependency renaming for flat iOS and versioned Catalyst frameworks.
rename_ffmpegkit_frameworks() {
    local helper_dir
    helper_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    python3 "$helper_dir/rename_ffmpeg_frameworks.py" "$FFMPEG_KIT_XCF"
}
