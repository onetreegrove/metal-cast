#!/bin/bash
# Run from a clean source checkout. Only the app bundle may supply shaders.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/version.sh
metalcast_version "${1:-}"
revision="${2:?Expected source commit}"
[[ "$revision" =~ ^[0-9a-f]{40}$ ]]
name="MetalCast-$VERSION-macOS-Universal"
work=$(mktemp -d "${TMPDIR:-/tmp}/metalcast-check.XXXXXXXX")
mounted=false
cleanup() {
    if [[ "$mounted" == true ]]; then
        hdiutil detach "$work/volume" || { echo "Failed to detach $work/volume" >&2; return 1; }
    fi
    rm -rf "$work"
}
trap cleanup EXIT
(
    cd output
    shasum -a 256 "$name.dmg" "$name.zip" | cmp - SHA256SUMS.txt
    hdiutil verify "$name.dmg"
    ditto -x -k "$name.zip" "$work/zip"
    hdiutil attach -readonly -nobrowse -mountpoint "$work/volume" "$name.dmg"
)
mounted=true

if [[ ! -L "$work/volume/Applications" || "$(readlink "$work/volume/Applications")" != /Applications ]]; then
    echo "DMG must contain an Applications link pointing to /Applications" >&2
    exit 1
fi
if [[ -e "$work/zip/Applications" || -L "$work/zip/Applications" ]]; then
    echo "The Applications link belongs only in the DMG" >&2
    exit 1
fi

verify_app() {
    local app="$1" res="$1/Contents/Resources" plist="$1/Contents/Info.plist"
    local bin="$app/Contents/MacOS/MetalCast" result=0
    echo "Checking $app ($VERSION, $revision)"
    codesign --verify --deep --strict -v "$app"
    codesign -dv --verbose=4 "$app" 2>&1 | grep -Fx 'Signature=adhoc'
    [[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == com.justonetree.MetalCast ]]
    [[ "$(plutil -extract CFBundleShortVersionString raw "$plist")" == "$SHORT_VERSION" ]]
    [[ "$(plutil -extract CFBundleVersion raw "$plist")" == "$BUNDLE_VERSION" ]]
    [[ "$(plutil -extract MetalCastReleaseVersion raw "$plist")" == "$VERSION" ]]
    [[ "$(plutil -extract MetalCastRevision raw "$plist")" == "$revision" ]]
    for file in "$bin" "$res/adb"; do
        [[ -x "$file" ]]
        lipo "$file" -verify_arch arm64 x86_64
    done
    for file in adb scrcpy-server mumu-server.jar wireless-server.jar MetalCastHelper.apk MetalCastHelper.version AppIcon.icns Resources/keymap/*.json Resources/Notices/*.txt Notices/README.md; do
        file="${file#Resources/}"
        cmp "Resources/$file" "$res/$file"
    done
    cmp LICENSE "$res/Notices/MetalCast-LICENSE.txt"
    cmp CHANGELOG.md "$res/CHANGELOG.md"
    for flavor in mumu wireless; do
        cmp "AndroidHelper/$flavor-server/NOTICE" "$res/Notices/$flavor-NOTICE.txt"
    done
    cmp Sources/MetalCastMedia/Shaders.metal "$res/MetalCast_MetalCastMedia.bundle/Shaders.metal"
    # A process with no accessible SwiftPM fallback exercises only the installed shaders.
    (cd "$work" && METALCAST_OFFLINE_TESTS=1 ADB_SERVER_SOCKET=tcp:127.0.0.1:1 "$bin" --check-renderer) || result=$?
    if [[ "$result" == 77 && "${ALLOW_MISSING_METAL:-0}" == 1 ]]; then
        echo "::warning::No Metal device. Renderer needs separate GPU verification before distribution."
    elif [[ "$result" != 0 ]]; then
        echo "Renderer failed ($result)" >&2
        return "$result"
    fi
    "$res/adb" version
}
verify_app "$work/zip/MetalCast.app"
verify_app "$work/volume/MetalCast.app"
diff -qr "$work/zip/MetalCast.app/Contents" "$work/volume/MetalCast.app/Contents"
echo "Verified $name"
