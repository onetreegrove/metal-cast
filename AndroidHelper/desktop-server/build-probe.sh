#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
platform="${ANDROID_JAR:-$sdk/platforms/android-37.2/android.jar}"
tools="${BUILD_TOOLS:-$sdk/build-tools/37.0.0}"
if [[ -z "${JAVA_HOME:-}" && -d /opt/homebrew/opt/openjdk@21 ]]; then
    export JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home
fi
export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH"
mkdir -p .build
work=$(mktemp -d .build/encoder-probe.XXXXXXXX)
javac --release 11 -classpath "$platform" -d "$work" AndroidHelper/desktop-server/tests/EncoderProbe.java
"$tools/d8" --release --min-api 29 --lib "$platform" --output .build/encoder-probe.jar \
  "$work/com/justonetree/metalcast/test/EncoderProbe.class"
