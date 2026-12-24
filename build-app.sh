#!/bin/zsh
# Builds build/HeadsetBar.app (menu bar app, with the EQ audio driver + helper inside)
# and build/hs80ctl (test tool).
set -euo pipefail
cd "${0:A:h}"

swift build -c release
bin="$(swift build -c release --show-bin-path)"

# Audio driver bundle (AudioServerPlugIn, loaded by coreaudiod)
driver="build/HeadsetBarAudio.driver"
rm -rf "$driver"
mkdir -p "$driver/Contents/MacOS"
cp Driver/Info.plist "$driver/Contents/Info.plist"
clang -O2 -Wall -Wno-unused-parameter -bundle -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 \
    -ISources/HBShared -framework CoreAudio -framework CoreFoundation \
    -o "$driver/Contents/MacOS/HeadsetBarAudio" Driver/HeadsetBarAudio.c
codesign --force --sign - "$driver"

app="build/HeadsetBar.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Driver"
cp "$bin/HeadsetBar" "$app/Contents/MacOS/HeadsetBar"
cp "$bin/hs80ctl" build/hs80ctl
cp THIRD_PARTY_NOTICES.md "$app/Contents/Resources/"

# Everything the installer needs, run from inside the app with an admin prompt.
ditto "$driver" "$app/Contents/Resources/Driver/HeadsetBarAudio.driver"
cp "$bin/HeadsetBarAudioHelper" "$app/Contents/Resources/Driver/HeadsetBarAudioHelper"
codesign --force --sign - "$app/Contents/Resources/Driver/HeadsetBarAudioHelper"
cp Driver/install.sh Driver/uninstall.sh "$app/Contents/Resources/Driver/"
chmod 755 "$app/Contents/Resources/Driver/"*.sh

# App icon: Icon/AppIcon.icon is an Icon Composer document (glass headset + RGB ring over a
# system-managed fill). Xcode's asset compiler turns it into Assets.car (Liquid Glass, all
# appearances) and AppIcon.icns (flat fallback). Regenerate the layer images with
# `swift Icon/render_layers.swift Icon/AppIcon.icon/Assets`.
icon_tmp="$(mktemp -d)"
if xcrun actool Icon/AppIcon.icon --compile "$icon_tmp" --platform macosx --minimum-deployment-target 26.0 \
    --app-icon AppIcon --output-partial-info-plist "$icon_tmp/partial.plist" >/dev/null 2>&1; then
    cp "$icon_tmp/Assets.car" "$app/Contents/Resources/Assets.car"
    cp "$icon_tmp/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
else
    echo "warning: couldn't compile the app icon (is Xcode installed?)" >&2
fi
rm -rf "$icon_tmp"

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>local.headsetbar</string>
    <key>CFBundleName</key><string>HeadsetBar</string>
    <key>CFBundleDisplayName</key><string>HeadsetBar</string>
    <key>CFBundleExecutable</key><string>HeadsetBar</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0.8</string>
    <key>CFBundleVersion</key><string>11</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSUIElement</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>HeadsetBar adjusts your headset's microphone level. It never records you.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$app"
echo "Built $app"
