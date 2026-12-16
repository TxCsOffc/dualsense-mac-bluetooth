#!/bin/zsh
# Builds into wine/build:
#   dsprobe.exe, dsmmdev.dll, dsmmdev32.dll   with Homebrew's mingw-w64 (brew install mingw-w64)
#   dshid-x86_64.sys, dshid-aarch64.sys        with llvm-mingw and Wine's headers, both fetched on first run
set -e
cd ${0:A:h}
mkdir -p build third_party
x86_64-w64-mingw32-gcc -O2 -Wall -static dsprobe.c -o build/dsprobe.exe -lsetupapi -lhid -lole32 -luuid -lxinput -lpropsys
x86_64-w64-mingw32-gcc -O2 -Wall -shared -static-libgcc dsmmdev.c dsmmdev.def -o build/dsmmdev.dll -lsetupapi -lole32 -luuid -lpropsys
i686-w64-mingw32-gcc -O2 -Wall -shared -static-libgcc dsmmdev.c dsmmdev.def -o build/dsmmdev32.dll -lsetupapi -lole32 -luuid -lpropsys -Wl,--kill-at 2>/dev/null

# The driver: Wine's own headers describe its kernel interface for both x86_64 and arm64.
llvm=${LLVM_MINGW:-third_party/llvm-mingw}
if [ ! -x $llvm/bin/clang ]; then
    v=20261215
    curl -fL https://github.com/mstorsjo/llvm-mingw/releases/download/$v/llvm-mingw-$v-ucrt-macos-universal.tar.xz | tar -xJ -C third_party
    mv third_party/llvm-mingw-$v-ucrt-macos-universal $llvm
fi
inc=${WINE_INCLUDE:-third_party/wine/include}
if [ ! -f $inc/ddk/hidport.h ]; then
    git clone -q --depth 1 --filter=blob:none --sparse https://gitlab.winehq.org/wine/wine.git third_party/wine
    git -C third_party/wine sparse-checkout set include
fi
mkdir -p build/lib
printf 'LIBRARY ntoskrnl.exe\nEXPORTS\nExAllocatePool\nExFreePool\nIoBuildDeviceIoControlRequest\nIoCallDriver\nIoCompleteRequest\nKeInitializeEvent\nKeWaitForSingleObject\nmemcpy\nmemset\n' > build/lib/ntoskrnl.def
printf 'LIBRARY hidclass.sys\nEXPORTS\nHidRegisterMinidriver\n' > build/lib/hidclass.def
for a in x86_64 aarch64; do
    m=$([ $a = aarch64 ] && echo arm64 || echo i386:x86-64)
    for l in ntoskrnl hidclass; do $llvm/bin/llvm-dlltool -m $m -d build/lib/$l.def -l build/lib/lib$l-$a.a; done
    $llvm/bin/$a-w64-mingw32-clang -O2 -Wall -Wno-unused-parameter -nostdinc -isystem $($llvm/bin/clang -print-resource-dir)/include \
        -I$inc/msvcrt -I$inc -D_UCRT -shared -nostdlib -ffreestanding -fno-stack-protector \
        -Wl,--subsystem,native -Wl,--entry,DriverEntry dshid.c -o build/dshid-$a.sys build/lib/libntoskrnl-$a.a build/lib/libhidclass-$a.a
done
ls -la build | grep -v "^total\|lib$"
