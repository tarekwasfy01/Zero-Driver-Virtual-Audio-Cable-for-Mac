# Technical design

## Purpose

This Lite project presents one local Core Audio playback endpoint and one recording endpoint. It is designed to be small enough to inspect, build, and embed in another macOS app. It does not create a USB peripheral or install a device driver.

## Endpoint contract

| Endpoint | macOS role | User selects it in |
| --- | --- | --- |
| **Cable 1 Input** | Playback/output destination for source audio | Sound output in the source app |
| **Cable 1 Output** | Recording/input source exposed from the tapped stream | Sound input in the destination app |

The words “Input” and “Output” are named from the point of view of the cable. Cable 1 Input accepts app playback. Cable 1 Output supplies that audio to an app’s recording/input side.

## Runtime components

### SwiftUI app

`src/ZeroDriverAudioCableApp.swift` presents status and controls, creates the local route state, launches the bundled router, and stops it when the user stops the cable or quits the app. It shows a permission guide that opens macOS’s privacy settings and exposes the router log for diagnosis.

### Go router

`backend/main.go` starts one `CableTapInput` and one `CableSpeakerTap` helper. It reads PCM blocks from the playback tap, applies the current one-cable route, and writes the result to the recording helper. Child processes are stopped with the router’s lifecycle. The route file is local app data; audio samples are not written to disk by the router.

### Playback tap helper

`CableSpeakerTap.m` creates the public Cable 1 Input aggregate and a process/device-scoped tap used to read audio sent to that endpoint. It forwards captured PCM to the router. It also selects a physical output as an underlay so the Mac can continue monitoring the sound through the selected speakers/headphones.

### Recording helper

`CableTapInput.m` creates a process tap and a public aggregate that exposes Cable 1 Output. It reads audio from the router, queues output through Core Audio, and keeps its capture IOProc active. Diagnostic counters record frame counts and peak levels; nonzero peak values are needed to distinguish actual audio from callbacks carrying zero-filled buffers.

## Permission and TCC behavior

Creating and reading Core Audio process taps is system-audio capture. The app supplies `NSAudioCaptureUsageDescription`; the app bundle carries the sandbox audio-input entitlement. Its child helpers inherit the sandbox. The user must approve System Audio Recording in System Settings.

Permission can be attached to a code identity and may be invalidated in practice when a local build is re-signed or replaced. Core Audio can continue invoking an IOProc with zero-filled samples after access is denied. Therefore, “helper started” and “Ready” only prove that the endpoints and processes started. They do not prove that the tap is authorized or that audio is flowing. Check a peak meter or perform a known-tone probe.

For a stale local approval, first remove and re-add the exact app in **Privacy & Security → Screen & System Audio Recording → Only System Audio Recording**, then fully quit and reopen the app. A targeted `tccutil reset AudioCapture com.tarekwasfy.zerodrivervirtualaudiocable` clears the prior decision; it does not grant access. After reset, add the app again in System Settings and relaunch. Never edit the TCC database directly.

## Data handling

- Audio is routed locally between Core Audio helper processes.
- The Lite app has no network transport and does not upload audio.
- Audio data is not persisted by the router.
- The router writes a diagnostic log in the app’s container. Logs can include endpoint names, frame counts, and peak values; they should not contain audio samples.
- The app does not silently grant itself system-audio permission.

## Compatibility and audio caveats

The app targets macOS 14.2 or later because the design uses Core Audio taps. Apple can change Core Audio behavior between releases. The actual output device, selected sample rate, and the source/destination apps affect latency and conversion. The project is not a claim of bit-perfect sample preservation or universal compatibility with every audio host.

## Build and verification

`build.sh` compiles the Go router and Objective-C helpers for Intel and Apple Silicon, builds the SwiftUI app, assembles the `.app`, and applies ad-hoc signatures for development. Direct distribution uses Developer ID signing and Apple notarization as described in [`RELEASING.md`](RELEASING.md).

An end-to-end audio test should:

1. Start the app and confirm the route reports Ready.
2. Select Cable 1 Input as the source output and Cable 1 Output as the destination input.
3. Send a known tone through the route.
4. Confirm a nonzero captured peak and a nonzero recording-side peak.
5. Stop the app and confirm helpers exit and endpoint cleanup is attempted.

Frame counts alone are insufficient: callbacks can continue while the samples are silent.

## Extension points

An application embedding this path should keep each responsibility separate: UI and lifecycle, route validation, sample transport, tap creation, device publication, diagnostics, and permission onboarding. Use stable bundle identifiers and signatures for deployed builds. Avoid assuming that the app’s permission entry automatically applies to arbitrary standalone helper binaries.

The current app deliberately supports a single cable. Adding multiple cables requires unique aggregate/tap UIDs, collision-safe startup and teardown, routing graph validation, and tests for cross-routing and circular routes. Those features are outside this Lite release.
