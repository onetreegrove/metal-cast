#!/bin/bash
# ENOSPC fault test on a new bounded image. No writes to any existing volume's root.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/metalcast-recording.XXXXXXXX")
mounted=false
cleanup() {
    if [[ "$mounted" == true ]]; then hdiutil detach "$work/volume" || return 1; fi
    rm -rf "$work"
}
trap cleanup EXIT
hdiutil create -size 16m -fs HFS+ -volname MetalCastRecordingTest "$work/scratch.dmg"
hdiutil attach -nobrowse -mountpoint "$work/volume" "$work/scratch.dmg"
mounted=true
METALCAST_TEST_RECORDING_DISK="$work/volume" METALCAST_OFFLINE_TESTS=1 ADB_SERVER_SOCKET=tcp:127.0.0.1:1 \
    swift test --filter RecordingTests/fullScratchDisk 2>&1 | tee "$work/test.log"
grep -q 'fullScratchDisk() passed' "$work/test.log"
