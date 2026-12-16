OPUS := $(shell brew --prefix opus)
CFLAGS := -O2 -Wall -fobjc-arc -I$(OPUS)/include/opus
LIBS := $(OPUS)/lib/libopus.a -framework Foundation -framework IOKit -framework CoreAudio -framework AVFoundation -framework CoreMedia

dualsense-bt: src/dualsense-bt.m
	clang $(CFLAGS) $< -o $@ $(LIBS)

test: dualsense-bt
	./dualsense-bt selftest

clean:
	rm -f dualsense-bt

.PHONY: test clean
