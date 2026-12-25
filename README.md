# Zero-Driver Virtual Audio Cable for Mac

**Free, open-source virtual audio cable for macOS — a driverless Core Audio loopback reference implementation and embeddable audio-routing backend.** The downloadable demo intentionally provides one local virtual playback device and one recording device. The BSD-2-Clause source is available for developers building their own macOS audio applications.

[Download the demo](https://github.com/tarekwasfy01/Zero-Driver-Virtual-Audio-Cable-for-Mac/releases/latest) · [Homebrew installation](#install-with-homebrew) · [Developer guide](docs/DEVELOPER-GUIDE.md) · [Technical design](docs/TECHNICAL-DESIGN.md) · [License](LICENSE)

Unlike traditional BlackHole or Soundflower-style workflows that use a separately installed audio driver, this implementation constructs Core Audio aggregate devices and taps at runtime. It is not a drop-in replacement for every configuration of those products.

The name **Zero-Driver** means that the user does not install a separate kernel or device driver. The app still contains ordinary user-space processes and macOS still requires system-audio permission. This project does not create a USB device, use USB/IP, emulate Bluetooth, install a kernel extension, or ship a DriverKit extension.

## What you get

- **Cable 1 Input** — choose this as the output device in the app that produces sound.
- **Cable 1 Output** — choose this as the input device in the app that receives sound.
- A compact SwiftUI app with Start, Stop, permission-guide, and log controls.
- A local Core Audio router and two small Core Audio helpers.
- A universal app build for Intel and Apple Silicon Macs.
- BSD 2-Clause licensed source code; see [`LICENSE`](LICENSE).

The route stays on this Mac. The demo exposes one cable and no multi-cable UI or routing groups. The underlying command-line backend accepts a count of 1–32 with a matching route file; this is a source-level configuration range, not a tested 32-cable guarantee. USB/IP and Bluetooth features are intentionally excluded.

## Quick start

1. Install the notarized package from the [latest GitHub release](https://github.com/tarekwasfy01/Zero-Driver-Virtual-Audio-Cable-for-Mac/releases/latest).
2. Open **Zero-Driver Virtual Audio Cable for Mac**. The cable starts automatically.
3. If macOS asks, allow **System Audio Recording** for the app. Follow [the permission guide](#system-audio-permission).
4. In the source app, choose **Cable 1 Input** as its audio output.
5. In the destination app, choose **Cable 1 Output** as its audio input.

Example: choose Cable 1 Input as the output in a browser and Cable 1 Output as the input in a recorder or meeting app. The helper also forwards the source audio to the physical output selected by macOS, so you can normally monitor it on your speakers or headphones while routing it.

To recreate the endpoints, press **Stop**, then **Start Cable**. If an app opened before the cable started and does not list Cable 1 Output, quit and reopen that app so it refreshes its audio-device list.

## Install with Homebrew

This repository is also a Homebrew tap, so no separate tap repository is needed. Add it and install the cask:

```sh
brew tap tarekwasfy01/zero-driver-virtual-audio-cable-for-mac https://github.com/tarekwasfy01/Zero-Driver-Virtual-Audio-Cable-for-Mac.git
brew install --cask tarekwasfy01/zero-driver-virtual-audio-cable-for-mac/zero-driver-virtual-audio-cable
```

The cask installs the Developer ID signed and notarized release PKG. On first launch, enable **Only System Audio Recording** permission as described below, then quit and reopen the app. Remove it with:

```sh
brew uninstall --cask zero-driver-virtual-audio-cable
```

## How the audio path works

```text
Source app
    │ audio output
    ▼
Cable 1 Input (public Core Audio aggregate device)
    │ device-scoped Core Audio tap
    ▼
CableSpeakerTap → local Go router → CableTapInput
                                   ├─ physical output selected by macOS
                                   └─ process tap exposed as Cable 1 Output
                                          │ audio input
                                          ▼
                                      Destination app
```

The SwiftUI app manages the local router process and reports whether the route started. `CableSpeakerTap` reads audio sent to the public playback endpoint. The Go router moves PCM blocks between helpers. `CableTapInput` publishes the recording endpoint and keeps its process tap active so macOS can supply captured samples. The endpoint devices are Core Audio aggregates backed by process/device taps; they are not USB Audio Class devices.

All helpers run as ordinary user-space child processes. There is no custom kernel code, HAL plug-in, KEXT, DriverKit extension, USB transport, or background daemon installed by this Lite app. See [Technical design](docs/TECHNICAL-DESIGN.md) for the components and lifecycle.

## System-audio permission

Core Audio process taps require macOS **System Audio Recording** permission. On recent macOS versions, the control is under:

**System Settings → Privacy & Security → Screen & System Audio Recording → Only System Audio Recording**

Turn on **Zero-Driver Virtual Audio Cable for Mac** in the audio-only section. Screen recording is not needed for this audio-only route. The app includes `NSAudioCaptureUsageDescription` and the standard sandbox audio-input entitlement. The helper processes inherit the app sandbox.

After changing this permission, quit and reopen the cable app. macOS may display a dialog saying the app must quit before it can record audio from open apps; choose **Quit & Reopen**. Also reopen any destination app that was already running before Cable 1 Output appeared.

### Troubleshooting silent or missing endpoints

1. Confirm the app says **Ready · one playback and recording pair**.
2. Confirm the producing app actually uses **Cable 1 Input** as its output. The Mac’s default output and each application’s selected output can differ.
3. Open the **Audio Permission Guide** and check the **Only System Audio Recording** list. The permission belongs to this signed app. If the app is missing, use **+** and add the exact installed app from `/Applications`.
4. If the app is listed but audio capture stays silent after an app update or re-sign, quit the app, remove its row from the audio-only list, add the current app bundle again with **+**, turn it on, and reopen the app. Reopen the destination app too.
5. If macOS retains a stale denial, you can reset only this app’s audio-capture decision, then add the app again in System Settings and relaunch it:

   ```sh
   tccutil reset AudioCapture com.tarekwasfy.zerodrivervirtualaudiocable
   ```

   Resetting removes the previous decision; it does not grant permission. The app must be re-added or approved in System Settings. Do not edit the TCC database directly.
6. Use **Open Log** to inspect startup and sample-level diagnostics. A route can report Ready while a denied tap produces zero-valued samples, so a nonzero audio meter or a tone test is the useful end-to-end check.

macOS owns this permission. The app cannot silently grant itself access, and the user may revoke the permission at any time.

## Requirements

- macOS 14.2 or later.
- Intel or Apple Silicon Mac.
- For building from source: Xcode Command Line Tools and Go 1.23 or later.
- For package notarization: a valid Developer ID Application identity, Developer ID Installer identity, and App Store Connect API key with permission to submit to Apple Notary Service.

## Build from source

```sh
./build.sh
open "build/Zero-Driver Virtual Audio Cable for Mac.app"
```

If Go is not on `PATH`, provide its executable explicitly:

```sh
GO=/path/to/go ./build.sh
```

The build script creates a universal app and uses ad-hoc signatures for local development. It removes and recreates the generated app bundle in `build/`; keep source changes outside that generated bundle. See [the release guide](docs/RELEASING.md) for signing, notarization, verification, and GitHub publishing.

## Developer ID package and notarization

For direct distribution outside the Mac App Store, build first and then run:

```sh
./build.sh
./sign-notarize-pkg.sh
```

The release script signs each nested helper and the app with Developer ID, verifies the app’s code signature, builds and signs an installer package, submits that package to Apple Notary Service, waits for acceptance, staples the accepted ticket to the package, and validates the stapled ticket. Its output is:

```text
build/Zero-Driver Virtual Audio Cable for Mac-0.1.0.pkg
```

The script uses the login keychain and a local App Store Connect API key. It does not contain a key password. The API key file must stay outside the repository. You can override the default local settings with `DEVELOPER_ID_APPLICATION_IDENTITY`, `DEVELOPER_ID_INSTALLER_IDENTITY`, `SIGNING_KEYCHAIN`, `NOTARY_API_KEY_PATH`, `NOTARY_API_KEY_ID`, and `NOTARY_ISSUER_ID` environment variables. Never commit private keys, API keys, provisioning profiles, or passwords.

`sign-notarize-app.sh` is the alternative app-ZIP workflow. It notarizes a ZIP containing the app bundle and staples the ticket to the app. Package and app-ZIP notarization are separate from Mac App Store signing, provisioning, review, and distribution.

## Reuse in another app

The demo is intentionally small enough to study and adapt. **The SwiftUI interface is not required by the backend.** The existing Go router and Objective-C helper executables can be embedded into another macOS application's bundle and launched using that host's subprocess API.

Read the [Developer Guide](docs/DEVELOPER-GUIDE.md) for a step-by-step explanation of the existing implementation: device creation, public and private Core Audio aggregate devices, taps, sample transport, route JSON, licensing, sandboxing and the App Store review process.

| Capability | Existing backend |
| --- | --- |
| Playback and recording endpoints | Public Core Audio aggregate devices |
| Audio capture | Native Core Audio device-scoped and process taps |
| Transport | Local user-space pipes, 48 kHz mono signed 16-bit PCM |
| Cable count | CLI accepts 1–32, demo uses 1 |
| Integration | Bundled subprocesses, no separate audio driver installation |
| Licensing | BSD-2-Clause; preserve complete required notices |

### Backend components

| File | Role |
| --- | --- |
| `src/ZeroDriverAudioCableApp.swift` | App UI, lifecycle, status, permission help, log access |
| `backend/main.go` | PCM routing, configurable cable count and child-process lifecycle |
| `src/AudioHelpers/CableSpeakerTap.m` | Public playback aggregate and device tap reader |
| `src/AudioHelpers/CableTapInput.m` | Process tap capture and recording aggregate |
| `App.entitlements` | App sandbox and audio-input capability |
| `Helper.entitlements` | Sandbox inheritance for child helpers |
| `build.sh` | Universal app build |
| `sign-notarize-pkg.sh` | Developer ID installer signing and notarization |

An integrating app can embed the router and helper binaries, create the route JSON, launch the router with helper paths, and stop it with the app lifecycle. It must include its own accurate `NSAudioCaptureUsageDescription`, declare the appropriate sandbox entitlement, obtain the user’s permission, and handle denied permission as a real failure instead of treating an active callback as proof that audio is present. Review and retain the relevant notices in [`UPSTREAMS.md`](UPSTREAMS.md) and [`LICENSE`](LICENSE).

### Configure multiple cable pairs in a host application

The existing backend accepts `--count` in the range 1–32 and requires a route JSON containing exactly that many entries. Each entry refers to logical cable numbers. Both Core Audio helpers accept cable numbers in this range. The shipped demo always requests a single independent pair. Multi-cable performance, endpoint isolation, startup failures and cleanup need validation before production use; the unchanged backend includes a global stale-device cleanup, so do not run multiple router sessions concurrently. See the [Developer Guide](docs/DEVELOPER-GUIDE.md#optional-request-up-to-32-pairs-from-the-existing-command-line-backend) for an example.

## License and upstreams

This project is distributed under the BSD 2-Clause License. The Go router is adapted from the `cmd/coreaudio-cable-server` component of [macos-virtual-usb-bluetooth-controller-enumeration](https://github.com/tarekwasfy01/macos-virtual-usb-bluetooth-controller-enumeration). The Objective-C helpers and SwiftUI app are from the Virtual Cables macOS implementation. This repository contains the Core Audio path and a one-cable demo; the backend also accepts configurable counts. It intentionally excludes USB/IP, Bluetooth, DriverKit, and kernel-extension code. The source and modification notes are in [`UPSTREAMS.md`](UPSTREAMS.md).

Reuse in commercial, proprietary or open-source applications is permitted under the BSD 2-Clause terms. Retain the full copyright notice, conditions and disclaimer in redistributed source or materials accompanying binary redistribution. A voluntary credit in an About screen may read: “Includes Zero-Driver Virtual Audio Cable for Mac by Tarek Wasfy (BSD-2-Clause).” A brief credit alone is not a substitute for the complete license text.

Apple frameworks and SDKs are supplied by Apple and remain subject to Apple’s terms. The BSD license does not grant rights to Apple trademarks, signing credentials, or platform components.

## Scope and limitations

- The demo provides one playback endpoint and one recording endpoint, with no multi-cable UI.
- The backend accepts up to 32 pairs, but simultaneous operation and additional routing modes are unverified by this demo.
- Physical audio-device underlays may be required: a recording aggregate may expose microphone channels or additional output channels. Test the actual channel layout.
- The PCM transport downmixes to mono; physical monitoring, latency, drift and underruns can occur.
- No network streaming, USB device enumeration, USB/IP, or Bluetooth functionality.
- Audio capture requires explicit macOS permission and can be silent if that permission is denied or stale.
- Audio timing and format conversion are provided by macOS Core Audio; this project does not promise bit-perfect output for every app, device, or sample rate.
- Notarization helps Gatekeeper verify direct-distribution software. It is not an App Store approval or a guarantee of compatibility on every Mac.

## App Store status

This project is a separately distributed Developer ID app. It is not a Mac App Store submission. Apple review, sandbox entitlement approval, and App Store availability are separate from this notarized GitHub release. The full Virtual Cables app is a separate product; check the [developer’s App Store page](https://apps.apple.com/de/developer/tarek-wasfy/id6829365720) for its current availability.
