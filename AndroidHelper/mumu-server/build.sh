#!/bin/bash
# Build the pinned MuMu or wireless scrcpy server without Gradle.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
src="${1:?Pass the official scrcpy-4.1.tar.gz archive}"
flavor="${2:-mumu}"
case "$flavor" in
    mumu|wireless) variant="$repo/AndroidHelper/$flavor-server" ;;
    *) echo "Expected mumu or wireless" >&2; exit 1 ;;
esac
version=4.1
sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
platform="${ANDROID_JAR:-$sdk/platforms/android-37.2/android.jar}"
tools="${BUILD_TOOLS:-$sdk/build-tools/37.0.0}"
if [[ -z "${JAVA_HOME:-}" && -d /opt/homebrew/opt/openjdk@21 ]]; then
    export JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home
fi
export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH"
mkdir -p "$repo/.build"
work="$(mktemp -d "$repo/.build/$flavor-server.XXXXXXXX")"
hash=$(shasum -a 256 "$src" | cut -d ' ' -f1)
[[ "$hash" == 537b2ade623cb94b6edddfa5c61bf0b0af21484aa8365ea2531b686ea573249a ]] || { echo "Unexpected scrcpy source archive" >&2; exit 1; }
tar -xzf "$src" -C "$work" --strip-components=1 scrcpy-4.1/server/src/main scrcpy-4.1/LICENSE
cd "$work"
git -C "$repo" apply --directory="${work#"$repo/"}" "$here/mumu.patch"
if [[ "$flavor" == wireless ]]; then
    git -C "$repo" apply --directory="${work#"$repo/"}" "$variant/wireless.patch"
fi
cp "$variant/FramePacer.java" server/src/main/java/com/genymobile/scrcpy/video/
mkdir -p gen/com/genymobile/scrcpy classes
cat > gen/com/genymobile/scrcpy/BuildConfig.java <<JAVA
package com.genymobile.scrcpy;

public final class BuildConfig {
    public static final boolean DEBUG = false;
    public static final String VERSION_NAME = "$version";
}
JAVA
# Only these SDK parcelables are imported by scrcpy's IDisplayWindowListener.
printf '%s\n' 'parcelable android.graphics.Rect;' 'parcelable android.content.res.Configuration;' > framework.aidl
aidl=server/src/main/aidl
"$tools/aidl" -ogen -I"$aidl" "$aidl/android/content/IOnPrimaryClipChangedListener.aidl"
"$tools/aidl" -ogen -I"$aidl" -pframework.aidl "$aidl/android/view/IDisplayWindowListener.aidl"
find gen server/src/main/java -name '*.java' | LC_ALL=C sort > sources
javac -encoding UTF-8 -source 8 -target 8 -Xlint:-options -bootclasspath "$platform" \
    -cp "$tools/core-lambda-stubs.jar" -d classes @sources
find classes -name '*.class' | LC_ALL=C sort > dex-input
javac --release 11 -cp "classes:$platform" -d tests "$variant/FramePacerTest.java" "$here"/tests/*.java
java -ea -cp tests:classes com.genymobile.scrcpy.video.FramePacerTest
java -ea -cp "tests:classes:$platform" com.genymobile.scrcpy.device.StreamerTest
"$tools/d8" --release --min-api 29 --lib "$platform" --output . @dex-input
cp "$variant/NOTICE" .
TZ=UTC touch -t 202601010000 classes.dex LICENSE NOTICE
TZ=UTC zip -q -X "$flavor-server.jar" classes.dex LICENSE NOTICE
cp "$flavor-server.jar" "${METALCAST_SERVER_OUTPUT_DIR:-$repo/Resources}/$flavor-server.jar"
