# Developer guide: driverless virtual audio cables on macOS

This document describes the existing implementation of **Zero-Driver Virtual Audio Cable for Mac**, by Tarek Wasfy. The shipped SwiftUI application, available as a notarized package or through the [repository's Homebrew tap](../README.md#install-with-homebrew), is intentionally a small demonstration with **one** playback/recording pair. It is not a full audio workstation, installer SDK, or multi-cable user interface. The underlying source can serve as a starting point for integrating virtual audio endpoints into another macOS application.

## License and attribution

The repository is distributed under the [BSD 2-Clause License](../LICENSE). You may reuse and modify the source, including in commercial and closed-source applications, provided the terms of that license are followed. Preserve the copyright notice, conditions and disclaimer in redistributed source. For binary redistribution, include the complete license in the accompanying documentation or materials. Retain the applicable notices in [UPSTREAMS.md](../UPSTREAMS.md). A short credit is useful, but does not replace the complete required notice.

Suggested voluntary credit: “Includes Zero-Driver Virtual Audio Cable for Mac by Tarek Wasfy (BSD-2-Clause).” The host application need not adopt the demo application's name, icon or UI. Do not imply Apple endorsement or approval.

## What “driverless” means

The implementation uses the public macOS Core Audio HAL interfaces to create aggregate devices and system audio taps at runtime. It does not install a separate HAL audio server driver plug-in, kernel extension, DriverKit extension, USB/IP device or Bluetooth device. Ordinary user-space processes still run, and system audio permission is still required.

The two endpoints are Core Audio aggregate devices, not independently emulated USB audio hardware. The existing implementation may require physical audio devices as underlays. Consequently there is no guarantee of a silent playback sink, an input-only capture endpoint on every machine, independent hardware clocks, or universal compatibility.

## Signal path

```text
Source application
    -> Cable N Input (public playback aggregate)
    -> device-scoped Core Audio tap
    -> private reader aggregate / IOProc
    -> CableSpeakerTap stdout (PCM)
    -> CoreAudioCableServer (Go)
    -> CableTapInput stdin (PCM)
    -> AudioQueue rendering in CableTapInput
    -> process tap on CableTapInput
    -> Cable N Output (public recording aggregate)
    -> Destination application
```

The cable names are from the cable's point of view: the source application selects Cable N Input in its output picker; the destination application selects Cable N Output in its input picker. The playback and recording helpers may both render through a physical output; monitoring, duplicate output or acoustic feedback can occur.

### 1. Creating the playback endpoint

Source: [CableSpeakerTap.m](../src/AudioHelpers/CableSpeakerTap.m).

1. Enumerate audio devices using `AudioObjectGetPropertyDataSize` and `AudioObjectGetPropertyData`. The current selection heuristic ranks physical output candidates, preferring built-in hardware. It excludes some known virtual-device names but is not a general isolation mechanism.
2. Build an aggregate-device composition with an endpoint name, UUID-derived UID and public visibility. If physical hardware is found, make its UID the main subdevice and include it in the subdevice list.
3. Call `AudioHardwareCreateAggregateDevice`. If no hardware is available, the helper attempts a tap-only aggregate and checks whether output streams actually exist.
4. Instantiate `CATapDescription` using `initExcludingProcesses:andDeviceUID:withStream:` with the playback aggregate UID and stream zero. Create the device-scoped tap with `AudioHardwareCreateProcessTap`. The tap is public and unmuted.
5. Create a separate private aggregate for the reader, then attach the tap UID via `kAudioAggregateDevicePropertyTapList`. Read the tap's format from `kAudioTapPropertyFormat`.
6. Use `AudioDeviceCreateIOProcID` and `AudioDeviceStart` to receive samples. The callback expects 32-bit floating-point PCM, reads the first audio buffer, averages the channels and uses a phase accumulator for elementary sample-rate conversion to 48 kHz. A bounded ring decouples capture from pipe output.
7. Emit the line `READY`, then transmit signed 16-bit little-endian mono PCM on stdout. Diagnostic messages go to stderr.

The public aggregate supplies the selectable playback device; the tap itself supplies the captured stream. The private aggregate is used internally to read the tap.

### 2. Creating the recording endpoint

Source: [CableTapInput.m](../src/AudioHelpers/CableTapInput.m).

1. Create a mono 48 kHz floating-point `AudioQueue` output. The helper selects an available physical output using its ranking heuristic, feeds the queue from a ring buffer and supplies zeros during underruns. Incoming PCM from stdin is converted from signed 16-bit samples to float.
2. Obtain the Core Audio process object representing the helper's own PID using `kAudioHardwarePropertyTranslatePIDToProcessObject`.
3. Request a stereo mixdown of that process via `CATapDescription.initStereoMixdownOfProcesses` and `AudioHardwareCreateProcessTap`. The tap is public and unmuted. It captures the helper's rendered output, not arbitrary samples written directly into a HAL device.
4. Create a public aggregate with a random UID. The existing code attempts physical input underlays first, then physical output underlays, then a tap-only composition. It attaches the tap UID using the tap-list property and checks input channel availability.
5. Where supported, set the preferred stereo input channels to the trailing tap channels. A physical input underlay can expose real microphone channels to a client; preferred channels do not guarantee isolation. A physical output underlay may create a duplex device. Developers must explicitly check the resulting channel layout and disclose physical-device access where applicable.
6. Start a capture IOProc on the public aggregate to keep it active. The destination app can then select the aggregate as a recording device. The helper emits `READY` after setup, but this alone does not establish that TCC authorized nonzero audio.

### 3. Routing and buffering

Source: [backend/main.go](../backend/main.go).

The router launches one recording helper and one playback helper per configured cable, reads a line containing READY from each and then moves PCM through anonymous subprocess pipes. The router uses blocks of 480 mono samples (960 bytes, nominally 10 ms at 48 kHz) and a 10 ms ticker. The playback capture ring holds roughly one second of PCM; overflow discards old samples. Each input may feed one or more output destinations. The graph deduplicates edges; when multiple available sources feed an output the samples are averaged and bounded to the signed 16-bit range. Switch mode selects a zero-based source index; pair-split adds its matching diagonal route.

This is asynchronous user-space routing, not a virtual hardware clock or bit-perfect stereo transport. Buffering, physical hardware, sample-rate conversion, scheduling and pipe writes affect latency and drift. A blocked destination can delay the routing loop. The demo does not benchmark sustained throughput or multi-cable isolation.

## Integrating the existing backend into another app

The demo's UI is not required by the backend. Build the original repository using its existing build script:

```sh
./build.sh
```

The resulting app contains three executables under Contents/Helpers:

- CoreAudioCableServer — Go router
- CableSpeakerTap — playback device and reader
- CableTapInput — recording device and renderer

Copy these helper executables into the host application's bundle using an Xcode Copy Files phase or equivalent build step. Keep the helper filenames: the Go router currently identifies the playback helper by the substring CableSpeakerTap. Re-sign them using the host's appropriate signing identity and unique code identifiers before signing the enclosing host. Include the complete LICENSE and applicable notices in your binary distribution. Do not copy the demo's signature or provisioning profile.

Use an app-container file for the route JSON. The host can run the Go router using Foundation Process, Qt QProcess, Rust Command or another subprocess API. Pass arguments directly rather than invoking a shell.

For the existing one-cable configuration:

```json
{"count":1,"routes":[{"mode":"pair","inputs":[1],"outputs":[1],"active":0}]}
```

The router's existing command-line contract is:

```sh
CoreAudioCableServer --count 1 --routes /absolute/path/routes.json \
  --mic-helper /absolute/path/CableTapInput \
  --speaker-helper /absolute/path/CableSpeakerTap \
  --owner-pid HOST_PID
```

Use absolute executable paths and replace HOST_PID with the real process ID of the host app. Monitor stdout/stderr without blocking; the demo directs both to a local log. A line containing READY means the helpers started. Verify actual nonzero PCM at the destination separately. Stop by sending SIGTERM, allow time for cleanup, then ensure all helpers have exited. The owner-PID check runs during the main routing loop, not throughout startup. In the existing code some startup failures call log.Fatal, which bypasses deferred cleanup. The initial global stale-device cleanup may destroy another running instance's devices; keep only one router session active, and do not assume independent host applications can coexist without modification. A forced kill can leave stale endpoints.

### Optional: request up to 32 pairs from the existing command-line backend

The existing Go router checks that count is between 1 and 32. Both Objective-C helper programs also accept cable numbers in this range. The shipped demo always requests a single pair. No code change to the demo or release is needed to explain this interface.

An integrating developer can create a matching route file in its own application. For example, 32 independent logical pairs in Swift:

```swift
let count = 32
let routes: [[String: Any]] = (1...count).map { n in
    ["mode": "pair", "inputs": [n], "outputs": [n], "active": 0]
}
let plan: [String: Any] = ["count": count, "routes": routes]
let data = try JSONSerialization.data(withJSONObject: plan)
try data.write(to: routesURL, options: .atomic)
// Launch the existing router with --count 32 and --routes routesURL.path.
```

The example is intentionally illustrative; routesURL belongs to the host app's container. The route file must contain exactly count entries and every input/output cable number must be in range. Independent pairs map input N to output N. Multiple cable configuration starts up to two helpers per pair. This documents the accepted configuration range, not a demonstrated 32-cable production guarantee. Before integration, test 1, 2, 8, 16 and 32 pairs on both architectures, check for collisions and unexpected physical channels, test permission denial, host exit, startup failure, and measure latency/dropouts. Do not run multiple routers concurrently with the unchanged source.

## App Sandbox and Mac App Store integration

The demo bundles its user-space helper executables and includes a host sandbox/audio-input entitlement and helper sandbox-inheritance entitlements. This avoids installing separate drivers in shared system locations. The host must provide its own accurate NSAudioCaptureUsageDescription; if it uses microphone hardware it must declare and request the appropriate input access. System Audio Recording permission is controlled by macOS, not the application. Do not bypass TCC. Denied capture may still produce callbacks with zero-valued samples.

Use the host's real signing and provisioning configuration and validate the app in its sandbox. Test microphone underlay disclosure and channel isolation carefully. Document the audio-routing feature and required user permissions for App Review. The existing demo is distributed as a Developer ID-notarized app, not a Mac App Store-approved release. This is an architecture suitable for evaluating sandboxed integration, not evidence that any specific host application will pass review. The terms of Apple's public API documentation, signing requirements and App Review apply.

Official Apple reference: [Capturing system audio with Core Audio taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps), [App Sandbox](https://developer.apple.com/documentation/security/app-sandbox), [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/).

## Build and verification scope

The source builds for Intel and Apple Silicon and targets macOS 14.2 or later. A current macOS SDK is needed to compile the tap APIs. This developer guide describes the existing implementation; no binaries, source code, entitlements, Homebrew cask, build scripts or demo behavior have been changed by the documentation update. The 32-pair example is not newly compiled or hardware-tested.
