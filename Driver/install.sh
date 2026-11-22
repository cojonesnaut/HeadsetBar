#!/bin/zsh
# Installs the HeadsetBar audio driver and its helper. Must run as root.
#   install.sh <username>
# The helper runs as <username> (not root); it only plays audio to the headset.
set -euo pipefail

src="${0:A:h}"   # folder holding HeadsetBarAudio.driver and HeadsetBarAudioHelper
user="${1:-}"

if [[ $EUID -ne 0 ]]; then echo "Run as root (sudo)." >&2; exit 1; fi
if [[ ! "$user" =~ ^[A-Za-z0-9._-]+$ ]] || ! id -u "$user" >/dev/null 2>&1; then
    echo "Usage: install.sh <existing-username>" >&2; exit 1
fi
[[ -d "$src/HeadsetBarAudio.driver" && -x "$src/HeadsetBarAudioHelper" ]] || { echo "Driver files missing next to install.sh" >&2; exit 1; }

label="local.headsetbar.audio"
support="/Library/Application Support/HeadsetBar"
plist="/Library/LaunchDaemons/$label.plist"
driver="/Library/Audio/Plug-Ins/HAL/HeadsetBarAudio.driver"

# Helper
launchctl bootout "system/$label" 2>/dev/null || true
install -d -o root -g wheel -m 755 "$support"
install -o root -g wheel -m 755 "$src/HeadsetBarAudioHelper" "$support/HeadsetBarAudioHelper"

cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$label</string>
    <key>ProgramArguments</key><array><string>$support/HeadsetBarAudioHelper</string></array>
    <key>UserName</key><string>$user</string>
    <key>MachServices</key><dict><key>$label</key><true/></dict>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
PLIST
chown root:wheel "$plist"
chmod 644 "$plist"
launchctl bootstrap system "$plist"

# Driver (coreaudiod loads drivers when it starts)
rm -rf "$driver"
ditto "$src/HeadsetBarAudio.driver" "$driver"
chown -R root:wheel "$driver"
killall coreaudiod 2>/dev/null || true

echo "HeadsetBar audio driver installed."
