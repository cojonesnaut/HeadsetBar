#!/bin/zsh
# Removes the HeadsetBar audio driver and helper. Must run as root.
set -euo pipefail
if [[ $EUID -ne 0 ]]; then echo "Run as root (sudo)." >&2; exit 1; fi

label="local.headsetbar.audio"
launchctl bootout "system/$label" 2>/dev/null || true
rm -f "/Library/LaunchDaemons/$label.plist"
rm -rf "/Library/Application Support/HeadsetBar"
rm -rf "/Library/Audio/Plug-Ins/HAL/HeadsetBarAudio.driver"
killall coreaudiod 2>/dev/null || true
echo "HeadsetBar audio driver removed."
