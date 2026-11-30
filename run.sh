#!/bin/zsh
# يبني DynamicIsland.app ويشغّله.
# للإيقاف: زر ⏻ داخل الجزيرة أو  pkill -x DynamicIsland
set -e
cd "$(dirname "$0")"
swift build -c release

APP="build/DynamicIsland.app"
pkill -x DynamicIsland 2>/dev/null || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/DynamicIsland "$APP/Contents/MacOS/"
cp .build/release/libNowPlayingHelper.dylib "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>DynamicIsland</string>
    <key>CFBundleDisplayName</key><string>Dynamic Island</string>
    <key>CFBundleIdentifier</key><string>local.dynamicisland</string>
    <key>CFBundleExecutable</key><string>DynamicIsland</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.4</string>
    <key>CFBundleVersion</key><string>4</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSCalendarsFullAccessUsageDescription</key><string>Shows your next event in the island and reminds you before it starts.</string>
    <key>NSAudioCaptureUsageDescription</key><string>Lets the island's bars and glow move with the beat of the music you play. Audio is analyzed on your Mac and never recorded.</string>
    <key>NSSpeechRecognitionUsageDescription</key><string>Recognizes the words being sung (on your Mac only) so lyrics can sync themselves to the song.</string>
    <key>NSCameraUsageDescription</key><string>Shows a mirror of your camera in the island when you open the Camera tab.</string>
    <key>NSLocationUsageDescription</key><string>Shows the current temperature on the island clock (approximate location only).</string>
    <key>NSLocationWhenInUseUsageDescription</key><string>Shows the current temperature on the island clock (approximate location only).</string>
    <key>NSAppleEventsUsageDescription</key><string>Switches between light and dark mode from the island.</string>
    <key>NSContactsUsageDescription</key><string>Shows the sender's photo on notifications in the island.</string>
</dict>
</plist>
PLIST
# نوقّع بشهادة محلية ثابتة حتى صلاحية Accessibility ما تنمسح مع كل build
SIGN="DynamicIsland Local Signing"
security find-identity -p codesigning | grep -q "$SIGN" || SIGN="-"
codesign --force -s "$SIGN" "$APP/Contents/MacOS/libNowPlayingHelper.dylib"
codesign --force -s "$SIGN" "$APP"
sleep 0.3
open "$APP"
echo "✓ Running: $APP"
