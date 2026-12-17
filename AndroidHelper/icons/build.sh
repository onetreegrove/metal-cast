#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
platform="${ANDROID_JAR:-$sdk/platforms/android-35/android.jar}"
tools="${BUILD_TOOLS:-$sdk/build-tools/35.0.0}"
if [[ -z "${JAVA_HOME:-}" && -d /opt/homebrew/opt/openjdk@21 ]]; then
    export JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home
fi
export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH"
mkdir -p .build
work="$(mktemp -d .build/desktop-icons.XXXXXXXX)"
javac --release 11 -classpath "$platform" -d "$work" AndroidHelper/icons/DesktopIcons.java
"$tools/d8" --min-api 29 --lib "$platform" --output "$work/icons.jar" "$work/com/justonetree/metalcast/DesktopIcons.class"
cp "$work/icons.jar" Resources/desktop-icons.jar
