# How it works

All numbers: M5 Max, macOS 27.2.1, regular DualSense (054c:0ce6).

## The limit is sniff mode, not the radio

The pad takes speaker audio in HID output report `0x39`: 547 bytes every 64/3000 s, so 46.9 a second, about 26 KB/s.

| Link state | `0x39` sent at 46.9/s | `0x39` flat out |
|---|---|---|
| Sniff (default) | 21/s | 21/s |
| Active | 47/s | 200/s, about 109 KB/s |

In sniff mode macOS and the pad talk once every 7.5 ms and about 88 bytes fit each time. About 60 ms after the link
becomes active, `bluetoothd` asks for sniff again. I found no preference that turns this off.

Forcing the link active from outside (opening an L2CAP channel every 90 ms) reaches full speed too, but the pad drops
after about a minute of constant switching. Opening a second HID channel beside the system's does not work either:
macOS answers the pad first.

## The exception

`bluetoothd` only re-sniffs devices whose type is "gamepad". The type normally comes from the Bluetooth class of
device, but an override runs first: a few name patterns, among them exactly `Car Kit`, always mean "car stereo". The
log shows it:

    Car Stereo Type override due to name match

The name is read from the device cache when the service starts, so `link.sh` writes it there and restarts the service.
The HID side is untouched, and `hidutil list` still shows `DualSense Wireless Controller`, 054c:0ce6.

## Sound format

- The pad plays 960 samples per report. That is 45 kHz, although Opus calls it 48 kHz, so audio is resampled 48 -> 45 kHz first.
  Linear interpolation is audible here (noise at -24 dB around 12 kHz); a 64-tap windowed sinc is not.
- Each report holds two 10 ms Opus frames of 200 bytes, stereo, constant bitrate. The speaker is mono.
- The pad decodes every frame as 200 bytes, whatever the length byte says. Shorter frames turn into garbage unless
  they are padded inside Opus itself (a code 3 packet with a padding length that points past the data actually sent).
  With that trick, 67 kbit/s mono fits into a sleeping link: reports `0x33`, `0x33`, `0x32` in turn.
- Every report ends with a CRC-32 that also covers a leading `0xA2`.

## Microphone

Report `0x32` switches the stream on. Input reports `0x31` with bit 1 of byte 1 set then carry one 71-byte Opus frame,
100 a second, 48 kHz mono. Mic gain `0x40` overloads; `0x10` is about the level of the USB cable. The microphone itself
reaches about 12 kHz.

## What this does not help

Bluetooth headphones that turn to phone quality when their microphone opens. That is the hands-free profile's codec,
not sniff mode. Use the headphones for sound and another microphone for input.
