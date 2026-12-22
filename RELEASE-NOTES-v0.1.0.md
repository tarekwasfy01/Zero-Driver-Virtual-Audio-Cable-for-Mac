# Zero-Driver Virtual Audio Cable for Mac 0.1.0

## First public release

- One local Core Audio playback destination, **Cable 1 Input**.
- One local Core Audio recording source, **Cable 1 Output**.
- Universal app build for Intel and Apple Silicon Macs running macOS 14.2 or later.
- Compact SwiftUI control app with start/stop, permission guidance, and logs.
- No separately installed kernel or device driver, USB/IP transport, Bluetooth emulation, or network audio path.
- Developer ID signed installer package, accepted by Apple Notary Service and stapled for direct distribution.

### First launch

macOS requires System Audio Recording permission. In **System Settings → Privacy & Security → Screen & System Audio Recording → Only System Audio Recording**, enable **Zero-Driver Virtual Audio Cable for Mac**. Quit and reopen the cable app after changing permission. Then select Cable 1 Input as the source app’s output and Cable 1 Output as the destination app’s input.

The app is distributed under BSD 2-Clause terms. See the repository README and license for details.
