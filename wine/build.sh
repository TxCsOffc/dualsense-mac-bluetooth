#!/bin/zsh
# Builds wine/build/dsprobe.exe (x86-64 Windows) with Homebrew's mingw-w64: brew install mingw-w64
cd ${0:A:h}
x86_64-w64-mingw32-gcc -O2 -Wall -static dsprobe.c -o build/dsprobe.exe -lsetupapi -lhid -lole32 -luuid -lxinput -lpropsys 2>&1 | grep -v "^$"
ls -la build/dsprobe.exe
