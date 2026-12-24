#!/bin/bash
# Exercise both Swift Testing entry points without a real ADB server.
set -euo pipefail
cd "$(dirname "$0")/.."
unset METALCAST_FILE_TRANSPORT METALCAST_FILE_SERIAL METALCAST_FILE_INTERRUPT METALCAST_FILE_LARGE
unset METALCAST_CONTROL_SERIALS METALCAST_TEST_RECORDING_DISK METALCAST_SOAK_RECOVERY
unset METALCAST_REAL_DEVICE_TEST METALCAST_MIRROR_TRANSPORTS METALCAST_ENCODER_TRANSPORTS
unset METALCAST_CONTROL_TRANSPORTS METALCAST_WIRELESS_VIDEO_TRANSPORT METALCAST_MUMU_DISPLAY_TRANSPORT METALCAST_MUMU_READONLY_TRANSPORT
unset METALCAST_ICON_SMOKE METALCAST_CLONE_EMULATOR ANDROID_ADB_SERVER_PORT ANDROID_ADB_SERVER_ADDRESS
export METALCAST_OFFLINE_TESTS=1
export ADB_SERVER_SOCKET=tcp:127.0.0.1:1

log=$(mktemp -t metalcast-tests)
trap 'rm -f "$log"' EXIT
for configuration in debug release; do
    if ! swift test -c "$configuration" "$@" 2>&1 | tee "$log"; then
        status=("${PIPESTATUS[@]}")
        echo "$configuration failed: swift test=${status[0]} tee=${status[1]}" >&2
        exit 1
    fi
    if ! grep -Eq 'Test run with [1-9][0-9]* tests? .*passed' "$log"; then
        echo "No successful Swift Testing run in $configuration" >&2
        exit 1
    fi
done
