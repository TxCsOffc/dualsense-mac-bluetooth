#!/bin/zsh
# Keeps macOS from putting the DualSense's Bluetooth link to sleep.
#
# bluetoothd puts "gamepads" into sniff mode, which leaves about 10 KB/s. It also has an old exception: a device named
# exactly "Car Kit" counts as a car stereo, and those are left alone. This changes the remembered name of the pad and
# restarts bluetoothd. System Integrity Protection stays on. Nothing else is modified.
#
#   ./link.sh status      sudo ./link.sh on      sudo ./link.sh off
REAL="DualSense Wireless Controller"
TRICK="Car Kit"
PREFS=${LINK_TEST_PREFS:-/Library/Bluetooth/Library/Preferences/com.apple.MobileBluetooth.devices}
STATE=${LINK_TEST_STATE:-/Library/Application Support/dualsense-mac-bluetooth}

status() {
    local kind=$(system_profiler SPBluetoothDataType 2>/dev/null | grep -A10 -E "^ *($REAL|$TRICK):" | sed -n 's/.*Minor Type: //p' | head -1)
    case "$kind" in
        "Car Stereo") echo "Full speed: macOS leaves the DualSense link awake.";;
        Gamepad) echo "Slow: macOS puts the DualSense link to sleep. Run: sudo ./link.sh on";;
        "") echo "No paired DualSense found.";;
        *) echo "Unexpected device type: $kind";;
    esac
}

# Prints the keys of the entries named $2 (a key is the pad's address, so it is never shown to the user).
keys_named() {
    /usr/bin/python3 -I -c '
import plistlib, sys
d = plistlib.load(open(sys.argv[1], "rb"))
print("\n".join(k for k, v in d.items() if isinstance(v, dict) and v.get("Name") == sys.argv[2]))' "$1" "$2"
}

restart_bluetooth() {
    [ -n "$LINK_TEST_PREFS" ] && return 0
    local old=$(pgrep -x bluetoothd) new
    kill -TERM $old || { echo "Could not restart Bluetooth. Restart the Mac."; return 1; }
    for i in {1..15}; do
        sleep 1
        new=$(pgrep -x bluetoothd)
        [ -n "$new" ] && [ "$new" != "$old" ] && { echo "Bluetooth restarted. Press PS on the DualSense."; return 0; }
    done
    echo "Bluetooth has not come back yet. Restart the Mac if it stays off."
    return 1
}

[ "$1" = on ] || [ "$1" = off ] || { status; exit 0; }
[ "$(id -u)" = 0 ] || [ -n "$LINK_TEST_PREFS" ] || { echo "Needs sudo: sudo $0 $1"; exit 1; }
snapshot=$(mktemp) || exit 1
trap 'rm -f "$snapshot"' EXIT
defaults export "$PREFS" "$snapshot" 2>/dev/null && [ -s "$snapshot" ] || { echo "Could not read the Bluetooth device list. Nothing changed."; exit 1; }
umask 077
mkdir -p "$STATE" || exit 1

if [ "$1" = on ]; then
    keys=(${(f)"$(keys_named "$snapshot" "$REAL")"})
    if [ ${#keys} = 0 ]; then
        [ -s "$STATE/pads" ] && echo "Already on." || echo "No paired \"$REAL\" found. Nothing changed."
        status
        exit 0
    fi
    cp "$snapshot" "$STATE/devices-before.plist"
    for k in $keys; do
        grep -qxF -- "$k" "$STATE/pads" 2>/dev/null || print -r -- "$k" >> "$STATE/pads"
        defaults write "$PREFS" "$k" -dict-add Name -string "$TRICK" || { echo "Could not write. Nothing changed."; exit 1; }
    done
else
    [ -s "$STATE/pads" ] || { echo "Nothing to undo."; exit 0; }
    # Only entries this script renamed: a real car kit keeps its name.
    tricked=(${(f)"$(keys_named "$snapshot" "$TRICK")"})
    for k in ${(f)"$(<"$STATE/pads")"}; do
        (( ${tricked[(Ie)$k]} )) || continue
        defaults write "$PREFS" "$k" -dict-add Name -string "$REAL" || { echo "Could not write."; exit 1; }
    done
    rm -f "$STATE/pads"
fi
restart_bluetooth
