#!/bin/zsh
# Builds wine/build/dsprobe.exe and dsmmdev.dll (64- and 32-bit) with Homebrew's mingw-w64: brew install mingw-w64
set -e
cd ${0:A:h}
mkdir -p build
x86_64-w64-mingw32-gcc -O2 -Wall -static dsprobe.c -o build/dsprobe.exe -lsetupapi -lhid -lole32 -luuid -lxinput -lpropsys
x86_64-w64-mingw32-gcc -O2 -Wall -shared -static-libgcc dsmmdev.c dsmmdev.def -o build/dsmmdev.dll -lsetupapi -lole32 -luuid -lpropsys
i686-w64-mingw32-gcc -O2 -Wall -shared -static-libgcc dsmmdev.c dsmmdev.def -o build/dsmmdev32.dll -lsetupapi -lole32 -luuid -lpropsys -Wl,--kill-at
ls -la build
