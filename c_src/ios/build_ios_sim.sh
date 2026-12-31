#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
C_SRC_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
ROOT_DIR="$(cd "${C_SRC_DIR}/.." && pwd)"

APP_DIR="${ROOT_DIR}/priv/VitroIOSHost.app"
BIN_PATH="${APP_DIR}/VitroIOSHost"
PLIST_PATH="${APP_DIR}/Info.plist"

if ! command -v xcrun >/dev/null 2>&1; then
  echo "Error: xcrun not found. Install Xcode Command Line Tools on macOS." >&2
  exit 1
fi

mkdir -p "${APP_DIR}"

echo "Building VitroIOSHost.app for arm64 iOS Simulator..."

xcrun -sdk iphonesimulator clang \
  -target arm64-apple-ios17.0-simulator \
  -O2 -Wall -Wextra -Werror -fobjc-arc \
  -I"${C_SRC_DIR}" \
  -framework UIKit \
  -framework CoreText \
  -framework CoreGraphics \
  -framework Foundation \
  "${C_SRC_DIR}/vitro_protocol.c" \
  "${C_SRC_DIR}/vitro_plugin.c" \
  "${SCRIPT_DIR}/uikit_driver.m" \
  "${SCRIPT_DIR}/uikit_plugins.m" \
  "${SCRIPT_DIR}/vitro_ios_sim_host.m" \
  -o "${BIN_PATH}"

cat > "${PLIST_PATH}" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>Vitro</string>
  <key>CFBundleExecutable</key>
  <string>VitroIOSHost</string>
  <key>CFBundleIdentifier</key>
  <string>dev.vitro.ios.host</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>VitroIOSHost</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSRequiresIPhoneOS</key>
  <true/>
  <key>MinimumOSVersion</key>
  <string>17.0</string>
  <key>UIDeviceFamily</key>
  <array>
    <integer>1</integer>
    <integer>2</integer>
  </array>
  <key>UILaunchScreen</key>
  <dict/>
  <key>UIApplicationSupportsIndirectInputEvents</key>
  <true/>
  <key>UISupportedInterfaceOrientations</key>
  <array>
    <string>UIInterfaceOrientationPortrait</string>
    <string>UIInterfaceOrientationLandscapeLeft</string>
    <string>UIInterfaceOrientationLandscapeRight</string>
  </array>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsLocalNetworking</key>
    <true/>
  </dict>
</dict>
</plist>
PLIST

plutil -lint "${PLIST_PATH}" >/dev/null
codesign --force --sign - "${APP_DIR}"

echo "Built and signed ${APP_DIR} successfully."
