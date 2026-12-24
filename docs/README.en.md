# ConsoleFlow for macOS

[简体中文](../README.md) · [Compatibility and test coverage](Compatibility.md)

ConsoleFlow previews a console through an external capture device. It offers independent frame interpolation, deduplication, upscaling, HUD protection and low-latency display. Processing stays on the Mac. The interface follows the system language by default. Use the globe menu or **Display → Language** to switch to English or Simplified Chinese. Changes take effect immediately and persist across launches.

![English interface](Preview-en.png)

Download `ConsoleFlow-0.4.0-macOS-universal.zip` from [GitHub Releases](https://github.com/costrump-byte/ConsoleFlow/releases/tag/v0.4.0) or [build from source](#build).

## Requirements and scope

- macOS 12 or later on an Apple silicon or Intel Mac with Metal. The universal executable includes both architectures. Development tests used an M2 Max running macOS 26.6.1, including the x86_64 executable under Rosetta. Native Intel hardware and older OS versions still need testing.
- An external video input visible to AVFoundation. USB UVC devices and vendor drivers that expose a compatible input can work. Devices requiring a proprietary capture SDK need separate support. Check the USB capture specification independently of HDMI passthrough.
- On supported Apple silicon Macs running macOS 26 or newer, 8-bit video-range NV12 can use Apple's low-latency interpolation. Metal block motion estimation handles other supported inputs, including 10-bit frames. MetalFX scaling requires a compatible GPU and macOS 13 or newer. A Metal cubic resampler covers other configurations.
- HDR preview accepts PQ and HLG tags. Use a card that delivers 10-bit video to macOS, such as P010 or P210. HDR is displayed using EDR where available, with tone mapping for SDR screens. Check the signal, bit depth and output in the Color tab. Manual overrides do not recover discarded data. Native HDR capture hardware has not been validated on this build. PNG snapshots are SDR. There is no video recording.

![ConsoleFlow benchmark](Performance-en.png)

## Build

Use Xcode with the macOS 26 SDK or newer. Building requires no package manager. Run from the repository root.

```sh
./Scripts/build.sh
open dist/ConsoleFlow.app
```

The local package is ad hoc signed and has not been notarized. Build verified source locally if macOS blocks a downloaded test build.

## Quick start

1. Connect the console to HDMI IN and the capture card to a high-speed USB port. The app initially shows a locally generated signal. Pick a device and format, then click **Start Capture** and allow camera access. Try **System default** for driver compatibility.
2. Tabs from left to right are **Quality**, **Frames**, **Color**, **Audio** and **Display**. Audio monitoring is opt-in and requires microphone access.
3. For 30 fps content carried in a 60 Hz feed, start with deduplication and 2× interpolation. For lower delay, try **Frames → Method → Real first (beta)**. This predicts motion after presenting each original. Abrupt changes can cause artifacts. [See measurements](Low-latency.md#english). Use ⌘0 for direct preview. ⌘G toggles interpolation, ⌘U toggles scaling, ⌘F toggles fullscreen and ⌘S saves a local screenshot.
4. Use **Benchmark** (⌘T) while motion continues. The benchmark compares settings on the current source and display, then restores your original settings. Choose **Apply settings** to apply a suggestion. Press Esc to cancel. The latency metric runs from app callback to display presentation, excluding controller, game and capture device delay.
5. For a compatibility report, choose **Display → Export compatibility report** or use the command below. Review the report before sharing. The app does not send it anywhere.

```sh
dist/ConsoleFlow.app/Contents/MacOS/ConsoleFlow --diagnostics
./Tests/verify.sh
./Tests/verify.sh --local
```

ConsoleFlow is an independent implementation under the [MIT License](../LICENSE). Its workspace is inspired by the [Veyra project](https://github.com/Likely7/Veyra-NRVideo).
