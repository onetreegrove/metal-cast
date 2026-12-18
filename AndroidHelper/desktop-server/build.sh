#!/bin/bash
# Build the optional, desktop-only scrcpy 5.1 server without Gradle.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
src="${1:?Pass the path to a scrcpy Git checkout containing tag v5.1}"
revision=3d624f8bab1295f3e8afc104296024128f62189a
sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
platform="${ANDROID_JAR:-$sdk/platforms/android-37.2/android.jar}"
tools="${BUILD_TOOLS:-$sdk/build-tools/37.0.0}"
if [[ -z "${JAVA_HOME:-}" && -d /opt/homebrew/opt/openjdk@21 ]]; then
    export JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home
fi
export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH"
mkdir -p "$repo/.build"
work="$(mktemp -d "$repo/.build/desktop-server.XXXXXXXX")"
git -C "$src" archive "$revision" server/src/main LICENSE | tar -xf - -C "$work"
cd "$work"
git -C "$repo" apply --directory="${work#"$repo/"}" "$here/metalcast.patch"
mkdir -p gen/com/genymobile/scrcpy classes
cat > gen/com/genymobile/scrcpy/BuildConfig.java <<'JAVA'
package com.genymobile.scrcpy;

public final class BuildConfig {
    public static final boolean DEBUG = false;
    public static final String VERSION_NAME = "5.1";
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
"$tools/d8" --release --min-api 29 --lib "$platform" --output . @dex-input
cp "$here/NOTICE" NOTICE
# Include attribution inside the distributed JAR. Normalize timestamps for repeat builds.
TZ=UTC touch -t 202601010000 classes.dex LICENSE NOTICE
TZ=UTC zip -q -X desktop-server.jar classes.dex LICENSE NOTICE
cp desktop-server.jar "$repo/Resources/desktop-server.jar"
