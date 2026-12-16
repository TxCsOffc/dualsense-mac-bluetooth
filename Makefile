OPUS := $(shell brew --prefix opus)
CFLAGS := -O2 -Wall -fobjc-arc -I$(OPUS)/include/opus
LIBS := $(OPUS)/lib/libopus.a -framework Foundation -framework IOKit -framework CoreAudio -framework AVFoundation -framework CoreMedia

# The embedded Info.plist lets macOS ask for the microphone when the service runs at login.
dualsense-bt: src/dualsense-bt.m src/Info.plist
	clang $(CFLAGS) $< -o $@ $(LIBS) -sectcreate __TEXT __info_plist src/Info.plist
	codesign -f -s - -i local.dualsense-bt $@

test: dualsense-bt
	./dualsense-bt selftest

clean:
	rm -f dualsense-bt

.PHONY: test clean
