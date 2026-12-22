<p align="center"><img src="docs/images/logo.svg" alt="Diptych logo" width="112"></p>

<h1 align="center">Diptych</h1>
<p align="center">A second monitor for your Mac, made out of the Android tablet you already own.</p>

<p align="center">
  <a href="https://github.com/NikosTzivas/diptych/actions/workflows/build.yml"><img src="https://github.com/NikosTzivas/diptych/actions/workflows/build.yml/badge.svg" alt="build status"></a>
</p>

<p align="center"><img src="docs/screenshots/mac.png" alt="Diptych Mac app" width="340"></p>

<p align="center"><img src="docs/screenshots/tablet.png" alt="Diptych home screen on the tablet" width="620"></p>

<p align="center"><a href="https://nikostzivas.github.io/diptych/">Project page</a></p>

## Features

- Extended display over USB or Wi-Fi, following rotation and split screen
- Touch, stylus with pressure and a shortcut bar on the tablet
- Sound on the Mac, on the tablet or on both, optionally in stereo
- The Mac's screen saver plays on the tablet, and the tablet is never locked by the app
- Wi-Fi discovery with a PIN, connect automatically, open at login

## Status

| Part | State on the test devices |
|---|---|
| USB video | works |
| Sound on Mac and tablet together | works, levels and timing are set by ear |
| Screen saver on the tablet | works over USB |
| Touch, pen, shortcut bar | written, not yet confirmed |
| Wi-Fi with PIN, rotation, split screen, blanking on lock and sleep | written, not yet confirmed |

## Why

I have a MacBook Air and a Xiaomi Mi Pad 5, and I wanted the tablet to work as
a real extra screen: drag windows onto it, move the pointer across, type and
paste as usual. Diptych does that with a small Mac app and a small Android app.
It has no account and no server, and neither app uses a third-party library. The
optional sound device is built with [libASPL](https://github.com/gavv/libASPL).

## How it works

```mermaid
flowchart LR
    A[Virtual display] --> B[ScreenCaptureKit] --> C[VideoToolbox H.264]
    C -- USB or Wi-Fi --> D[SPS patch] --> E[MediaCodec] --> F[Tablet screen]
```

1. The Mac creates a virtual display, so macOS treats the tablet as a monitor.
2. ScreenCaptureKit captures that display.
3. VideoToolbox encodes each frame as H.264 on the hardware encoder.
4. The frames travel over TCP, through the USB cable or the local network.
5. The tablet decodes them with MediaCodec and draws them full screen.

Keyboard, pointer and clipboard need no code at all. They stay on the Mac, which
simply sees one more display.

```mermaid
sequenceDiagram
    participant M as Mac app
    participant T as Tablet app
    M->>T: adb forward and launch (USB only)
    M->>T: TCP connect to port 9000
    M->>T: keyframe with SPS and PPS
    loop every frame
        M->>T: 4-byte length + H.264 access unit
        T->>T: patch SPS, decode, draw
    end
```

## Statistics

The Statistics tab in the Mac app shows frame rate, bitrate, dropped frames and
decode latency, reported by the tablet once per second.

Threads, wire format and design choices are described in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## The latency problem

The first working version showed a picture that arrived more than a second late.
I added a statistics line to the tablet app to see where the time went. Frames
were arriving and none were dropped, but the decoder was holding them.

<img src="docs/images/latency-before.jpg" alt="Tablet showing 1421 ms average decode latency" width="720">

*Before: 1421 ms average decode latency, nothing dropped.*

**First cause.** The stream never told the decoder that frames are not
reordered, so it kept a queue of them just in case. `SpsPatcher.java` rewrites
the SPS on the tablet with `max_num_reorder_frames = 0`.

<img src="docs/images/latency-sps-patch.jpg" alt="Tablet showing 503 ms average decode latency" width="720">

*After the SPS patch: 503 ms, on an idle screen receiving 2 frames per second.*

**Second cause.** The remaining delay matched the gap between frames.
ScreenCaptureKit only sends a frame when something changes, so on a quiet screen
the decoder waited a long time for the next one. The Mac now repeats the last
frame whenever 30 ms pass without a new one. These repeats are tiny, and the
visible lag went away.

## Requirements

| | |
|---|---|
| Mac | macOS 14 or newer, Command Line Tools (Xcode not needed) |
| Tablet | Android 11 or newer |
| USB mode | `adb` on the computer, USB debugging on the tablet |
| Sound (optional) | `git` and an administrator password, to install the audio device |

Developed on an M1 MacBook Air and a Xiaomi Mi Pad 5. Other hardware has not
been tried.

## Setup

**Tablet**

```bash
cd android
echo "sdk.dir=/path/to/android-sdk" > local.properties
./gradlew assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

**Mac**

```bash
cd mac
./make-app.sh
open Diptych.app
```

The first launch asks for Screen Recording permission. Grant it, quit and open
the app again. Because the build is signed locally, macOS may ask again after a
rebuild.

**Disk image**

```bash
cd mac
./make-dmg.sh
```

The image is not notarized, so on another Mac the first launch is blocked until
it is allowed in System Settings, under Privacy & Security. USB mode still needs
`adb` installed.

## Using it

1. Plug in the tablet and press **Connect**. The tablet app opens by itself.
2. Open **Arrange displays** and place the tablet where it sits on your desk.
3. Choose the text size in the menu bar: large, medium or small. The display is
   drawn at twice that size and sent to the tablet at its own resolution over USB,
   so text stays sharp.

| Mode | Frame rate | Bitrate | When to use it |
|---|---|---|---|
| USB | up to 60 fps | 40 Mbps | Anything interactive |
| Wi-Fi | up to 30 fps | 5 Mbps | When a cable is in the way |

The Mac app has an experimental **120 Hz** switch for USB (60 Mbps) for tablets
with a 120 Hz panel.

**Rotation and split screen.** The display takes the shape of the tablet window:
1200 x 1920 upright, or a narrower screen next to another Android app.

**Touch, pen and shortcuts.** Off by default. Turn on *Touch, pen and shortcuts
from tablet* in the menu bar and allow Diptych under Privacy & Security,
Accessibility.

| Gesture | Result |
|---|---|
| Tap, double tap | Click, double click |
| Drag | Drag with the left button |
| Long press | Right click |
| Two fingers | Scroll |
| Stylus | Drag with the left button; the pressure is attached to the event |

Whether a drawing app reacts to the pressure depends on the app, and this has not
been verified yet. Tilt is not sent.

*Show shortcut bar* on the tablet adds Esc, Tab, copy, paste, undo, app switcher,
Mission Control and Spotlight buttons.

**Screen saver, lock and sleep.** The screen saver is streamed like any other
picture. When the Mac locks or its displays sleep, streaming pauses.
The tablet turns black at minimum brightness and comes back on unlock. It is
never locked or switched off while the app is open.

For Wi-Fi, choose it on the tablet, type the PIN it shows into the Mac app and
connect.

## Wi-Fi, PIN and starting by itself

In Wi-Fi mode the tablet announces itself on the network and shows a six digit
PIN. Enter the PIN once in the Mac app; the IP address is optional. Both sides
prove they know the PIN before anything is shown or any input is accepted. The
video is not encrypted, so use Wi-Fi mode on networks you trust.

*Open at login* and *Connect automatically* in the menu make plugging in the
cable enough to get the second screen.

## Sound

```bash
cd mac
./install-audio-device.sh
```

This adds *Diptych Tablet* to the Mac's sound outputs. Android 11 or newer and the
same cable or Wi-Fi link as the picture are all the tablet needs. The Diptych menu bar icon
then offers three choices: *Mac only*, *tablet only*, or *Mac and tablet*. On
both, the Mac's volume keys scale the two by the same amount. To match them, keep
the tablet's own volume at maximum and lower *Mac speaker level* until both sound
equally loud; that setting then holds at every volume. *Stereo* gives each device
the side it is arranged on, and *Speaker delay* helps if they are heard apart.
Choosing *Diptych Tablet* with no tablet connected gives silence.
`./install-audio-device.sh remove` takes it out again.

## Troubleshooting

| Symptom | What to check |
|---|---|
| Capture failed | Screen Recording permission, then restart the app |
| Permission is on but still refused | The app was rebuilt with a new signature. Run `tccutil reset ScreenCapture app.diptych.mac` (and `Accessibility` for touch), or sign with a self-signed code signing certificate named `Diptych Dev` |
| USB failed | Cable, USB debugging, `adb devices` lists the tablet |
| Black bars on the tablet | A 4:3 resolution is selected; pick a 16:10 one |
| Wi-Fi never connects | The tablet's address may have changed; some routers block devices from seeing each other |
| Stutter on Wi-Fi | Expected on a busy network; use USB |

## Project layout

```
mac/       Swift package: virtual display, capture, encoder, sender, window
           AudioDevice/ holds the "Diptych Tablet" sound output
android/   Java app: receiver, SPS patcher, decoder, sound
host/      Python sender for Linux and Windows (experimental)
docs/      diagrams and photos
```

## Linux and Windows

`host/diptych_host.py` captures a screen region with FFmpeg and speaks the same
protocol. Its framing has been checked with a test pattern, but it has not yet
been run against a real Linux or Windows desktop.

```bash
python3 host/diptych_host.py usb
python3 host/diptych_host.py 192.168.1.20 --pin 123456 --offset 1920,0
```

It does not create a virtual monitor. For an extended desktop you need one from
a driver on Windows or a virtual output on X11. Wayland is not supported.

## Limitations

- The virtual display uses a private Apple API that can change in any release.
- Video, sound and input are not encrypted. Use Wi-Fi mode on trusted networks only.
- Touch has no pinch zoom. Pen tilt is not sent.

## Roadmap

- Pen tilt
- Encrypted Wi-Fi link
- Saved display positions

## Credits

The virtual display header comes from [DeskPad](https://github.com/Stengo/DeskPad)
by Bastian Andelefski. See [NOTICE](NOTICE.md).

## License

[MIT](LICENSE)
