import AppKit
import SwiftUI

@main
struct ZeroDriverAudioCableApp: App {
    @StateObject private var cable = CableSession()
    @AppStorage("didShowSystemAudioCaptureGuideForDistributionBuild") private var didShowSystemAudioCaptureGuide = false
    @State private var showSystemAudioCaptureGuide = false

    var body: some Scene {
        WindowGroup {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Group {
                        if let url = Bundle.main.url(forResource: "VirtualCables", withExtension: "png"),
                           let image = NSImage(contentsOf: url) {
                            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                        } else {
                            Image(systemName: "cable.connector").resizable().aspectRatio(contentMode: .fit)
                        }
                    }
                    .frame(width: 42, height: 42)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Zero-Driver Virtual Audio Cable for Mac").font(.headline)
                        Text("Full version coming soon to the Apple App Store")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Link("Browse all apps by Tarek Wasfy", destination: URL(string: "https://apps.apple.com/de/developer/tarek-wasfy/id6829365720")!)
                            .font(.caption)
                    }
                }
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: cable.running ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(cable.running ? .green : .secondary)
                    Text(cable.status)
                }
                HStack {
                    Button(cable.running ? "Restart Cable" : "Start Cable") { cable.start() }
                        .keyboardShortcut(.defaultAction)
                    Button("Stop") { cable.stop() }.disabled(!cable.running)
                    Button("Audio Permission Guide") { showSystemAudioCaptureGuide = true }
                    Spacer()
                    Button("Open Log") { cable.openLog() }.disabled(cable.logURL == nil)
                }
                Text("One local pair · Playback: Cable 1 Input · Recording: Cable 1 Output")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(width: 520)
            .onAppear { cable.start() }
            .onDisappear { cable.stop() }
            .onChange(of: cable.isReady) { _, isReady in
                guard isReady, !didShowSystemAudioCaptureGuide else { return }
                didShowSystemAudioCaptureGuide = true
                showSystemAudioCaptureGuide = true
            }
            .onChange(of: cable.showSystemAudioCaptureGuide) { _, show in
                if show { showSystemAudioCaptureGuide = true }
            }
            .alert("Allow System Audio Recording", isPresented: $showSystemAudioCaptureGuide) {
                Button("Open System Settings") { cable.openSystemAudioSettings() }
                Button("OK", role: .cancel) { }
            } message: {
                Text("For Cable 1 Output to work as a recording input, allow this cable app to record system audio. In System Settings > Privacy & Security > Screen & System Audio Recording, find Zero-Driver Virtual Audio Cable for Mac under ‘Only System Audio Recording’. If it is missing, use + to add this app, then turn it on. Quit and reopen the cable app after changing access.")
            }
        }
        .windowResizability(.contentSize)
    }
}

@MainActor
final class CableSession: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var isReady = false
    @Published private(set) var status = "Stopped"
    @Published private(set) var logURL: URL?
    @Published var showSystemAudioCaptureGuide = false
    private var process: Process?
    private var activeSessionID: UUID?

    private func failureMessage(from log: URL) -> String? {
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return nil }
        return text.replacingOccurrences(of: "\\n", with: "\n").split(separator: "\n")
            .last(where: { $0.localizedCaseInsensitiveContains("failed") || $0.localizedCaseInsensitiveContains("no physical output") })
            .map(String.init)
    }

    private func needsSystemAudioPermissionHelp(from log: URL) -> Bool {
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return false }
        let lower = text.replacingOccurrences(of: "\\n", with: "\n").lowercased()
        return lower.contains("systemaudiocapturepermissionrequired") ||
            lower.contains("systemaudiocapturepermissionrequiredorunavailable") ||
            lower.contains("systemaudiocapturefailed") ||
            lower.contains("system audio capture failed") ||
            lower.contains("audio recording permission") ||
            lower.contains("not permitted")
    }

    func start() {
        stop()
        let sessionID = UUID()
        activeSessionID = sessionID
        isReady = false
        showSystemAudioCaptureGuide = false
        do {
            let fm = FileManager.default
            let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("ZeroDriverVirtualAudioCable", isDirectory: true)
            try fm.createDirectory(at: support, withIntermediateDirectories: true)
            let session = support.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: session, withIntermediateDirectories: true)
            let routes = session.appendingPathComponent("routes.json")
            try Data("{\"count\":1,\"routes\":[{\"mode\":\"pair\",\"inputs\":[1],\"outputs\":[1],\"active\":0}]}".utf8).write(to: routes, options: .atomic)
            let log = session.appendingPathComponent("router.log")
            fm.createFile(atPath: log.path, contents: nil)
            let handle = try FileHandle(forWritingTo: log)
            let helperRoot = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true)
            let server = Process()
            server.executableURL = helperRoot.appendingPathComponent("CoreAudioCableServer")
            server.arguments = ["--count", "1", "--routes", routes.path,
                                "--mic-helper", helperRoot.appendingPathComponent("CableTapInput").path,
                                "--speaker-helper", helperRoot.appendingPathComponent("CableSpeakerTap").path,
                                "--owner-pid", String(ProcessInfo.processInfo.processIdentifier)]
            server.standardOutput = handle
            server.standardError = handle
            server.terminationHandler = { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.activeSessionID == sessionID else { return }
                    let details = self.failureMessage(from: log)
                    self.running = false
                    self.isReady = false
                    self.status = details ?? "Cable process stopped"
                    if self.needsSystemAudioPermissionHelp(from: log) {
                        self.showSystemAudioCaptureGuide = true
                    }
                }
            }
            try server.run()
            process = server
            logURL = log
            running = true
            status = "Starting one local Core Audio cable…"
            Task { await waitForReady(log: log, process: server, sessionID: sessionID) }
        } catch {
            activeSessionID = nil
            status = "Start failed: \(error.localizedDescription)"
            running = false
            isReady = false
        }
    }

    private func waitForReady(log: URL, process: Process, sessionID: UUID) async {
        for _ in 0..<100 {
            guard activeSessionID == sessionID else { return }
            if !process.isRunning {
                guard activeSessionID != nil else { return }
                status = failureMessage(from: log) ?? "Cable process stopped; open the log for details"
                running = false
                isReady = false
                if needsSystemAudioPermissionHelp(from: log) { showSystemAudioCaptureGuide = true }
                return
            }
            if (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").contains("READY") == true {
                guard activeSessionID == sessionID else { return }
                status = "Ready · one playback and recording pair"
                isReady = true
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        status = "Still starting · check the log for Core Audio permission details"
    }

    func stop() {
        activeSessionID = nil
        isReady = false
        guard let old = process else { running = false; return }
        if old.isRunning { old.terminate() }
        process = nil
        running = false
        status = "Stopped"
    }

    func openLog() { if let logURL { NSWorkspace.shared.open(logURL) } }

    func openSystemAudioSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AudioCapture") else { return }
        NSWorkspace.shared.open(url)
    }
}
