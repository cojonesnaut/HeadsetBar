#!/bin/zsh
# Restarts iCUE with hidlog loaded. Log: ./capture.txt
# Launched through LaunchServices (open --env) so that clicking iCUE in the Dock
# reuses this instance instead of starting a second, unlogged one.
here="${0:A:h}"
app="/Applications/Corsair iCUE5 Software (1)/iCUE.app"
osascript -e 'quit app "iCUE"' 2>/dev/null; sleep 3; pkill -f "$app/Contents/MacOS/iCUE" 2>/dev/null; sleep 1
open -a "$app" --env "HIDLOG_PATH=$here/capture.txt" --env "DYLD_INSERT_LIBRARIES=$here/hidlog.dylib"
echo "iCUE restarted with logging"
