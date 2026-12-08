<p align="center"><img src="screenshots/icon.png" width="128" alt="USB Hub Manager icon"></p>

# USB Hub Manager

A small macOS menu bar app for streamers who run a **capture card, a camera, a headphone and a wired network adapter through one USB hub**.
It shows what is plugged in, how much power the hub is giving out, and tells you the moment something drops.

<p align="center">
  <img src="screenshots/panel-dark.png" width="640" alt="USB Hub Manager panel, dark mode">
</p>
<p align="center">
  <img src="screenshots/panel-light.png" width="640" alt="USB Hub Manager panel, light mode">
</p>

## What it does

- **Stream devices at a glance**: green or red chips for capture card, camera, headphone and wire (with the wire's IP address).
- **Hub power**: power used by every device against what the Mac gives the hub, with a bar that turns orange and red near the limit.
- **Keeps sound on your headphone**: when macOS falls back to the built-in speakers or mic after a replug, it moves sound back to the headphone.
- **Alerts**: a sound and a notification when a stream device is unplugged or comes back.
- **Warnings that matter**: headphone sound failing on a USB 2.0 hub shared with video devices, wire without an IP address, hub power almost used up.
- **Game Sound Monitor control**: turn game sound on or off, change its volume, open or quit it, all from the same panel.
- **Tell it what each device is**: every device has a small menu (Capture card, Camera, Headphone, Wire, Other) if the automatic guess is wrong.

The labels in the app are in simple Roman Urdu.

## Install

1. Download `USBHubManager-macOS.zip` from [Releases](../../releases/latest) and unzip it.
2. Move **USB Hub Manager** to your Applications folder and open it.
3. The app is not notarised. The first time, right-click the app and choose **Open**, or allow it in System Settings → Privacy & Security.
4. Look for the cable icon in the menu bar. Turn on "Login par khud chalu ho" in Settings to start it with your Mac.

Needs macOS 14 or newer. Works on Apple Silicon and Intel.

## Game Sound Monitor

[Game Sound Monitor](https://github.com/mubashirhussainkhadim/game-sound-monitor-downloads) plays your capture card's sound in your headphones.
On/off and volume control from this panel needs Game Sound Monitor 2.2 or newer; with older versions the panel can only open and close it.
If Game Sound Monitor is not installed, that card is hidden.

## Build from source

```bash
./build.sh
```

This needs the Xcode command line tools. It builds a universal app into `dist/` and a release zip.

```bash
"dist/USB Hub Manager.app/Contents/MacOS/USBHubManager" --dump
```

prints the same information as text, which is handy for bug reports.

## How it reads power

Per-device power comes from the USB configuration descriptor (`bMaxPower`) or the power macOS allocated to the device.
That is the most the device may draw, not a live measurement. The hub budget is the value macOS reports for the hub.

## Author

Made by Mubashir Hussain · [mubashirhussain.com](https://mubashirhussain.com) · [Mubashir Gaming on YouTube](https://www.youtube.com/@mubashirgaming01)
