# Upstream sources, changes, and notices

This file records the source material included in **Zero-Driver Virtual Audio Cable for Mac** and the boundaries of what this repository redistributes. Preserve this file and the BSD license when reusing the source.

## Source map

| Component | Origin | Included here | Notes |
| --- | --- | --- | --- |
| `backend/main.go` | [`tarekwasfy01/macos-virtual-usb-bluetooth-controller-enumeration`](https://github.com/tarekwasfy01/macos-virtual-usb-bluetooth-controller-enumeration), `cmd/coreaudio-cable-server` | Adapted local Go audio router | Kept the local PCM routing pattern and adapted it for a single cable, helper-managed lifecycle, route file, and local app support. |
| `src/AudioHelpers/CableTapInput.m` | Virtual Cables macOS implementation | Core Audio process tap and recording endpoint helper | Lite-specific single-cable behavior, tap keepalive, sample diagnostics, and endpoint naming. |
| `src/AudioHelpers/CableSpeakerTap.m` | Virtual Cables macOS implementation | Playback aggregate and device tap reader | Lite-specific one-cable endpoint naming, tap reader lifecycle, and stale aggregate cleanup. |
| `src/ZeroDriverAudioCableApp.swift` | Virtual Cables macOS implementation | SwiftUI application shell | Reduced to one local cable with start/stop, permission guidance, and log access. |
| `tools/build-icon.sh` | Project tooling | App icon builder | Uses the project-provided Virtual Cables logo asset. |

The upstream repository and Virtual Cables project are distributed under BSD 2-Clause terms. The applicable notice is retained in [`LICENSE`](LICENSE). The upstream repositories may evolve independently; this project is a snapshot/adaptation and does not automatically track their later changes.

## Intentional exclusions

The following features and code are not part of this Lite repository:

- USB/IP client or server transport.
- USB Bluetooth controller emulation, HCI handling, or Bluetooth profiles.
- DriverKit extensions, kernel extensions, HAL plug-ins, or installed system drivers.
- A multi-cable demo user interface or a validated production multi-cable feature set. The existing source router accepts a configurable count of 1–32 and contains routing graph logic; see [Developer Guide](docs/DEVELOPER-GUIDE.md).
- Network transport or remote audio streaming.

This boundary is deliberate: this repository is a local Core Audio reference implementation only. The word “Zero-Driver” describes the absence of a separately installed kernel/device driver; it does not mean the app has no user-space helper processes or permissions.

## Apple frameworks

The project links Apple-provided Foundation, AppKit, SwiftUI, Core Audio, and AudioToolbox frameworks through the macOS SDK. These frameworks are not vendored here. Apple’s terms, SDK availability, and platform requirements apply to them.

## Third-party Go modules

`backend/go.mod` contains no external Go module dependencies. The router uses the Go standard library. The project does not vendor or download third-party runtime packages as part of the build.

## Binary distributions

The GitHub release contains a Developer ID-signed installer package that Apple Notary Service accepted and that has a stapled ticket. The package is generated from this repository’s source and the local macOS SDK. Signing certificates, private keys, API keys, provisioning profiles, keychain databases, and passwords are not included.

Source redistribution is under BSD 2-Clause. Binary redistribution must also retain the BSD notice in the supplied documentation or other materials. A notarized signature is not an endorsement by Apple and does not change the license.
