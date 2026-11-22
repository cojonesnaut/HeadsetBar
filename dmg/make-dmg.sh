#!/bin/zsh
# Builds build/HeadsetBar-<version>.dmg from build/HeadsetBar.app (run ./build-app.sh first):
# a window with a background and arrow, the app on the left and an Applications shortcut on the right.
# Finder lays out the window, so the first run asks to let Terminal control Finder.
set -euo pipefail
cd "${0:A:h}/.."

app="build/HeadsetBar.app"
[[ -d "$app" ]] || { echo "Build the app first: ./build-app.sh" >&2; exit 1; }
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
volname="HeadsetBar $version"
out="build/HeadsetBar-$version.dmg"
work="$(mktemp -d)"
trap 'hdiutil detach -quiet "/Volumes/$volname" 2>/dev/null || true; rm -rf "$work"' EXIT

# Background: 1x + 2x combined into one HiDPI TIFF
swift dmg/render_background.swift "$work" >/dev/null
tiffutil -cathidpicheck "$work/background.png" "$work/background@2x.png" -out "$work/background.tiff" >/dev/null

# Writable image with the content
mkdir "$work/root" "$work/root/.background"
ditto "$app" "$work/root/HeadsetBar.app"
ln -s /Applications "$work/root/Applications"
cp "$work/background.tiff" "$work/root/.background/background.tiff"
hdiutil detach -quiet "/Volumes/$volname" 2>/dev/null || true
hdiutil create -quiet -volname "$volname" -srcfolder "$work/root" -fs HFS+ -format UDRW -ov "$work/rw.dmg"
hdiutil attach -quiet -readwrite -noverify -noautoopen "$work/rw.dmg"

# Window layout (positions are icon centers; they match dmg/render_background.swift)
osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "$volname"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 120, 840, 548}
        set opts to the icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to 128
        set text size of opts to 13
        set background picture of opts to file ".background:background.tiff"
        set position of item "HeadsetBar.app" of container window to {170, 190}
        set position of item "Applications" of container window to {470, 190}
        -- Out of view for people who show hidden files
        repeat with hiddenName in {".background", ".fseventsd", ".DS_Store"}
            try
                set position of item hiddenName of container window to {1000, 1000}
            end try
        end repeat
        close
        open
        update without registering applications
        delay 2
        close
    end tell
end tell
APPLESCRIPT
sync; sleep 2
hdiutil detach -quiet "/Volumes/$volname"

rm -f "$out"
hdiutil convert -quiet "$work/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$out"
echo "Built $out"
