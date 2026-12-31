<p align="center">
  <img src="App/Assets.xcassets/AppIcon.appiconset/icon-dark.png" width="112" alt="CutManAI icon">
</p>

<h1 align="center">CutManAI Mobile</h1>

<p align="center">
  A manual camera for iPhone that films a fight night<br>
  and hands every clip to the control room over the local network.
</p>

<p align="center">
  iOS 17+ · Swift 6 · SwiftUI · no third-party libraries
</p>

<p align="center">
  <img src="docs/images/camera.png" width="24%" alt="Recording, with focus and exposure locked">
  <img src="docs/images/pro.png" width="24%" alt="Manual controls: ISO, shutter, focus, white balance">
  <img src="docs/images/lut.png" width="24%" alt="Choosing a LUT on the live picture">
  <img src="docs/images/uploads.png" width="24%" alt="Videos on their way to the control room">
</p>

<p align="center"><sub>Simulator screenshots, with a drawn scene in place of the live picture.</sub></p>

A **cutman** is the corner man who fixes the boxer between rounds. CutManAI does
the same job for the footage of a boxing event: the videographers film, the
control room (the *regia*) reviews and publishes the clips within minutes. This
is the videographers' half, the iPhone app.

## What it does

**Camera**
- Manual ISO, shutter, focus and white balance, with anti-flicker for arena lights
- Live LUTs: the built-in ones, your own `.cube` files, or one made on the picture;
  compare with and without, and choose whether the LUT goes into the video
- Zebra, focus peaking and audio levels
- ProRes and Apple Log, on the iPhones that have them
- Recording to an external USB-C drive
- Presets, and recording with the phone's physical buttons

**Sending to the control room**
- Pairing with a QR code, confirmed by the same four digits on both screens
- Uploads go on in the background, with the screen off
- An interrupted upload resumes from the parts already received
- Every part and the whole file are checked with SHA-256

The camera also works on its own, without a control room. The app is in Italian
and English.

> [!NOTE]
> The control-room software is a separate, private project. This repository
> contains the app and the [protocol](Contract/PROTOCOL.md) the two speak.

## How the link is protected

- HTTPS only. The app pins the public key it read from the QR code, so another
  machine on the same Wi-Fi cannot take the control room's place.
- Each phone signs in with its own key, kept in the Secure Enclave.
- A phone gets in only after someone in the control room accepts it.
- No accounts, no ads, no analytics.

## Inside

| Package | Job |
|---|---|
| `CutmanCamera` | capture, manual controls, LUTs, recording |
| `CutmanProtocol` | messages, pairing, keys, server key pinning |
| `CutmanTransfer` | the upload queue: parts, retries, background session |
| `CutmanLibrary` | the original files in the photo library |
| `CutmanAppModel` | the state and rules behind the screens |

`App/` holds the SwiftUI screens, `Contract/` the protocol with its OpenAPI file
and example messages, `spike/` the early experiments.

## Build it

You need a Mac with Xcode 26.3 or later and
[XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
git clone https://github.com/ArtiomIV/cutman-ai_mobile.git
cd cutman-ai_mobile
xcodegen generate
open CutmanMobile.xcodeproj
```

Choose a simulator and press Run. On a real iPhone, first set your own team in
*Signing & Capabilities*. The simulator has no camera: the live picture needs a
real phone.

Tests of one package:

```bash
cd Packages/CutmanProtocol && swift test
```

More: [languages](docs/LANGUAGES.md) · [control-room hotspot](docs/HOTSPOT.md)

## Status

Version 1.0.0 is being prepared for the App Store. Sending to an FTP server is in
development and not on this branch yet.

## Licence

No open-source licence: the code is here to be read. All rights reserved.
