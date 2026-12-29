#!/bin/zsh
# Builds build/SelfControlLimits.app. With --install, moves it to /Applications and restarts it.
set -euo pipefail
cd "${0:A:h}/.."
swift build -c release
APP=build/SelfControlLimits.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp .build/release/SelfControlLimits "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.abhi.selfcontrol-limits</string>
  <key>CFBundleName</key><string>SelfControl Limits</string>
  <key>CFBundleExecutable</key><string>SelfControlLimits</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Reads the active tab's site so time on limited sites can be counted.</string>
</dict></plist>
P
# A stable signature keeps the browser permission across rebuilds; ad hoc ("-") is the fallback.
IDENTITY=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign --force --sign "${IDENTITY:--}" "$APP"
echo "Built $APP"
if [[ "${1:-}" == --install ]]; then
  DEST="/Applications/SelfControl Limits.app"
  pkill -x SelfControlLimits || true
  while pgrep -xq SelfControlLimits; do sleep 0.2; done
  rm -rf "$DEST"
  mv "$APP" "$DEST"
  open -g "$DEST"
  echo "Installed $DEST"
fi
