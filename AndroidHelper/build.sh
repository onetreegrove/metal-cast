#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
tools="${BUILD_TOOLS:-$sdk/build-tools/35.0.0}"
platform="${ANDROID_JAR:-$sdk/platforms/android-35/android.jar}"
if [[ -z "${JAVA_HOME:-}" && -d /opt/homebrew/opt/openjdk@21 ]]; then
    export JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home
fi
export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH"
[[ -f "$platform" && -x "$tools/aapt2" ]] || { echo "Android SDK 35 and Build Tools 35.0.0 required" >&2; exit 1; }
# Preserve the signing identity across builds. No keys or passwords in the repo.
keys="${METALCAST_SIGNING_DIR:-$HOME/Library/Application Support/MetalCast/HelperSigning}"
src=AndroidHelper
dest=Resources/MetalCastHelper.apk
if [[ "${1:-}" == "--fixture" ]]; then
    src=AndroidHelper/fixture
    dest=.build/CloneProbe.apk
    keys=.build/clone-probe-signing
elif [[ "${1:-}" == "--touch-fixture" ]]; then
    src=AndroidHelper/touch-fixture
    dest=.build/TouchProbe.apk
    keys=.build/touch-probe-signing
fi
umask 077
mkdir -p "$keys" .build
if [[ ! -e "$keys/helper.p12" && ! -e "$keys/password" ]]; then
    openssl rand -hex 32 > "$keys/password"
    keytool -genkeypair -alias metalcast -keyalg RSA -keysize 3072 -validity 10000 \
        -keystore "$keys/helper.p12" -storetype PKCS12 -storepass:file "$keys/password" \
        -dname 'CN=MetalCast Helper' -noprompt
fi
work="$(mktemp -d "$root/.build/helper-build.XXXXXXXX")"
mkdir "$work/classes"
if [[ -d "$src/res" ]]; then
    "$tools/aapt2" compile --dir "$src/res" -o "$work/res.zip"
    "$tools/aapt2" link -I "$platform" --manifest "$src/AndroidManifest.xml" -o "$work/base.apk" "$work/res.zip"
else
    "$tools/aapt2" link -I "$platform" --manifest "$src/AndroidManifest.xml" -o "$work/base.apk"
fi
javac --release 11 -encoding UTF-8 -classpath "$platform" -d "$work/classes" "$src"/src/*.java
if [[ "$src" == AndroidHelper ]]; then
    javac --release 11 -classpath "$platform:$work/classes" -d "$work/tests" AndroidHelper/tests/RedroidSetupTest.java
    java -ea -classpath "$work/classes:$work/tests" com.justonetree.metalcast.helper.RedroidSetupTest
fi
jar cf "$work/app.jar" -C "$work/classes" .
"$tools/d8" --min-api 29 --lib "$platform" --output "$work" "$work/app.jar"
(cd "$work" && zip -q base.apk classes.dex)
"$tools/zipalign" -f 4 "$work/base.apk" "$work/aligned.apk"
"$tools/apksigner" sign --ks "$keys/helper.p12" --ks-pass "file:$keys/password" \
    --out "$work/MetalCastHelper.apk" "$work/aligned.apk"
"$tools/apksigner" verify --verbose --print-certs "$work/MetalCastHelper.apk"
chmod 644 "$work/MetalCastHelper.apk"
if [[ "$dest" == Resources/* ]]; then
    version=$("$tools/aapt2" dump badging "$work/MetalCastHelper.apk" | sed -n "s/^package: name='com.justonetree.metalcast.helper' versionCode='\([0-9]*\)'.*/\1/p")
    [[ "$version" =~ ^[0-9]+$ ]] || { echo "Unexpected helper package or version" >&2; exit 1; }
    echo "$version" > "$work/MetalCastHelper.version"
    chmod 644 "$work/MetalCastHelper.version"
    mv "$work/MetalCastHelper.version" Resources/
fi
mv "$work/MetalCastHelper.apk" "$dest"
