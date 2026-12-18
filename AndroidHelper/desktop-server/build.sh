#!/bin/bash
# Build a pinned, desktop-only scrcpy server without Gradle.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
src="${1:?Pass the path to a scrcpy Git checkout or the official 4.1 source archive}"
version="${2:-5.1}"
case "$version" in
    5.1) revision=3d624f8bab1295f3e8afc104296024128f62189a; output=desktop-server.jar ;;
    4.1) revision=2926c06c5dc3064ae6d8db706f1a98a37cfcf3f0; output=desktop-server-4.1.jar ;;
    *) echo "Unsupported scrcpy version" >&2; exit 1 ;;
esac
sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
platform="${ANDROID_JAR:-$sdk/platforms/android-37.2/android.jar}"
tools="${BUILD_TOOLS:-$sdk/build-tools/37.0.0}"
if [[ -z "${JAVA_HOME:-}" && -d /opt/homebrew/opt/openjdk@21 ]]; then
    export JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home
fi
export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH"
mkdir -p "$repo/.build"
work="$(mktemp -d "$repo/.build/desktop-server.XXXXXXXX")"
if [[ "$version" == 4.1 && -f "$src" ]]; then
    hash=$(shasum -a 256 "$src" | cut -d ' ' -f1)
    [[ "$hash" == 537b2ade623cb94b6edddfa5c61bf0b0af21484aa8365ea2531b686ea573249a ]] || exit 1
    tar -xzf "$src" -C "$work" --strip-components=1 scrcpy-4.1/server/src/main scrcpy-4.1/LICENSE
else
    git -C "$src" archive "$revision" server/src/main LICENSE | tar -xf - -C "$work"
fi
cd "$work"
git -C "$repo" apply --directory="${work#"$repo/"}" "$here/metalcast.patch"
git -C "$repo" apply --directory="${work#"$repo/"}" "$here/network.patch"
git -C "$repo" apply --directory="${work#"$repo/"}" "$here/interaction.patch"
git -C "$repo" apply --directory="${work#"$repo/"}" "$here/timing.patch"
git -C "$repo" apply --directory="${work#"$repo/"}" "$here/direct-input.patch"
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
javac --release 11 -cp "classes:$platform" -d tests "$here/tests/TimingTest.java"
java -ea -cp "classes:tests:$platform" com.genymobile.scrcpy.control.TimingTest
"$tools/d8" --release --min-api 29 --lib "$platform" --output . @dex-input
sed "s/scrcpy v5.1/scrcpy v$version/" "$here/NOTICE" > NOTICE
# Include attribution inside the distributed JAR. Normalize timestamps for repeat builds.
TZ=UTC touch -t 202601010000 classes.dex LICENSE NOTICE
TZ=UTC zip -q -X desktop-server.jar classes.dex LICENSE NOTICE
cp desktop-server.jar "$repo/Resources/$output"
