#!/bin/bash
# Rebuild from a hash-pinned archive without changing bundled files or accessing signing keys.
set -euo pipefail
cd "$(dirname "$0")/.."
sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
tools="${HELPER_BUILD_TOOLS:-$sdk/build-tools/35.0.0}"
platform="${HELPER_ANDROID_JAR:-$sdk/platforms/android-35/android.jar}"
if [[ -z "${JAVA_HOME:-}" && -d /opt/homebrew/opt/openjdk@21 ]]; then
    export JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home
fi
export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH"
work=$(mktemp -d "${TMPDIR:-/tmp}/metalcast-android.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
src="${1:-$work/scrcpy-4.1.tar.gz}"
if [[ $# -eq 0 ]]; then
    curl --fail --location --retry 3 https://github.com/Genymobile/scrcpy/archive/refs/tags/v4.1.tar.gz -o "$src"
fi
shasum -a 256 -c Resources/Notices/SHA256SUMS.txt
for flavor in mumu wireless; do
    METALCAST_SERVER_OUTPUT_DIR="$work" bash AndroidHelper/mumu-server/build.sh "$src" "$flavor"
    cmp "$work/$flavor-server.jar" "Resources/$flavor-server.jar"
    echo "$flavor tests passed and JAR matches"
done

javac --release 11 -encoding UTF-8 -cp "$platform" -d "$work/classes" AndroidHelper/src/*.java
javac --release 11 -cp "$platform:$work/classes" -d "$work/tests" AndroidHelper/tests/RedroidSetupTest.java
java -ea -cp "$work/classes:$work/tests" com.justonetree.metalcast.helper.RedroidSetupTest
apk=Resources/MetalCastHelper.apk
"$tools/apksigner" verify --print-certs "$apk" > "$work/signer"
fingerprint=$(sed -n 's/^Signer #[0-9]* certificate SHA-256 digest: //p' "$work/signer")
[[ "$fingerprint" == e97277f881d7c1c33a7d6ae7620338ab02687248e890e900d2fa76c546a17cf8 ]] \
    || { echo "Unexpected Helper signer" >&2; exit 1; }
"$tools/aapt2" dump badging "$apk" > "$work/badging"
python3 - "$work/badging" <<'PY'
from pathlib import Path
from xml.etree import ElementTree
import sys
manifest = ElementTree.parse("AndroidHelper/AndroidManifest.xml").getroot()
ns = "{http://schemas.android.com/apk/res/android}"
code = Path("Resources/MetalCastHelper.version").read_text().strip()
package = "com.justonetree.metalcast.helper"
name = manifest.attrib[ns + "versionName"]
expected = f"package: name='{package}' versionCode='{code}' versionName='{name}'"
if (not code.isdigit() or code != manifest.attrib[ns + "versionCode"] or
        manifest.attrib["package"] != package or not Path(sys.argv[1]).read_text().startswith(expected)):
    sys.exit("APK package/version does not match manifest and version file")
print(f"Helper {name} ({code}) verified")
PY
