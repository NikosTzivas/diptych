# Architecture

## Overview

```mermaid
flowchart LR
    A[Virtual display] --> B[ScreenCaptureKit] --> C[VideoToolbox H.264]
    C -- USB or Wi-Fi --> D[SPS patch] --> E[MediaCodec] --> F[Tablet screen]
```

The Mac does the capture and encoding, the tablet receives, decodes, draws and
plays. Keyboard and pointer stay on the Mac; touch and pen input come back from
the tablet.

## Connection

The tablet listens and the Mac connects. Over USB, `adb forward` maps the
Mac's local port 9000 to the tablet, and the tablet accepts connections from
loopback only. Over Wi-Fi it accepts them from the local network.

### Wire format

| Direction | Content |
|---|---|
| Mac to tablet | 4-byte big-endian length, then one H.264 Annex B access unit |
| Mac to tablet | Length 2 with the bytes `C0`: blank the screen (Mac locked or asleep) |
| Tablet to Mac | `S <received> <decoded> <dropped> <avg ms> <max ms>` once per second |
| Tablet to Mac | `O <width> <height>` on connect and on rotation |
| Tablet to Mac | `T <D, M, U or R> <x> <y>` or `T S <x> <y> <dx> <dy>`; x and y are 0 to 10000 |
| Tablet to Mac | `P <D, M or U> <x> <y> <pressure 0 to 1000>` (stylus), `B <name>` (shortcut) |
| Tablet to Mac | `L <ms>` until new sound is heard on the tablet, once a second |
| Mac to tablet | a payload starting with `a`: 48 kHz stereo 16-bit PCM |
| Wi-Fi only | tablet `A <nonce>`, Mac `H` + nonce + HMAC-SHA256, tablet `K <HMAC>`, before anything else |

Keyframes carry SPS and PPS, so the tablet can join at any keyframe. On connect
the Mac asks the encoder for one immediately.

## Sound

```mermaid
flowchart LR
    A[Apps] --> B[Diptych Tablet output] --> C[ScreenCaptureKit audio]
    C -- PCM over the same link --> D[AudioTrack on the tablet]
    C --> E[AVAudioEngine on the Mac speakers]
```

*Diptych Tablet* is an AudioServerPlugIn that discards what it receives. Its job
is to be a selectable output with a volume slider. The app captures the sound
with ScreenCaptureKit and applies the same gain (slider position squared) to both
copies. While both devices play, the Mac speakers are held at a fixed level,
chosen by ear, so the balance between the two does not change with the volume.
The previous speaker level is restored afterwards. The optional speaker delay
starts at 0 ms. The tablet still reports `L <ms>`; the Mac ignores it.

## Screen saver, lock and sleep

The Mac pauses the stream and sends `C0` when it is locked or its displays sleep.
The tablet covers the picture with black and lowers the backlight. It is not sent
to sleep, because that would lock it.

A running screen saver is the exception. The app was seen to pause as soon as the
screen saver started, while capture and sending were still working. Between
`com.apple.screensaver.didstart` and `didstop` it now pauses only if the displays
are really asleep.

## Threads

| Side | Thread or queue | Work |
|---|---|---|
| Mac | capture queue | frames and repeat timer |
| Mac | VideoToolbox callback | encoded output |
| Mac | sender queue | framing, dropping, reconnect |
| Mac | main | window and menu |
| Mac | mirror queue | sound on the Mac speakers |
| Tablet | server | accept, read, queue decoder input |
| Tablet | drain | release decoded frames |
| Tablet | player | sound output |
| Tablet | stats | report once per second |
| Tablet | main | screens and settings |

## Design choices

| Choice | Reason | Alternative not taken |
|---|---|---|
| Virtual display | Windows can be moved to the tablet | Mirroring an existing screen |
| H.264 Baseline | Hardware support on both ends, no reordering | HEVC: smaller, more moving parts |
| Plain TCP | Works through `adb forward` | UDP: better on lossy Wi-Fi, needs its own recovery |
| AppKit | Builds with the Command Line Tools | SwiftUI: some macros need Xcode |
| No libraries in the apps | Small, readable, easy to audit | A streaming framework |
| Own audio device with libASPL | Appears in the Sound menu | BlackHole: a separate install under its own license |

## Backpressure

If more than six frames are still waiting to be sent, the sender drops new ones
and waits for the queue to empty, then requests a keyframe. A gap in an H.264
stream would otherwise corrupt the picture until the next one.

## Latency

Two separate things added delay.

1. The SPS did not say that frames are never reordered. The tablet now rewrites
   it (`SpsPatcher.java`), which lowered the measured decode latency from
   1421 ms to 503 ms on the test device.
2. What remained matched the gap between frames on a quiet screen. My
   explanation is that the decoder released a frame only when the next one
   arrived. Repeating the last frame every 30 ms removed the visible lag.

```
frames in     1 . . . . . . . . . . . . . . 2 . . . . . . . . . . . . . . 3
on screen     . . . . . . . . . . . . . . . 1 . . . . . . . . . . . . . . 2
with repeats  1 r r r r r r 2 r r r r r r r 3   (each frame pushes out the one before)
```

## Source map

| File | Role |
|---|---|
| `mac/.../Session.swift` | creates the virtual display and wires the pipeline |
| `mac/.../Capture.swift` | ScreenCaptureKit and the repeat timer |
| `mac/.../Encoder.swift` | VideoToolbox, Annex B output |
| `mac/.../Sender.swift` | TCP, reconnect, dropping, statistics |
| `mac/.../MainView.swift`, `StatsView.swift` | window and statistics tab |
| `mac/.../TouchInput.swift` | touch, pen and shortcuts turned into Mac events |
| `mac/.../Discovery.swift` | finds the tablet on Wi-Fi |
| `mac/.../TabletOutput.swift`, `SpeakerMirror.swift` | sound outputs, volume, Mac speakers |
| `mac/AudioDevice/Driver.cpp` | the *Diptych Tablet* device |
| `android/.../MainActivity.java` | screens, server, decoder |
| `android/.../SpsPatcher.java` | SPS rewrite |
