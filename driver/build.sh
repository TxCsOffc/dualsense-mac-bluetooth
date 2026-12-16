#!/bin/zsh
# Builds two CoreAudio drivers from BlackHole (GPL-3.0) that copy the DualSense's USB audio device:
#   DualSense Out: "DualSense Wireless Controller", 4 outputs (1-2 speaker, 3-4 haptics), plus a hidden
#                  input that dualsense-bt reads and sends to the pad over Bluetooth.
#   DualSense Mic: "DualSense Wireless Controller", 2 inputs (the pad's microphone), plus a hidden output
#                  that dualsense-bt writes the decoded microphone into.
# Output: driver/build/DualSenseOut.driver and DualSenseMic.driver. Install with driver/install.sh.
set -e
here=${0:A:h}
src=$here/../third_party/BlackHole
[ -d $src ] || git clone -q https://github.com/ExistentialAudio/BlackHole.git $src
# The model UID is not overridable upstream: make it so, to match the pad's.
sed -i '' 's|^#define \( *\)kDevice_ModelUID\( *\)kDriver_Name "_ModelUID"|#ifndef kDevice_ModelUID\
#define\1kDevice_ModelUID\2kDriver_Name "_ModelUID"\
#endif|' $src/BlackHole/BlackHole.c
grep -q '^#ifndef kDevice_ModelUID' $src/BlackHole/BlackHole.c
# Channel labels as the pad's USB device has them: 1-2 front left/right, 3-4 surround left/right (where Windows
# programs put the haptics). Upstream labels channel n as Left + n, which makes 3-4 centre and LFE.
sed -i '' 's|mChannelLabel = kAudioChannelLabel_Left + theItemIndex;|mChannelLabel = (kNumber_Of_Channels == 4 \&\& theItemIndex >= 2) ? kAudioChannelLabel_LeftSurround + theItemIndex - 2 : kAudioChannelLabel_Left + theItemIndex;|' $src/BlackHole/BlackHole.c
grep -q 'kAudioChannelLabel_LeftSurround + theItemIndex - 2' $src/BlackHole/BlackHole.c

build() { # name bundle-id channels has-out has-in
    local name=$1 id=$2 ch=$3 out=$4 in=$5
    xcodebuild -quiet -project $src/BlackHole.xcodeproj -target BlackHole -configuration Release \
        SYMROOT=$here/build/sym-$name CONFIGURATION_BUILD_DIR=$here/build/$name \
        PRODUCT_BUNDLE_IDENTIFIER=$id PRODUCT_NAME=$name CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual \
        DEVELOPMENT_TEAM= MACOSX_DEPLOYMENT_TARGET=13.0 \
        GCC_PREPROCESSOR_DEFINITIONS='$GCC_PREPROCESSOR_DEFINITIONS
        kDriver_Name=\"'$name'\"
        kPlugIn_BundleID=\"'$id'\"
        kPlugIn_Icon=\"BlackHole.icns\"
        kHas_Driver_Name_Format=false
        kDevice_Name=\"DualSense\ Wireless\ Controller\"
        kDevice2_Name=\"'$name'\ Tap\"
        kDevice_ModelUID=\"DualSense\ Wireless\ Controller:054C:0CE6\"
        kManufacturer_Name=\"Sony\ Interactive\ Entertainment\"
        kNumber_Of_Channels='$ch'
        kSampleRates=48000
        kDevice_HasOutput='$out' kDevice_HasInput='$in'
        kDevice2_HasOutput='$in' kDevice2_HasInput='$out' kDevice2_IsHidden=true
        kCanBeDefaultSystemDevice=false'
    rm -rf $here/build/$name.driver
    mv $here/build/$name/$name.driver $here/build/
}
build DualSenseOut local.dualsense-bt.out 4 true false
build DualSenseMic local.dualsense-bt.mic 2 false true
ls -d $here/build/*.driver
