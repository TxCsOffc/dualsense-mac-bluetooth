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
