#!/bin/bash
# Real, opt-in input-to-presentation benchmark. No install or device discovery by default.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${METALCAST_TOUCH_TRANSPORT:?Set the ADB transport ID of the test device with TouchProbe installed}"
export METALCAST_TOUCH_BENCH=1 METALCAST_TOUCH_SINGLE=1
swift build --build-tests
bin=$(swift build --show-bin-path)
frameworks="$(xcrun --sdk macosx --show-sdk-platform-path)/Developer/Library/Frameworks"
swiftc -parse-as-library -D DEBUG -enable-testing -I "$bin/Modules" -F "$frameworks" \
    -Xlinker -rpath -Xlinker "$frameworks" scripts/desktop-input.swift \
    @"$bin/MetalCast.product/Objects.LinkFileList" \
    "$bin/MetalCastAppTests.build/"{AppProjectionSmokeTests,DesktopClickTests,DesktopInteractionProbe}.swift.o \
    -o "$bin/DesktopInputBenchmark"
exec "$bin/DesktopInputBenchmark"
