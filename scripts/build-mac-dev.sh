#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT_DIR="${1:-$ROOT_DIR/build/mac-dev}"
mkdir -p "$OUTPUT_DIR"
APP_DIR="$(cd "$OUTPUT_DIR" && pwd)/Tan Cut.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"

if [[ -d "$APP_DIR" ]]; then
    rm -r "$APP_DIR"
fi
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

# Compile repository-relative paths so runtime diagnostics do not embed a developer home directory.
(
cd "$ROOT_DIR"
SOURCES=()
while IFS= read -r source; do
    SOURCES+=("$source")
done < <(find Editroom -name '*.swift' -print | sort)
swiftc -j 8 -swift-version 5 \
    -target arm64-apple-macosx14.0 \
    -sdk "$SDK_PATH" \
    -parse-as-library \
    -module-name tancut \
    "${SOURCES[@]}" \
    -o "$MACOS_DIR/tancut"
)

cp "$ROOT_DIR/Info.plist" "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleDisplayName string Tan Cut：探咔' "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleName string Tan Cut：探咔' "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleExecutable string tancut' "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleIdentifier string com.billzhuang.tancut.dev' "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundlePackageType string APPL' "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleSignature string ????' "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleVersion string 72' "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleShortVersionString string 1.3.27-dev.46c' "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :LSMinimumSystemVersion string 14.0' "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :NSHighResolutionCapable bool true' "$CONTENTS_DIR/Info.plist"

# Preserve the native project icon in the Command Line Tools build too.
ICON_DIR="$(mktemp -d)"
trap 'rm -rf "$ICON_DIR"' EXIT
mkdir -p "$ICON_DIR/AppIcon.iconset"
for png in "$ROOT_DIR"/Editroom/Assets.xcassets/AppIcon.appiconset/icon_*.png; do
    name="$(basename "$png" | sed 's/@1x//')"
    cp "$png" "$ICON_DIR/AppIcon.iconset/$name"
done
iconutil -c icns "$ICON_DIR/AppIcon.iconset" -o "$RESOURCES_DIR/AppIcon.icns"
/usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string AppIcon.icns' "$CONTENTS_DIR/Info.plist"
mkdir -p "$RESOURCES_DIR/Notices"
cp "$ROOT_DIR/LICENSE" "$RESOURCES_DIR/Notices/Editroom-MIT.txt"
cp "$ROOT_DIR/Vendor/ffmpeg/README.md" "$RESOURCES_DIR/Notices/FFmpeg-LGPL.md"
cp "$ROOT_DIR/scripts/build-ffmpeg.sh" "$RESOURCES_DIR/Notices/"
cp "$ROOT_DIR/WebContent/AffectUI-LICENSE.txt" "$ROOT_DIR/WebContent/AI-Elements-LICENSE.txt" "$RESOURCES_DIR/Notices/"
cp "$ROOT_DIR/Editroom/Resources/AgentConversation.html" "$ROOT_DIR/Editroom/Resources/ContentEditor.html" "$ROOT_DIR/Editroom/Resources/Base.mp4" "$RESOURCES_DIR/"
cp -R "$ROOT_DIR/Editroom/Resources/tancut-edit-master" "$RESOURCES_DIR/"
cp "$ROOT_DIR/Vendor/ffmpeg/ffmpeg" "$MACOS_DIR/ffmpeg"
chmod 755 "$MACOS_DIR/tancut" "$MACOS_DIR/ffmpeg"

if command -v codesign >/dev/null 2>&1; then
    codesign --force --deep --sign - "$APP_DIR" >/dev/null
fi

printf 'Built %s\n' "$APP_DIR"
file "$MACOS_DIR/tancut"
