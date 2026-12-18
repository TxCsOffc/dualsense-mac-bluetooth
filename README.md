# DualSense speaker, haptics and microphone over Bluetooth on a Mac

![cover](docs/cover.jpg)

macOS pairs with a DualSense over Bluetooth, but only the buttons work: there is no speaker, no haptics and no
microphone. This project gets all three going without a cable, a dongle or turning off System Integrity Protection.

Over a cable macOS shows the pad as a sound device, "DualSense Wireless Controller": 4 outputs (1-2 speaker, 3-4 the
two haptic actuators) and a microphone. Over Bluetooth this project adds a copy of that device, so any app can play to
the speaker, drive the haptics or record the microphone, as it would over the cable.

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
brew install opus
git clone https://github.com/TxCsOffc/dualsense-mac-bluetooth
cd dualsense-mac-bluetooth
make test
driver/build.sh                     # builds the two sound devices from BlackHole's source (needs Xcode)
sudo driver/install.sh              # puts them in /Library/Audio/Plug-Ins/HAL; sound drops for a moment
```

## Use

```sh
sudo ./link.sh on                        # once (and again after a macOS update); restarts Bluetooth, then press PS
./link.sh status

./agent.sh on                            # runs `dualsense-bt serve` now and at every login
driver/build/test-device                 # a chime on the speaker, then haptic pulses left, right, both
driver/build/test-mic                    # 8 seconds from the pad's microphone, level per half second
```

Then pick "DualSense Wireless Controller" as an output or input in any app, or in System Settings > Sound.
`dualsense-bt serve` sends sound and haptics only while an app plays to the device, and turns the microphone on only
while an app records from it. macOS asks once for the Microphone permission, because listening to the device counts
as recording. Log: `~/Library/Logs/dualsense-bt.log`.

Haptics and the microphone have adjustable levels: `DUALSENSE_HAPTICS_GAIN` (default 1) and `DUALSENSE_MIC_GAIN`
(default 4, the pad's own gain overloads above a quarter of its range).

Older commands, still there: `./dualsense-bt play` (whole Mac audio through BlackHole, needs `brew install
blackhole-16ch`) and `./dualsense-bt record voice.wav 10`.

**Undo everything:** `./agent.sh off`, `sudo driver/install.sh remove`, `sudo ./link.sh off`

## Windows games (Wine, CrossOver)

Many Windows games send haptics and speaker sound only to a pad on a USB cable; over Bluetooth they keep to
rumble, on a real Windows PC as well. In a Wine bottle this goes further than Windows: `wine/link-bottle.sh`
makes games see the Bluetooth pad as one on a cable, with everything that comes with it.

- `dshid.sys` takes the place of Wine's HID driver for the pad. Games get the pad's USB report descriptor and
  its USB input reports; the USB output reports they send (light bar, triggers, rumble, speaker and microphone
  settings) go to the pad as Bluetooth reports, with the checksum the pad requires.
- `dsmmdev.dll` gives "Speakers (DualSense Wireless Controller)" and "Microphone (DualSense Wireless
  Controller)" the pad's container ID, which is how games find the pad's own sound devices. The speaker device
  has 4 channels laid out as on Windows (front left/right: speaker, back left/right: haptics).
- Haptics and speaker sound the game plays go to that sound device and from there over Bluetooth through
  `dualsense-bt serve`, as on the Mac.

```sh
brew install mingw-w64
wine/build.sh                    # also fetches llvm-mingw and Wine's headers into wine/third_party
wine/link-bottle.sh ~/Library/Application\ Support/CrossOver/Bottles/<bottle>        # off: add "off"
WINE=/path/to/bin/wine wine/link-bottle.sh /path/to/prefix                          # other Wine builds
```

Close the bottle's programs first. The driver is built for x86_64 and arm64 Wine, and the script picks the one
the bottle uses. A pad that is in fact on a cable is left alone.

`wine/dsprobe.exe`, run in the bottle, prints what a game sees: with the link on, "games see it on a USB cable",
64-byte input reports with gyro and touchpad, both DualSense sound devices "linked to the pad"; then it sets the
light bar, the right trigger and rumble, and plays a chime on the speaker and pulses on the haptics.

- A bottle with `HKLM\System\CurrentControlSet\Services\winebus\Devices\054C/0CE6 "Hidraw"=0` (or
  `DisableHidraw=1`) shows the pad to games as an Xbox pad, which is what games that only know Xbox pads need.
  The script keeps that and links only the sound devices there. Turn the link off before switching a bottle to
  that setting.

## Before you run the sudo part

- It changes one value, the remembered name of the pad, in
  `/Library/Bluetooth/Library/Preferences/com.apple.MobileBluetooth.devices.plist`, and saves a copy of the file first
  in `/Library/Application Support/dualsense-mac-bluetooth`.
- It restarts the Bluetooth service, so every Bluetooth device drops for a few seconds. Don't run it if a Bluetooth
  keyboard or mouse is all you have at hand.
- It relies on undocumented behaviour. A macOS update can break it.
- The pad's battery probably drains faster with the link awake. I have not measured it.

## Status

Tested on **one** Mac: M5 Max, macOS 27.2.1 and 27.3, one regular DualSense. Reports from other Macs and macOS versions are welcome.

- The link stayed up without sleeping for a 5 minute test under full load. Longer runs: not measured yet.
- The setting doesn't survive a restart: the macOS 27.3 update reset it, and so did a plain restart on 27.3. Run
  `sudo ./link.sh on` again after each one. With the link asleep, input slows down too: in a game, aiming on L2 lagged
  badly. Not known yet: whether pairing the pad again resets it.
  `./link.sh status` tells you.
- DualSense Edge: not supported, I don't have one.
- Sound is delayed by roughly 0.1 s. Fine for music, noticeable in games.
- The pad's speaker is mono and small. It sounds like it does on a PS5, not like headphones.
- Speaker, haptics and microphone checked on the pad with the tests above. The haptic format (3 kHz, 8 bit, stereo)
  comes from DS5Dongle.
- Windows games in Wine/CrossOver see the pad as one on a USB cable: see "Windows games" below.
- After every rebuild macOS asks for the Microphone permission again (the binary is signed ad hoc).

## Credits

- [awalol/DS5Dongle](https://github.com/awalol/DS5Dongle) (MIT): the Bluetooth audio report layout and Opus settings
  come from reading it. If you have a Pi Pico 2 W, that project does all of this in hardware.
- [BlackHole](https://github.com/ExistentialAudio/BlackHole) (GPL-3.0): `driver/build.sh` builds the two sound
  devices from its source with different names and channels. Its source is fetched by the script, not included here.
- [Opus](https://opus-codec.org).

MIT license. Not affiliated with Sony or Apple. DualSense is a trademark of Sony Interactive Entertainment.
