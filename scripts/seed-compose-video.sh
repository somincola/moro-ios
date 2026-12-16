#!/bin/bash
# Generate a local, disposable color-bar asset for ComposeMediaPasteUITests.
set -euo pipefail
id="${1:?Pass the UDID of a booted, disposable iOS simulator}"
if ! [[ "$id" =~ ^[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$ ]] ||
    ! xcrun simctl list devices booted | grep -F "($id)" >/dev/null; then
    echo "Expected a specific booted simulator UDID" >&2
    exit 1
fi
command -v ffmpeg >/dev/null || { echo "Install ffmpeg or import a short video manually" >&2; exit 1; }
directory="$(mktemp -d)"
trap 'rm -f "$directory/moro-test.mp4"; rmdir "$directory"' EXIT
ffmpeg -loglevel error -f lavfi -i testsrc2=size=480x320:rate=24 -t 5 \
    -c:v libx264 -pix_fmt yuv420p -movflags +faststart "$directory/moro-test.mp4"
xcrun simctl addmedia "$id" "$directory/moro-test.mp4"
