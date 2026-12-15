import AppKit
import AVFoundation
import CoreGraphics
import ShotateCore
import SwiftUI

enum ScreenRecording {
    static var isGranted: Bool { CGPreflightScreenCaptureAccess() }

    /// Quits and reopens Yapshot so it picks up a permission granted in System Settings.
    /// macOS ends an app's helper processes with it, so a helper can't do the reopening. Instead
    /// LaunchServices starts a second copy, which waits for this one to exit (see main.swift) and
    /// then opens the welcome window so the user sees the result.
    static func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = true
        config.arguments = ["--wait-for", String(ProcessInfo.processInfo.processIdentifier), "--welcome"]
        // The new copy reports in only after this one exits, so don't wait for the completion to quit;
        // just give a launch error a moment to arrive.
        var failed = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, error in
            guard let error else { return }
            DispatchQueue.main.async {
                failed = true
                Alerts.show("Yapshot couldn't relaunch itself", "Quit it from the menu bar and open it again.\n\n"
                            + error.localizedDescription)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if !failed { NSApp.terminate(nil) } }
    }
}

/// Errors the user must see. A menu bar app has no window of its own, so bring it forward first.
enum Alerts {
    static func show(_ title: String, _ detail: String, in window: NSWindow? = nil) {
        // Never leave a fullscreen overlay covering a modal alert.
        _ = Picker.cancelCurrent(reason: .systemEvent)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = .warning
        if let window, window.isVisible {
            alert.beginSheetModal(for: window)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    static func show(_ title: String, error: Error, in window: NSWindow? = nil) {
        show(title, (error as NSError).localizedDescription, in: window)
    }
}

private typealias Step = PermissionSetup.Step

/// Own the handoff to Settings only while Welcome is open.
final class WelcomeWindowController: NSWindowController, NSWindowDelegate {
    private weak var app: AppDelegate?
    private let icon = PermissionDragIcon()
    private var flow = PermissionSetup(granted: [])
    private var timer: Timer?
    private var showingIcon = false
    private var openedScreen = false
    private var attempt = 0
    private static let resumeKey = "resumeScreenSetupUntil"

    static func shouldResume() -> Bool {
        let defaults = UserDefaults.standard
        defer { defaults.removeObject(forKey: resumeKey) }
        return defaults.double(forKey: resumeKey) > Date().timeIntervalSince1970 && ScreenRecording.isGranted
    }

    init(app: AppDelegate) {
        self.app = app
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 320),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Welcome to Yapshot"
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.moveToActiveSpace)
        super.init(window: window)
        window.delegate = self
        flow = PermissionSetup(granted: grants())
        render()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func grants() -> Set<Step> {
        var result = Set<Step>()
        if ScreenRecording.isGranted { result.insert(.screen) }
        if AXIsProcessTrusted() { result.insert(.accessibility) }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized { result.insert(.microphone) }
        if AVCaptureDevice.authorizationStatus(for: .video) == .authorized { result.insert(.camera) }
        return result
    }

    func present() {
        guard let window else { return }
        flow = PermissionSetup(granted: grants())
        openedScreen = false
        if !window.isVisible { window.center() }
        back()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    private func back() {
        attempt += 1
        flow.cancel()
        UserDefaults.standard.removeObject(forKey: Self.resumeKey)
        icon.dismiss()
        showingIcon = false
        render()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func refresh() {
        let before = flow
        flow.refresh(grants())
        if before.approving != nil && flow.approving == nil {
            back()
            return
        }
        if before != flow { render() }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let settings = front == "com.apple.systempreferences"
        let wasApproving = flow.approving
        flow.focusChanged(settings: settings, authenticating: front == "com.apple.SecurityAgent"
                          || front == "com.apple.LocalAuthentication.UIAgent")
        if wasApproving != flow.approving { attempt += 1; render() }
        if showingIcon && !settings {
            icon.dismiss()
            showingIcon = false
        }
        let show = flow.showDragIcon(settingsVisible: settings)
        guard show && !showingIcon else { return }
        showingIcon = true
        icon.show(beside: window?.screen) { [weak self] in self?.back() }
    }

    private func armResume() {
        UserDefaults.standard.set(Date().timeIntervalSince1970 + 600, forKey: Self.resumeKey)
    }

    private func approve() {
        guard let step = flow.current else { return }
        flow.approve()
        attempt += 1
        let token = attempt
        let media: AVMediaType = step == .camera ? .video : .audio
        if (step == .microphone || step == .camera) && AVCaptureDevice.authorizationStatus(for: media) == .notDetermined {
            AVCaptureDevice.requestAccess(for: media) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.attempt == token else { return }
                    self.flow.refresh(self.grants())
                    self.back()
                }
            }
            return
        }
        let pane: String
        switch step {
        case .screen:
            pane = "ScreenCapture"
            openedScreen = true
            // macOS can quit and reopen Yapshot itself when the switch changes.
            armResume()
        case .accessibility: pane = "Accessibility"
        case .microphone: pane = "Microphone"
        case .camera: pane = "Camera"
        }
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")!
        let cold = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").isEmpty
        guard NSWorkspace.shared.open(url) else { back(); return }
        render()
        if cold {
            // Settings sometimes drops the pane on a cold launch. Never pull it back after a switch.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard self?.attempt == token, self?.flow.approving == step,
                      NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" else { return }
                NSWorkspace.shared.open(url)
            }
        }
    }

    private func render() {
        guard let app else { return }
        let view = WelcomePage(flow: flow, openedScreen: openedScreen, settings: app.settings,
                               records: app.canRecord, login: app.launchAtLogin,
                               approve: { [weak self] in self?.approve() },
                               skip: { [weak self] in self?.flow.skip(); self?.render() },
                               cancel: { [weak self] in self?.back() },
                               relaunch: { [weak self] in self?.armResume(); ScreenRecording.relaunch() },
                               finish: { [weak self, weak app] capture in
                                   self?.close()
                                   if capture { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak app] in app?.capture(.area) } }
                               }, changeLogin: { [weak app] in app?.launchAtLogin = $0 },
                               changePaste: { [weak app] in app?.setChoosePaste($0, prompt: false) },
                               changeShortcut: { [weak app] value in
                                   app?.settings.shortcuts["captureArea"] = value
                                   app?.applySettings()
                               })
        window?.contentView = NSHostingView(rootView: view)
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        attempt += 1
        icon.dismiss()
        UserDefaults.standard.removeObject(forKey: Self.resumeKey)
        UserDefaults.standard.set(true, forKey: "onboarded")
        app?.history.offerSetup()
    }
}

private struct CaptureShortcut: NSViewRepresentable {
    let value: String
    let changed: (String) -> Void
    func makeNSView(context: Context) -> ShortcutRecorder {
        let recorder = ShortcutRecorder(value: value)
        recorder.onChange = changed
        return recorder
    }
    func updateNSView(_ view: ShortcutRecorder, context: Context) {}
}

private struct WelcomePage: View {
    let flow: PermissionSetup
    let openedScreen: Bool
    let settings: ShotateCore.Settings
    let records: Bool
    @State var login: Bool
    let approve, skip, cancel, relaunch: () -> Void
    let finish, changeLogin, changePaste: (Bool) -> Void
    let changeShortcut: (String) -> Void
    @State private var paste: Bool?
    private var step: Step? { flow.current }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(step.map { "Step \($0.rawValue + 1) of \(Step.allCases.count)  ·  \($0 == .screen ? "Required" : "Optional")" } ?? "Setup complete")
                        .font(.callout).foregroundStyle(.secondary)
                    Text(title).font(.title.bold())
                }
            }
            HStack(spacing: 6) {
                ForEach(Step.allCases, id: \.self) { item in
                    Capsule().fill(flow.granted.contains(item) ? Color.green :
                        item == step ? Color(nsColor: Brand.red) : Color.secondary.opacity(0.2)).frame(height: 4)
                }
            }
            if let step {
                Text(detail(step)).fixedSize(horizontal: false, vertical: true).lineSpacing(2)
                if flow.approving != nil {
                    Label(step == .microphone || step == .camera ? "Allow \(title.lowercased()) access in macOS." :
                          "Drag Yapshot into the list if missing, then turn it on.", systemImage: "hand.draw")
                        .foregroundStyle(.secondary)
                } else if step == .screen {
                    Text(openedScreen ? "Still blocked after relaunch? Remove the old entry and drag Yapshot in again."
                         : "In System Settings, drag the Yapshot icon into the list if needed and turn on its switch.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack {
                    Text("Capture an area")
                    Spacer()
                    CaptureShortcut(value: settings.shortcuts["captureArea"] ?? "", changed: changeShortcut)
                        .fixedSize()
                }
                if flow.granted.contains(.accessibility) { pasteToggle }
                Toggle("Open Yapshot when I log in", isOn: Binding(
                    get: { login }, set: { login = $0; changeLogin($0) }))
                Text("Drag to capture. Press Return to copy and close.").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack {
                if step == nil {
                    Button("Try a Capture") { finish(true) }
                    Spacer()
                    Button("Done") { finish(false) }.keyboardShortcut(.defaultAction)
                } else {
                    if flow.approving != nil { Button("Back", action: cancel) }
                    else if step != .screen { Button("Skip", action: skip) }
                    else { Button("Later") { finish(false) } }
                    Spacer()
                    if step == .screen && openedScreen {
                        Button("Relaunch Yapshot", action: relaunch)
                    }
                    Button(flow.approving == nil ? "Approve" : "Open Settings", action: approve)
                        .keyboardShortcut(.defaultAction)
                }
            }.controlSize(.large)
        }
        .padding(24).frame(width: 480, height: 320, alignment: .topLeading)
    }

    private var pasteToggle: some View {
        Toggle("Ask which screenshot to paste with ⌘V", isOn: Binding(
            get: { paste ?? settings.choosePaste }, set: { paste = $0; changePaste($0) }))
    }

    private var title: String {
        switch step {
        case .screen: "Screen Recording"
        case .accessibility: "Accessibility"
        case .microphone: "Microphone"
        case .camera: "Camera"
        case nil: "Ready to capture"
        }
    }

    private func detail(_ step: Step) -> String {
        switch step {
        case .screen:
            var text = records ? "Yapshot sees your screen only during a capture or recording. Files stay on your Mac."
                : "Yapshot sees your screen only during a capture. Screenshots stay on your Mac."
            if records { text += " Video saves click positions, never keys. App recordings include app logs and crash reports." }
            if settings.agentControl {
                text += records ? " Local agents can start captures and recordings without a click."
                    : " Local agents can start captures without a click."
            }
            return text
        case .accessibility:
            return "After you choose a screenshot, Yapshot presses ⌘V in the app you were using. It never reads what you type. Skip this if you only paste the latest capture."
        case .camera:
            return "Copy an iPhone photo or silent video with Continuity Camera. The iPhone camera runs while the preview is open. Choose Take Photo or Record to capture. You can also allow access on first use."
        case .microphone:
            return "Record voice notes and copy them as audio files. Yapshot listens only while you record a note. It never transcribes your voice or adds sound to screen recordings."
        }
    }
}
