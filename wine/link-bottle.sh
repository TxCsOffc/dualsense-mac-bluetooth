#!/bin/zsh
# Puts dsmmdev.dll into a Wine bottle (CrossOver, Highball, any prefix) so Windows games can tell which sound device
# belongs to the DualSense, or takes it out again.
#   wine/link-bottle.sh <bottle folder> [on|off]
# The bottle's wine: CrossOver bottles are found by their folder; for any other prefix set WINE=/path/to/bin/wine.
set -e
here=${0:A:h}
prefix=${1:A}
mode=${2:-on}
[ -d "$prefix/drive_c/windows/system32" ] || { echo "Not a Wine bottle: $1"; exit 1; }
if [ -z "$WINE" ]; then
    for app in "/Applications/CrossOver.app" "/Applications/CrossOver Preview.app"; do
        [[ "$prefix" == */CrossOver/Bottles/* && -x "$app/Contents/SharedSupport/CrossOver/bin/wine" ]] || continue
        wine=("$app/Contents/SharedSupport/CrossOver/bin/wine" --bottle "${prefix:t}")
        break
    done
    [ -n "$wine" ] || { echo "Set WINE to this bottle's wine binary."; exit 1; }
else
    wine=("$WINE")
fi
key='HKLM\Software\Classes\CLSID\{BCDE0395-E52F-467C-8E3D-C4579291692E}\InprocServer32'
reg() { WINEPREFIX=$prefix WINEDEBUG=-all "${wine[@]}" reg add "$key" /ve /d "$1" /f "${@:2}" >/dev/null; }
if [ "$mode" = off ]; then
    reg 'C:\windows\system32\mmdevapi.dll'
    reg 'C:\windows\system32\mmdevapi.dll' /reg:32
    rm -f "$prefix/drive_c/windows/system32/dsmmdev.dll" "$prefix/drive_c/windows/syswow64/dsmmdev.dll"
    echo "Off: the bottle uses Wine's own audio device enumerator again."
    exit 0
fi
[ -f $here/build/dsmmdev.dll ] || { echo "Build first: wine/build.sh"; exit 1; }
cp $here/build/dsmmdev.dll "$prefix/drive_c/windows/system32/dsmmdev.dll"
[ -d "$prefix/drive_c/windows/syswow64" ] && cp $here/build/dsmmdev32.dll "$prefix/drive_c/windows/syswow64/dsmmdev.dll"
reg 'C:\windows\system32\dsmmdev.dll'
reg 'C:\windows\system32\dsmmdev.dll' /reg:32
echo "On: DualSense sound devices in this bottle now carry the pad's container ID. Undo: $0 $1 off"
