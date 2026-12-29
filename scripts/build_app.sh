#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="QuotaBar"
BUNDLE_ID="com.quotabar.app"
RAW_VERSION="${VERSION:-0.3.0}"
VERSION="${RAW_VERSION#v}"
UNIVERSAL="${UNIVERSAL:-0}"
CREATE_ZIP="${CREATE_ZIP:-0}"

for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=1 ;;
    --zip) CREATE_ZIP=1 ;;
    *)
      echo "Unknown option: $arg" >&2
      echo "Usage: $0 [--universal] [--zip]" >&2
      exit 1
      ;;
  esac
done

DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

cd "$ROOT_DIR"
BUILD_FLAGS=()
if [[ -n "${SWIFT_BUILD_FLAGS:-}" ]]; then
  read -r -a BUILD_FLAGS <<< "$SWIFT_BUILD_FLAGS"
fi

if [[ "$UNIVERSAL" == "1" ]]; then
  echo "==> Building $APP_NAME v$VERSION (Universal: arm64 + x86_64)..."
  swift build -c release --arch arm64 --arch x86_64 "${BUILD_FLAGS[@]}"
  BIN_PATH="$(swift build -c release --arch arm64 --arch x86_64 "${BUILD_FLAGS[@]}" --show-bin-path)/$APP_NAME"
else
  echo "==> Building $APP_NAME v$VERSION (release)..."
  swift build -c release "${BUILD_FLAGS[@]}"
  BIN_PATH="$(swift build -c release "${BUILD_FLAGS[@]}" --show-bin-path)/$APP_NAME"
fi

if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: Release binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
COPYFILE_DISABLE=1 cp -X "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

ICON_PLIST_ENTRY=""
if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
  COPYFILE_DISABLE=1 cp -X "$ROOT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
  ICON_PLIST_ENTRY="    <key>CFBundleIconFile</key>
    <string>AppIcon</string>"
fi

cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
$ICON_PLIST_ENTRY
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

# Remove AppleDouble sidecar files created on non-APFS volumes (e.g., ExFAT) before signing.
find "$APP_BUNDLE" -name '._*' -delete

echo "==> Ad-hoc signing $APP_BUNDLE..."
COPYFILE_DISABLE=1 codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"
lipo -info "$MACOS_DIR/$APP_NAME"

if [[ "$CREATE_ZIP" == "1" ]]; then
  ARCH_SUFFIX="universal"
  if [[ "$UNIVERSAL" != "1" ]]; then
    ARCH_SUFFIX="$(uname -m)"
  fi
  ZIP_NAME="$APP_NAME-v$VERSION-macOS-$ARCH_SUFFIX.zip"
  echo "==> Creating archive $DIST_DIR/$ZIP_NAME..."
  rm -f "$DIST_DIR/$ZIP_NAME" "$DIST_DIR/$ZIP_NAME.sha256"
  (
    cd "$DIST_DIR"
    COPYFILE_DISABLE=1 ditto -c -k --sequesterRsrc --keepParent "$APP_NAME.app" "$ZIP_NAME"
    shasum -a 256 "$ZIP_NAME" > "$ZIP_NAME.sha256"
  )
  cat "$DIST_DIR/$ZIP_NAME.sha256"
fi

echo "==> Done! Launch with:"
echo "    open \"$APP_BUNDLE\""
