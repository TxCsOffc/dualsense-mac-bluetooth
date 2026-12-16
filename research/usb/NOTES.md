# DualSense over USB, as macOS shows it (macOS 27.3, 2026-12-16)

Snapshot of the wired pad, to copy into a Bluetooth virtual audio device. `dump.m` prints it (`coreaudio.txt`).

- Two CoreAudio devices, both named `DualSense Wireless Controller`, manufacturer `Sony Interactive Entertainment`,
  model UID `DualSense Wireless Controller:054C:0CE6`, transport USB.
- Output: 4 channels at 48 kHz, 16 bit (Front L/R, Back L/R; labels 1 2 5 6), terminal type `spkr`, latency 50 frames.
  On Windows channels 1-2 are the speaker/headset and 3-4 the two haptic actuators.
- Input: 2 channels at 48 kHz, 16 bit, terminal `hmic`, latency 74 frames.

## What a Wine game sees

winecoreaudio lists the wired pad as an ordinary endpoint (`Speakers` / `Microphone`, device description
`DualSense Wireless Controller`), and marks it `USB\VID_054C&PID_0CE6`. A Windows game finds the pad's endpoint by
linking it to the HID device through the same container ID; Wine sets none on either side, so a game that does this
finds no sound device for the pad even over the cable. Both values are read from the registry
(mmdevapi endpoint `Properties`, setupapi `ContainerId`), so they can be written into a bottle.

Side finding: in a Wine 11.18 bottle the endpoint names grew by one `Speakers (` / `Microphone (` wrapper per run.

## What EA says

FC 26 on PC: haptics and adaptive triggers over USB only, basic rumble over Bluetooth
(https://www.ea.com/games/ea-sports-fc/news/pitch-notes-fc26-pc-deep-dive). Speaker: no official statement found.

## dsprobe in a clean Wine 11.23 prefix, pad on Bluetooth (2026-12-16)

`wine/dsprobe.exe` asks for everything a Windows game would:

- Raw HID `HID\VID_054C&PID_0CE6`: input 78, output 547, feature 547; calibration and firmware reports read; full
  0x31 input reports (~690/s) with sticks, buttons, gyro, battery. Light bar, player LED, rumble and an R2 effect sent.
- A bottle with `Services\winebus\Devices\054C/0CE6 "Hidraw"=0` shows only Wine's XInput-style copy
  (`&IG_00`, input 15, no output reports): no triggers or light bar there.
- Sound: `Speakers (DualSense Wireless Controller)` with 4 channels, mask 0x33 (front L/R, back L/R) like the pad's
  USB device on Windows, and `Microphone (DualSense Wireless Controller)` with 2. A program playing to it reaches the
  speaker (1-2) and the haptics (3-4).
- The HID device has a container ID (Wine sets one); the sound endpoints have none. Wine's MMDevice property store
  returns registry values only as strings, numbers or blobs, never VT_CLSID, so the link cannot be added through the
  registry alone: it needs a changed mmdevapi.

## dsmmdev.dll (2026-12-16)

With `wine/link-bottle.sh` on, the same probe shows both DualSense sound devices with the HID device's container ID
({48501D06-...} in the test prefix) and still plays speaker and haptics through them.

## dshid.sys (2026-12-16)

USB and Bluetooth reports of the pad, from its two report descriptors: input 0x01 is 64 bytes on USB and 10 on
Bluetooth, where the full input is 0x31 (78 bytes, the same 63 bytes after a sequence byte, CRC at the end).
Output 0x02 (48 bytes) on USB, 0x31 (78) and 0x32-0x39 on Bluetooth. Features 0x05 0x08 0x09 0x0B 0x20 0x22
0x80-0x83 0xF0-0xF2 0xF4 have the same length on both; 0x0A 0x0C 0x21 0x84 0x85 0xA0 0xE0 are USB only.

Wine's winebus copies an input report into the read buffer without checking its length, so a minidriver that
gives hidclass the 64-byte USB descriptor has to read the 78-byte Bluetooth report into its own buffer.

With dshid.sys in a Highball 11.23 (arm64) bottle and a CrossOver Preview x86_64 bottle, dsprobe sees input 64,
output 48, id 0x01 reports at about 680 a second with gyro, the calibration and firmware feature reports, and its
USB output report reaches the pad. With the link off it sees the Bluetooth reports again.
