# DualSense speaker and microphone over Bluetooth on a Mac

![cover](docs/cover.jpg)

macOS pairs with a DualSense over Bluetooth, but only the buttons work: there is no speaker and no microphone. This
project gets both going without a cable, a dongle or turning off System Integrity Protection.

![Speaker packets per second before and after](docs/speed.png)

| Measured on one Mac | macOS as it ships | With the link kept awake |
|---|---|---|
| Speaker packets sent per second (47 needed) | 21 | **47** (200 flat out, about 109 KB/s) |
| Typical send time | up to 67 ms | **under 1 ms** (a rare stall of up to 0.3 s) |
| Button reports per second during sound | 130 | **360 to 650** |

The sound is Sony's full 160 kbit/s format. Recorded with the MacBook's microphone, it matches the USB cable within
about 1 dB from 500 Hz to 12 kHz.

## Why it was slow

The Bluetooth hardware is fast enough. macOS puts game controllers into a power saving mode (sniff) a moment after
every transfer, which leaves about 10 KB/s. `bluetoothd` also has an old exception: a device named exactly `Car Kit`
counts as a car stereo, and those are not put to sleep. `link.sh` uses that exception. The pad is still a DualSense to
apps: same name, vendor and product ID. Only Bluetooth's own device type changes.

Details and measurements: [docs/how-it-works.md](docs/how-it-works.md).

## Install

You need a DualSense paired over Bluetooth, [Homebrew](https://brew.sh) and the Xcode command line tools.

```sh
brew install opus blackhole-16ch    # BlackHole needs a restart of the Mac
git clone https://github.com/TxCsOffc/dualsense-mac-bluetooth
cd dualsense-mac-bluetooth
make test
```

## Use

```sh
sudo ./link.sh on                        # once; restarts Bluetooth, then press PS
./link.sh status

./dualsense-bt play                      # Mac audio on the pad, Ctrl-C stops
./dualsense-bt record voice.wav 10       # 10 seconds from the pad's microphone
```

`play` switches the Mac's output to BlackHole and puts it back when it stops. Your terminal app needs the Microphone
permission, because macOS treats listening to BlackHole as recording.

**Undo everything:** `sudo ./link.sh off`

## Before you run the sudo part

- It changes one value, the remembered name of the pad, in
  `/Library/Bluetooth/Library/Preferences/com.apple.MobileBluetooth.devices.plist`, and saves a copy of the file first
  in `/Library/Application Support/dualsense-mac-bluetooth`.
- It restarts the Bluetooth service, so every Bluetooth device drops for a few seconds. Don't run it if a Bluetooth
  keyboard or mouse is all you have at hand.
- It relies on undocumented behaviour. A macOS update can break it.
- The pad's battery probably drains faster with the link awake. I have not measured it.

## Status

Tested on **one** Mac: M5 Max, macOS 27.2.1, one regular DualSense. Reports from other Macs and macOS versions are welcome.

- The link stayed up without sleeping for a 5 minute test under full load. Longer runs: not measured yet.
- Not known yet: whether the setting survives a reboot or pairing the pad again. `./link.sh status` tells you.
- DualSense Edge: not supported, I don't have one.
- Sound is delayed by roughly 0.1 s. Fine for music, noticeable in games.
- The pad's speaker is mono and small. It sounds like it does on a PS5, not like headphones.
- The microphone only records to a file. It is not a system input yet.
- Games get the awake link, but a game has to send speaker and haptics data itself. This does not add that to games.

## Credits

- [awalol/DS5Dongle](https://github.com/awalol/DS5Dongle) (MIT): the Bluetooth audio report layout and Opus settings
  come from reading it. If you have a Pi Pico 2 W, that project does all of this in hardware.
- [Opus](https://opus-codec.org) and [BlackHole](https://github.com/ExistentialAudio/BlackHole).

MIT license. Not affiliated with Sony or Apple. DualSense is a trademark of Sony Interactive Entertainment.
