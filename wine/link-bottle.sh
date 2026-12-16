#!/bin/zsh
# Makes Windows games in a Wine bottle (CrossOver, Highball, any prefix) treat a DualSense on Bluetooth
# like one on a USB cable, with its own speaker, haptics and microphone; or takes that out again.
#   wine/link-bottle.sh <bottle folder> [on|off]
# Two parts, both from wine/build.sh:
#   dshid.sys   the pad's HID driver: USB reports to the game, Bluetooth reports to the pad
#   dsmmdev.dll gives the pad's sound devices the pad's container ID, which games use to find them
# CrossOver bottles need nothing more; for any other prefix set WINE=/path/to/bin/wine.
# Close the bottle's programs first: Wine reloads the pad's driver when the bottle starts.
set -e
here=${0:A:h}
prefix=${1:A}
mode=${2:-on}
win=$prefix/drive_c/windows
[ -d "$win/system32" ] || { echo "Not a Wine bottle: $1"; exit 1; }
stop=()
if [ -z "$WINE" ] && [ -f "$prefix/cxbottle.conf" ]; then
    for app in "/Applications/CrossOver.app" "/Applications/CrossOver Preview.app"; do
        cx=$app/Contents/SharedSupport/CrossOver
        [ -x "$cx/bin/wine" ] || continue
        wine=("$cx/bin/wine" --bottle "$prefix" --no-update)
        for s in "$cx"/bin/wineserver*(N); do stop+=("$s"); done
        break
    done
    [ -n "$wine" ] || { echo "No CrossOver found for this bottle; set WINE to a wine binary."; exit 1; }
elif [ -n "$WINE" ]; then
    wine=("$WINE")
    stop=("${WINE:h}/wineserver")
else
    echo "Set WINE to this bottle's wine binary."; exit 1
fi
run() { WINEPREFIX=$prefix WINEDEBUG=-all "${wine[@]}" "$@"; }
# Stops the bottle's Wine, so the pad's driver loads anew next time.
restart() { for s in "${stop[@]}"; do WINEPREFIX=$prefix "$s" -k 2>/dev/null || true; done; }
clsid='HKLM\Software\Classes\CLSID\{BCDE0395-E52F-467C-8E3D-C4579291692E}\InprocServer32'
enum='HKLM\System\CurrentControlSet\Enum'

# The pad's device entries Wine has made so far (the bus name depends on the Wine version).
pad_keys() {
    for bus in BTHENUM WINEBUS USB; do
        for id in 'VID_054C&PID_0CE6' 'VID_054C&PID_0DF2'; do
            run reg query "$enum\\$bus\\$id" 2>/dev/null | tr -d '\r' | grep -i "^HKEY.*\\\\$id\\\\" || true
        done
    done
}
set_driver() {
    pad_keys | while read -r key; do
        run reg add "$key" /v Service /d "$1" /f >/dev/null
    done
}

if [ "$mode" = off ]; then
    run reg add "$clsid" /ve /d 'C:\windows\system32\mmdevapi.dll' /f >/dev/null
    run reg add "$clsid" /ve /d 'C:\windows\system32\mmdevapi.dll' /f /reg:32 >/dev/null
    set_driver winehid
    run reg delete 'HKLM\System\CurrentControlSet\Services\dshid' /f >/dev/null 2>&1 || true
    rm -f "$win/system32/dsmmdev.dll" "$win/syswow64/dsmmdev.dll" "$win/system32/drivers/dshid.sys" "$win/inf/dshid.inf"
    restart
    echo "Off: the bottle is back to Wine's own pad driver and audio device enumerator."
    exit 0
fi

for f in dsmmdev.dll dsmmdev32.dll dshid-x86_64.sys dshid-aarch64.sys; do
    [ -f $here/build/$f ] || { echo "Build first: wine/build.sh"; exit 1; }
done
case $(file -b "$win/system32/drivers/winebus.sys") in
    *Aarch64*) arch=aarch64 ;;
    *x86-64*)  arch=x86_64 ;;
    *) echo "Unknown driver architecture in this bottle"; exit 1 ;;
esac
cp $here/build/dsmmdev.dll "$win/system32/dsmmdev.dll"
[ -d "$win/syswow64" ] && cp $here/build/dsmmdev32.dll "$win/syswow64/dsmmdev.dll"
cp $here/build/dshid-$arch.sys "$win/system32/drivers/dshid.sys"
cp $here/dshid.inf "$win/inf/dshid.inf"      # for pads that connect for the first time later

run reg add "$clsid" /ve /d 'C:\windows\system32\dsmmdev.dll' /f >/dev/null
run reg add "$clsid" /ve /d 'C:\windows\system32\dsmmdev.dll' /f /reg:32 >/dev/null
svc='HKLM\System\CurrentControlSet\Services\dshid'
run reg add "$svc" /v ImagePath /d 'C:\windows\system32\drivers\dshid.sys' /f >/dev/null
run reg add "$svc" /v Type /t REG_DWORD /d 1 /f >/dev/null
run reg add "$svc" /v Start /t REG_DWORD /d 3 /f >/dev/null
run reg add "$svc" /v ErrorControl /t REG_DWORD /d 1 /f >/dev/null
run reg add "$svc" /v Group /d WinePlugPlay /f >/dev/null
run reg add "$svc" /v DisplayName /d dshid /f >/dev/null
set_driver dshid
restart
echo "On ($arch): Windows games in this bottle see the DualSense as on a cable. Undo: $0 $1 off"
