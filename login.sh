#!/bin/zsh
# تشغيل تلقائي مع الماك:   ./login.sh on   |   ./login.sh off
PLIST=~/Library/LaunchAgents/local.dynamicisland.launcher.plist
APP="$(cd "$(dirname "$0")" && pwd)/build/DynamicIsland.app"
case "$1" in
  off)
    launchctl bootout gui/$(id -u) "$PLIST" 2>/dev/null
    rm -f "$PLIST"
    echo "✗ ما يشتغل تلقائياً" ;;
  *)
    mkdir -p ~/Library/LaunchAgents
    cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>local.dynamicisland.launcher</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/open</string>
        <string>-a</string>
        <string>$APP</string>
    </array>
    <key>RunAtLoad</key><true/>
</dict>
</plist>
PLIST
    launchctl bootout gui/$(id -u) "$PLIST" 2>/dev/null
    launchctl bootstrap gui/$(id -u) "$PLIST"
    echo "✓ يشتغل تلقائياً مع تشغيل الماك" ;;
esac
