#!/bin/bash
set -euo pipefail

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$DIR"

source scripts/version.sh
UNIVERSAL=false
PACKAGE=false
REQUESTED=
while [[ $# -gt 0 ]]; do
    case "$1" in
        --universal) UNIVERSAL=true ;;
        --package) PACKAGE=true ;;
        --version)
            [[ $# -ge 2 && -z "$REQUESTED" && -n "$2" ]] || { echo "Expected one version" >&2; exit 1; }
            REQUESTED="$2"
            shift ;;
        *) echo "Unknown argument: $1" >&2; exit 1 ;;
    esac
    shift
done

if [[ "$PACKAGE" == false && -z "$REQUESTED" ]]; then REQUESTED=$(cat VERSION); fi
metalcast_version "$REQUESTED"
REVISION=$(git rev-parse --verify HEAD 2>/dev/null || echo "${METALCAST_BUILD_SHA:-local}")
[[ "$REVISION" == local || "$REVISION" =~ ^[a-f0-9]{40}$ ]] || exit 1
if [[ -n "${GITHUB_SHA:-}" && "$REVISION" != "$GITHUB_SHA" ]]; then
    echo "Wrong checkout" >&2
    exit 1
fi
shasum -a 256 -c Resources/Notices/SHA256SUMS.txt

echo "🔨 [Build] 正在构建 MetalCast v${VERSION} Release 版本..."

APP_NAME="MetalCast.app"
OUTPUT_DIR="$DIR/output"
mkdir -p "$OUTPUT_DIR"
if [[ "$PACKAGE" == true ]]; then
    ARCH_SUFFIX="Universal"
    if [[ "$UNIVERSAL" != true ]]; then ARCH_SUFFIX="$(uname -m)"; fi
    DMG_NAME="MetalCast-${VERSION}-macOS-${ARCH_SUFFIX}.dmg"
    ZIP_NAME="MetalCast-${VERSION}-macOS-${ARCH_SUFFIX}.zip"
    for file in "$DMG_NAME" "$ZIP_NAME" SHA256SUMS.txt; do
        [[ ! -e "$OUTPUT_DIR/$file" && ! -L "$OUTPUT_DIR/$file" ]] || { echo "Output already exists: $file" >&2; exit 1; }
    done
fi
stage=$(mktemp -d "$OUTPUT_DIR/.build.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
PAYLOAD="$stage/payload"
APP_DIR="$PAYLOAD/$APP_NAME"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

if [ "$UNIVERSAL" = true ]; then
    echo "🌐 [Universal] 正在编译 arm64 与 x86_64 双架构通用二进制..."
    swift build -c release --triple arm64-apple-macosx
    swift build -c release --triple x86_64-apple-macosx

    echo "🔗 [Lipo] 合并生成 Universal 二进制..."
    lipo -create \
        .build/arm64-apple-macosx/release/MetalCast \
        .build/x86_64-apple-macosx/release/MetalCast \
        -output "$APP_DIR/Contents/MacOS/MetalCast"

    # Copy bundle resource
    if [ -d ".build/arm64-apple-macosx/release/MetalCast_MetalCastMedia.bundle" ]; then
        cp -R .build/arm64-apple-macosx/release/MetalCast_MetalCastMedia.bundle "$APP_DIR/Contents/Resources/"
    elif [ -d ".build/x86_64-apple-macosx/release/MetalCast_MetalCastMedia.bundle" ]; then
        cp -R .build/x86_64-apple-macosx/release/MetalCast_MetalCastMedia.bundle "$APP_DIR/Contents/Resources/"
    fi
else
    echo "⚡️ [Native] 编译当前架构二进制..."
    swift build -c release
    cp .build/release/MetalCast "$APP_DIR/Contents/MacOS/"
    if [ -d ".build/release/MetalCast_MetalCastMedia.bundle" ]; then
        cp -R .build/release/MetalCast_MetalCastMedia.bundle "$APP_DIR/Contents/Resources/"
    fi
fi

# 2. 复制内置通用 adb, scrcpy-server、应用图标与预设键鼠映射配置
cp Resources/adb "$APP_DIR/Contents/Resources/"
cp Resources/scrcpy-server Resources/mumu-server.jar Resources/wireless-server.jar "$APP_DIR/Contents/Resources/"
cp Resources/MetalCastHelper.apk Resources/MetalCastHelper.version "$APP_DIR/Contents/Resources/"
cp -R Resources/keymap "$APP_DIR/Contents/Resources/"
cp -R Resources/Notices "$APP_DIR/Contents/Resources/"
cp LICENSE "$APP_DIR/Contents/Resources/Notices/MetalCast-LICENSE.txt"
for flavor in mumu wireless; do
    cp "AndroidHelper/$flavor-server/NOTICE" "$APP_DIR/Contents/Resources/Notices/$flavor-NOTICE.txt"
done
cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/"
cp CHANGELOG.md "$APP_DIR/Contents/Resources/"
chmod +x "$APP_DIR/Contents/Resources/adb"
chmod +x "$APP_DIR/Contents/MacOS/MetalCast"

# 3. 生成 Info.plist
cat <<EOF > "$APP_DIR/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>MetalCast</string>
    <key>CFBundleIdentifier</key>
    <string>com.justonetree.MetalCast</string>
    <key>CFBundleName</key>
    <string>MetalCast</string>
    <key>CFBundleDisplayName</key>
    <string>MetalCast</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${SHORT_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUNDLE_VERSION}</string>
    <key>MetalCastRevision</key>
    <string>${REVISION}</string>
    <key>MetalCastReleaseVersion</key>
    <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

# Local ad-hoc signature only. There is no Developer ID or notarization step.
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

if [[ "$PACKAGE" == true ]]; then
    cd "$stage"
    ditto -c -k --keepParent "$APP_DIR" "$ZIP_NAME"
    # Finder resolves this drop target on the user's Mac. Keep it outside the app and ZIP.
    ln -s /Applications "$PAYLOAD/Applications"
    hdiutil create -volname MetalCast -srcfolder "$PAYLOAD" -format UDZO "$DMG_NAME"
    shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > SHA256SUMS.txt
    for file in "$DMG_NAME" "$ZIP_NAME" SHA256SUMS.txt; do
        ln "$file" "$OUTPUT_DIR/$file"
    done
fi
if [[ -e "$OUTPUT_DIR/$APP_NAME" || -L "$OUTPUT_DIR/$APP_NAME" ]]; then
    mv "$OUTPUT_DIR/$APP_NAME" "$stage/previous.app"
fi
mv "$APP_DIR" "$OUTPUT_DIR/$APP_NAME"
echo "Built MetalCast $VERSION ($REVISION) in $OUTPUT_DIR"
