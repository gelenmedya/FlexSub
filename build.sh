#!/bin/bash
# Builds FlexSub.app (menu bar app).
#   ./build.sh            build into build/FlexSub.app
#   ./build.sh install    build and copy to ~/Applications
#   ./build.sh zip        build and package build/FlexSub-<version>.zip
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${FLEXSUB_VERSION:-1.0.0}"
BUILD_NUMBER="${FLEXSUB_BUILD:-1}"
APP="build/FlexSub.app"

rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"

SWIFT_FLAGS=()
[[ -n "${FLEXSUB_LAYOUT_TEST:-}" ]] && SWIFT_FLAGS+=(-D LAYOUT_TEST)   # development layout check
swiftc -O -parse-as-library -target arm64-apple-macos14.2 ${SWIFT_FLAGS[@]+"${SWIFT_FLAGS[@]}"} \
  Sources/*.swift -o "$APP/Contents/MacOS/FlexSub"

# Device helpers from bose-usb-bridge (MIT), unchanged.
CFLAGS=(-Os -arch arm64 -mmacosx-version-min=14.2 -framework IOKit -framework CoreFoundation)
clang "${CFLAGS[@]}" Helpers/bose_mode.c -o "$APP/Contents/Helpers/bose_mode"
clang "${CFLAGS[@]}" -Wno-deprecated-declarations Helpers/native_usb.c -o "$APP/Contents/Helpers/native_usb"
clang "${CFLAGS[@]}" Helpers/bose_source.c -o "$APP/Contents/Helpers/bose_source"
cp LICENSE "$APP/Contents/Resources/LICENSE"
# Liquid Glass icon (macOS 26+) from the Icon Composer file; needs Xcode 26's actool.
# Without it, fall back to the prebuilt flat icon.
if ! xcrun actool Resources/AppIcon.icon --compile "$APP/Contents/Resources" --platform macosx \
     --minimum-deployment-target 14.2 --app-icon AppIcon \
     --output-partial-info-plist build/icon-partial.plist >/dev/null 2>&1; then
  echo "actool unavailable: using the prebuilt icon"
  cp Resources/AppIcon.icns "$APP/Contents/Resources/"
fi
cp ThirdParty/* "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>io.github.flexsub.FlexSub</string>
  <key>CFBundleName</key><string>FlexSub</string>
  <key>CFBundleDisplayName</key><string>FlexSub</string>
  <key>CFBundleExecutable</key><string>FlexSub</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>LSMinimumSystemVersion</key><string>14.2</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSUIElement</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT License. Not affiliated with Bose Corporation.</string>
  <key>NSAudioCaptureUsageDescription</key><string>FlexSub captures the Mac's system audio to split it between the MacBook speakers and the SoundLink Flex subwoofer.</string>
</dict></plist>
PLIST

# Ad-hoc signature (no Apple Developer ID).
for h in bose_mode native_usb bose_source; do codesign --force --sign - "$APP/Contents/Helpers/$h"; done
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "Built $APP ($VERSION)"

case "${1:-}" in
  install)
    mkdir -p "$HOME/Applications"
    rm -rf "$HOME/Applications/FlexSub.app" && cp -R "$APP" "$HOME/Applications/"
    echo "Installed ~/Applications/FlexSub.app"
    ;;
  zip)
    (cd build && ditto -c -k --keepParent FlexSub.app "FlexSub-$VERSION.zip")
    echo "Packaged build/FlexSub-$VERSION.zip"
    ;;
esac
