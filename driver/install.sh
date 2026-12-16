#!/bin/zsh
# Installs the two DualSense audio drivers built by driver/build.sh, or removes them: sudo driver/install.sh [remove]
set -e
here=${0:A:h}
hal=/Library/Audio/Plug-Ins/HAL
[ "$(id -u)" = 0 ] || { echo "Needs sudo: sudo $0 $1"; exit 1; }
if [ "$1" = remove ]; then
    rm -rf $hal/DualSenseOut.driver $hal/DualSenseMic.driver
else
    for d in DualSenseOut DualSenseMic; do
        [ -d $here/build/$d.driver ] || { echo "Build first: driver/build.sh"; exit 1; }
        rm -rf $hal/$d.driver
        cp -R $here/build/$d.driver $hal/
        chown -R root:wheel $hal/$d.driver
    done
fi
# Core Audio loads drivers when it starts; it restarts on its own within a second.
killall coreaudiod
echo "Done. Sound on the Mac drops for a moment."
