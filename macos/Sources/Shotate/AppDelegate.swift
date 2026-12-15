import AppKit
import OSLog
import ServiceManagement
import ShotateCore

private let log = Logger(subsystem: "com.baney.yapshot", category: "config")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var editors: [EditorWindowController] = []
    /// The last other app you were in, to get focus back when the last editor closes.
    private var returnTo: NSRunningApplication?
    private var statusItem: NSStatusItem?
    var phone: PhoneCapture?
    private var hotkeys = Hotkeys()
    private var recordingShortcut = false
    private var settingsWindow: SettingsWindowController?
    private var welcomeWindow: WelcomeWindowController?
    private var voiceNotesWindow: VoiceNotesWindowController?
    /// A capture or record picker is on screen.
    private(set) var capturing = false
    /// Quitting waits for the recording to be saved.
    private var quitAfterRecording = false
    private var configSource: DispatchSourceFileSystemObject?
    /// True while the config file has a JSON error. Yapshot then never writes it, so a typo
    /// can't cost someone their settings.
    private(set) var configBroken = false
    /// Shortcuts that registered (or failed) last time, so a conflict is reported once, not on every change.
    private var lastShortcuts: [String: String] = [:]
    private var lastCommands: [String: String] = [:]
    static let actionTitles = ["captureRedact": "Capture & Redact", "captureArea": "Capture Area", "captureWindow": "Capture Window",
                               "captureScreen": "Capture Full Screen", "recordArea": "Record Area",
                               "recordScreen": "Record Full Screen", "recordApp": "Record App",
                               "voiceNote": "Quick Voice Note", "phonePhoto": "Preview iPhone Photo…",
                               "phoneVideo": "Preview iPhone Video…"]
    var settings = Settings()
    private(set) lazy var updater = Updater { [weak self] in self?.settings ?? Settings() }
    private lazy var pastePicker: PastePicker = {
        let p = PastePicker(hotkeys: hotkeys) { [weak self] in self?.settings.choosePaste ?? false }
        p.setEnabled = { [weak self] on in self?.setChoosePaste(on, prompt: false) }
        return p
    }()

    lazy var history = ClipboardHistory()
    private var agent: AgentControl?
    /// The recording in progress was started by `yapshot record`: its result goes to the agent,
    /// not the clipboard.
    private(set) var recordingByAgent = false

    func applicationDidFinishLaunching(_ n: Notification) {
        agent = AgentControl(app: self)
        returnTo = NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == getpid() ? nil : $0 }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != getpid() else { return }
            MainActor.assumeIsolated { self?.returnTo = app }
        }
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
        NSApp.mainMenu = MainMenu.build(target: self)
        // While a shortcut is being recorded, global shortcuts step aside so the keys reach the recorder.
        ShortcutRecorder.onRecordingChange = { [weak self] recording in
            self?.recordingShortcut = recording
            if recording { self?.hotkeys.removeAll() } else { self?.applySettings(save: false) }
        }
        // Quality and stereo picked in the Voice Notes window are saved in the config file.
        VoiceRecorder.shared.onSettingsChange = { [weak self] in
            guard let self else { return }
            self.settings.voiceQuality = VoiceRecorder.shared.quality
            self.settings.voiceStereo = VoiceRecorder.shared.stereo
            self.applySettings()
        }
        VoiceRecorder.shared.newFileURL = { [weak self] quality in
            var s = self?.settings ?? Settings()
            s.voiceQuality = quality
            return s.newVoiceNoteURL()
        }
        Settings.adoptLegacyDefaults()
        Settings.adoptLegacyConfig()
        moveLoginItem()
        settings = loadConfig() ?? settings
        settings.normalize()
        applySettings(save: !FileManager.default.fileExists(atPath: Settings.configURL.path))
        watchConfig()
        updater.onChange = { [weak self] in self?.settingsWindow?.reload() }
        pastePicker.update()
        updater.start()
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--open"), i + 1 < args.count { open(URL(fileURLWithPath: args[i + 1])) }
        if args.contains("--capture") { capture(.area) }
        if PermissionSetup.shouldPresent(onboarded: UserDefaults.standard.bool(forKey: "onboarded"),
                                         arguments: args, resumedGrant: WelcomeWindowController.shouldResume()) {
            showWelcome()
        } else { history.offerSetup() }
    }

    /// ⌘Q, logout and restarts: save what is open before quitting. A recording is stopped and its
    /// file finished first; cut off, the video wouldn't play.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if editors.contains(where: { $0.isReviewing }) {
            let alert = NSAlert()
            alert.messageText = "Discard unsaved captures and quit?"
            alert.informativeText = "Captures waiting for redaction won't be saved or copied."
            alert.addButton(withTitle: "Keep Editing")
            alert.addButton(withTitle: "Discard and Quit")
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        editors.forEach { $0.saveEdits() }
        // Recording, or stopped but still writing its stills and note: finish first.
        guard phone != nil || isRecording || Recording.isSaving else { return .terminateNow }
        quitAfterRecording = true
        DispatchQueue.main.async {
            self.phone?.stop()
            self.stopRecording()
        }
        return .terminateLater
    }

    private func finishQuitIfReady() {
        if phone == nil && !isRecording && !Recording.isSaving {
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    /// A voice note is cut off at quit: finish its file so it plays, and dismiss any open overlays.
    func applicationWillTerminate(_ notification: Notification) {
        _ = Picker.cancelCurrent(reason: .systemEvent)
        QuickVoiceNote.shared.dismiss()
        Teleprompter.shared.close()
        pastePicker.dismiss()
        VoiceRecorder.shared.stop()
        history.finish()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    /// Finder "Open With › Yapshot" and dropping images on the app icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        urls.filter(\.isFileURL).forEach(open)
    }

    /// yapshot://capture, yapshot://capture/window, yapshot://capture/screen, yapshot://record (pick an
    /// area and record it, or stop the recording), yapshot://record/screen, yapshot://record/app,
    /// yapshot://record/stop, yapshot://open?path=/x.png,
    /// yapshot://settings, yapshot://config (open the config file), yapshot://reload, yapshot://welcome,
    /// yapshot://update (check for updates now). The old shotate:// and snapmark:// links work the same.
    @objc func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URLComponents(string: s) else { return }
        switch (url.host ?? "") + url.path {
        case "capture", "capture/area": capture(.area)
        case "capture/window": capture(.window)
        case "capture/screen": capture(.screen)
        case "record", "record/area": toggleRecording(.area)
        case "record/screen":
            // Any web page can open these links, and this one would start recording with no picker:
            // ask first. (Area and app recording wait for a drag or a click.)
            if isRecording || !canRecord || confirmLinkRecording() { toggleRecording(.screen) }
        case "record/app": toggleRecording(.app)
        case "record/stop": stopRecording()
        case "open":
            if let p = url.queryItems?.first(where: { $0.name == "path" })?.value {
                open(URL(fileURLWithPath: (p as NSString).expandingTildeInPath))
            }
        case "settings": showSettings()
        case "welcome", "permissions": showWelcome()
        case "config": openConfig()
        case "reload": reloadConfig()
        case "relaunch": ScreenRecording.relaunch()
        case "update", "check-for-updates":
            // Any web page can open these links, so they never install anything, and with update
            // checks off they only open Settings.
            settings.checkForUpdates ? checkForUpdates() : showSettings()
        case "update-failed":
            let token = url.queryItems?.first { $0.name == "token" }?.value
            guard updater.state == .installing else { break }
            updater.installFailed(token: token)
            if case .failed = updater.state { showUpdateResult() }
        default: break
        }
    }

    // MARK: Config file

    /// The config file, or settings migrated from before it existed. A broken file is reported and
    /// left alone, never overwritten, so a typo can't wipe someone's settings.
    private static let recorderRestoreKey = "recorderShortcutRestoreDone"

    private func loadConfig() -> Settings? {
        let url = Settings.configURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            configBroken = false
            return Settings.migrated(from: .standard)
        }
        do {
            // The one-time shortcut restore from 0.14.0 (recordArea -> ⇧⌘R, voiceNote -> ⇧⌘M)
            // runs on the first load after upgrading only.
            let pending = !UserDefaults.standard.bool(forKey: Self.recorderRestoreKey)
            let (s, migrated) = try Settings.loadReporting(from: url, migrate: pending)
            configBroken = false
            if pending {
                do {
                    if migrated { try s.writeVoiceNoteShortcuts(to: url) }
                    UserDefaults.standard.set(true, forKey: Self.recorderRestoreKey)
                } catch {
                    Alerts.show("Yapshot couldn't update its config file",
                                "It updated the default recording and voice note shortcuts but couldn't write that to "
                                + "\((url.path as NSString).abbreviatingWithTildeInPath): \(error.localizedDescription)")
                }
            }
            return s
        } catch {
            configBroken = true
            Alerts.show("Yapshot couldn't read its config file",
                        "\((url.path as NSString).abbreviatingWithTildeInPath): \(error.localizedDescription)\n\n"
                        + "Yapshot keeps its current settings and won't change the file until it is fixed.")
            return nil
        }
    }

    /// Reloads when the file changes, whoever changed it: a text editor, an agent, `yapshot://reload`.
    /// A kernel file event wakes Yapshot even while macOS naps it (a timer would stall). Editors that
    /// save by replacing the file end the watch, so it re-arms on the new file.
    private func watchConfig() {
        configSource?.cancel()
        configSource = nil
        let fd = Darwin.open(Settings.configURL.path, O_EVTONLY)
        guard fd >= 0 else {
            // No file yet (or it was deleted): look again shortly, and load it once it's back.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                let back = FileManager.default.fileExists(atPath: Settings.configURL.path)
                self.watchConfig()
                if back { self.reloadConfig() }
            }
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .attrib], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            let replaced = !(source?.data ?? []).isDisjoint(with: [.delete, .rename])
            // Let the writer finish before reading.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self?.reloadConfig()
                if replaced { self?.watchConfig() }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        configSource = source
    }

    @objc func reloadConfig() {
        guard FileManager.default.fileExists(atPath: Settings.configURL.path) else {
            // Deleted (for example to get past a broken file): write the current settings back out.
            configBroken = false
            applySettings()
            return
        }
        guard var fresh = loadConfig() else { return }
        fresh.normalize()
        guard fresh != settings else { return }
        settings = fresh
        log.notice("Reloaded \(Settings.configURL.path, privacy: .public)")
        applySettings(save: false)
        settingsWindow?.reload()
    }

    @objc func openConfig() {
        if !FileManager.default.fileExists(atPath: Settings.configURL.path) { try? settings.save() }
        // TextEdit, so it opens as text even where .json belongs to an app that can't edit it.
        NSWorkspace.shared.open([Settings.configURL], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    /// "Choose which screenshot to paste", from Settings or setup. Pasting the chosen one types ⌘V
    /// for you, which needs Accessibility, so turning it on asks for that.
    /// `prompt` is false from the chooser's own switch: a system prompt would take focus and close it.
    func setChoosePaste(_ on: Bool, prompt: Bool = true) {
        settings.choosePaste = on
        applySettings()
        pastePicker.update()
        if on, prompt, !AXIsProcessTrusted() {
            AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        }
    }

    /// Applies settings to the running app; with `save`, also writes the config file.
    func applySettings(save: Bool = true) {
        defer {
            updater.settingsChanged()
            for e in editors { e.settings = settings }
            VoiceStore.shared.setFolder(settings.voiceFolder)
            VoiceRecorder.shared.adopt(quality: settings.voiceQuality, stereo: settings.voiceStereo)
            QuickVoiceNote.shared.shortcut = settings.shortcut("voiceNote")?.displayString
        }
        if save, configBroken {
            Alerts.show("Fix the config file first",
                        "\((Settings.configURL.path as NSString).abbreviatingWithTildeInPath) has an error, so Yapshot "
                        + "won't overwrite it. Fix or delete the file; your change applies to this session only.")
        } else if save {
            settings.normalize()
            do { try settings.save() } catch {
                Alerts.show("Yapshot couldn't save its settings", error: error)
            }
        }
        bindShortcuts()
        if settings.showMenuBarIcon { installStatusItem() } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func bindShortcuts() {
        hotkeys.removeAll()
        guard !recordingShortcut else { return }
        let reviewing = editors.contains { $0.isReviewing }
        let actions: [String: () -> Void] = [
            "captureRedact": { [weak self] in self?.captureRedact() },
            "captureArea": { [weak self] in self?.capture(.area) },
            "captureWindow": { [weak self] in self?.capture(.window) },
            "captureScreen": { [weak self] in self?.capture(.screen) },
            "recordArea": { [weak self] in self?.toggleRecording(.area) },
            "recordScreen": { [weak self] in self?.toggleRecording(.screen) },
            "recordApp": { [weak self] in self?.toggleRecording(.app) },
            // Independent of screen recording: both can run at once.
            "voiceNote": { QuickVoiceNote.shared.toggle() },
            "phonePhoto": { [weak self] in self?.phonePhoto() },
            "phoneVideo": { [weak self] in self?.startPhoneVideo() },
        ]
        var taken: [String] = [], clashes: [String] = []
        // Another app's shortcut is reported once, not at every launch: the person may never have
        // chosen those keys (a new default), and the alert would only nag.
        var reported = Set(UserDefaults.standard.stringArray(forKey: "reportedTakenShortcuts") ?? [])
        func report(_ id: String, _ s: Shortcut) {
            if reported.insert(id).inserted { taken.append(s.displayString) }
        }
        // Which Yapshot action or command already has each shortcut, to name it when two share one.
        var mine: [Shortcut: String] = [:]
        for name in Settings.actions {
            guard let keys = settings.shortcuts[name], let s = Shortcut(keys), let action = actions[name] else { continue }
            guard RedactionReview.allowsGlobal(s, reviewing: reviewing) else { continue }
            // Recording shortcuts stay free for other apps where Yapshot can't record.
            if Settings.recordActions.contains(name), !canRecord { continue }
            let changed = lastShortcuts[name] != keys
            if let other = mine[s] {
                if changed { clashes.append("\(s.displayString) is set for both \(other) and \(Self.actionTitles[name] ?? name)") }
            } else if hotkeys.register(s, action) {
                mine[s] = Self.actionTitles[name] ?? name
            } else {
                // Even a failed registration must not let quick capture take the review keys.
                if name == "captureRedact" { mine[s] = Self.actionTitles[name] }
                if changed { report("\(name)=\(keys)", s) }
            }
        }
        lastShortcuts = settings.shortcuts
        for (keys, command) in settings.commandHotkeys.sorted(by: { $0.key < $1.key }) {
            guard let s = Shortcut(keys) else { NSLog("Yapshot: bad shortcut %@", keys); continue }
            guard RedactionReview.allowsGlobal(s, reviewing: reviewing) else { continue }
            let changed = lastCommands[keys] != command
            if let other = mine[s] {
                if changed { clashes.append("\(s.displayString) is set for both \(other) and the command “\(command)”") }
            } else if hotkeys.register(s, { Self.run(command) }) {
                mine[s] = "the command “\(command)”"
            } else if changed {
                report("command:\(keys)=\(command)", s)
            }
        }
        lastCommands = settings.commandHotkeys
        UserDefaults.standard.set(reported.sorted(), forKey: "reportedTakenShortcuts")
        if !taken.isEmpty {
            Alerts.show("\(taken.joined(separator: ", ")) \(taken.count == 1 ? "is" : "are") already in use",
                        "Another app owns that shortcut. Pick a different one in Yapshot Settings.")
        }
        if !clashes.isEmpty {
            Alerts.show("Two Yapshot shortcuts use the same keys",
                        clashes.joined(separator: ".\n") + ". Only the first works. Change one in Yapshot Settings.")
        }
    }

    /// Runs a user-configured command through the login shell, so PATH matches a terminal.
    static func run(_ command: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        p.arguments = ["-lc", command]
        try? p.run()
    }

    // MARK: Capture and open

    func capture(_ mode: CaptureMode, redactFirst: Bool = false) {
        // Pressing a capture shortcut while the fullscreen picker is up cancels and closes it.
        if Picker.cancelCurrent(reason: .hotkey) { return }
        guard !capturing else { return }
        // The picker would cover the screen being recorded, and be in the video.
        if isRecording, mode != .screen { return NSSound.beep() }
        guard ScreenRecording.isGranted else { showWelcome(); return }
        capturing = true
        if redactFirst {
            // The ordinary route can fall back to a file-backed capture.
            guard #available(macOS 14, *) else {
                capturing = false
                return Alerts.show("Capture & Redact requires macOS 14 or later", "Nothing was captured.")
            }
            return NativeCapture.run(.area) { [weak self] result in
                guard let self else { return }
                self.capturing = false
                switch result {
                case .cancelled: break
                case .failed: Alerts.show("Capture failed", "Nothing saved or copied. Try Capture & Redact again.")
                case let .image(image, dpi):
                    self.edit(Document(image: image, dpi: dpi), fileURL: self.settings.saveFolder,
                              ownsFile: false, review: true)
                }
            }
        }
        Capture.run(mode) { [weak self] shot in
            guard let self else { return }
            self.capturing = false
            guard let shot else { return }  // cancelled with Esc
            defer { try? FileManager.default.removeItem(at: shot.file) }  // gone already once moved
            let url = self.settings.newCaptureURL()
            do { try Output.place(shot.file, at: url) } catch {
                Alerts.show("Yapshot couldn't save the capture to \(url.deletingLastPathComponent().path)",
                            error: error)
                return
            }
            if self.settings.copyOnCapture, !Output.copy(png: shot.png, fileURL: url) {
                Alerts.show("Yapshot couldn't copy the capture", "It is saved at \(url.path).")
            }
            self.edit(shot.doc, fileURL: url, ownsFile: true, capturePNG: shot.png)
        }
    }

    // MARK: Record

    enum RecordKind { case area, screen, app }

    var isRecording: Bool { Recording.isActive }

    /// macOS 15 and a build with recording in it.
    var canRecord: Bool {
        if #available(macOS 14.0, *) { return Recording.isSupported }
        return false
    }

    /// A record shortcut: start recording; pressed again (any record shortcut), stop and save.
    /// Pressing a record shortcut while the picker overlay is open dismisses the picker.
    /// Area: drag over part of the screen. Full screen: the screen with the pointer. App: click one of
    /// its windows; its log is saved too, and copied instead of the video.
    func toggleRecording(_ kind: RecordKind) {
        if isRecording { return stopRecording() }
        if Picker.cancelCurrent(reason: .hotkey) { return }
        guard !capturing else { return }
        // The last recording is still writing its note: a pick now would only be refused after it.
        guard !Recording.isSaving else { return NSSound.beep() }
        guard #available(macOS 14.0, *), canRecord else {
            return Alerts.show("Recording needs macOS 15 or later", "Screenshots work as before on this Mac. "
                               + "On macOS 15, updating Yapshot with Xcode 16 or later installed turns recording on.")
        }
        guard ScreenRecording.isGranted else { showWelcome(); return }
        if kind == .screen {
            let mouse = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
            else { return }
            startRecording(.screen(screen))
            return
        }
        capturing = true
        NativeCapture.pickToRecord(app: kind == .app) { [weak self] pick in
            guard let self else { return }
            self.capturing = false
            switch pick {
            case .cancelled: break
            case .failed: Alerts.show("Yapshot couldn't start recording", "macOS didn't let it see the screen. Try again.")
            case let .chosen(target): self.startRecording(target)
            }
        }
    }

    private func confirmLinkRecording() -> Bool {
        let a = NSAlert()
        a.messageText = "Record your whole screen?"
        a.informativeText = "A link asked Yapshot to start recording the screen. Only allow it if you opened that link."
        a.addButton(withTitle: "Record")
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Returns false when a recording is already running (the picker can finish after an agent
    /// started one): starting another would orphan it.
    @discardableResult
    func startRecording(_ target: RecordTarget, to file: URL? = nil, byAgent: Bool = false) -> Bool {
        guard !quitAfterRecording else { return false }
        guard !isRecording, !Recording.isSaving else {
            if !byAgent {
                Alerts.show(isRecording ? "Yapshot is already recording" : "Yapshot is still saving the last recording",
                            isRecording ? "Stop that recording first." : "Try again in a moment.")
            }
            return false
        }
        recordingByAgent = byAgent
        Recording.start(target, to: file ?? settings.newRecordingURL(), appLogs: settings.appLogs) { [weak self] saved, error in
            self?.recordingFinished(saved, error: error, byAgent: byAgent)
        }
        updateStatusIcon()
        return true
    }

    @objc func stopRecording() {
        _ = Picker.cancelCurrent(reason: .hotkey)
        Recording.stop()
    }

    /// Saved: copy it like a capture, and nothing more (no Finder window; Donovan asked for none). An
    /// app recording (⇧⌘D) copies its debug note: it pastes as text into a chat, an issue or a coding
    /// agent, and names the video, stills and logs beside it. Otherwise the video, as a file. A
    /// recording an agent started leaves the clipboard alone and answers the agent instead.
    private func recordingFinished(_ saved: SavedRecording?, error: Error?, byAgent: Bool) {
        updateStatusIcon()
        recordingByAgent = false
        agent?.recordingFinished(saved, error: error, byAgent: byAgent)
        var copied = RecordingAlert.Copied.nothing
        if settings.copyOnCapture, let saved, !byAgent {
            NSPasteboard.general.clearContents()
            if let text = saved.debugText {
                NSPasteboard.general.setString(text, forType: .string)
                copied = .note
            } else {
                NSPasteboard.general.writeObjects([saved.video as NSURL])
                copied = .video
            }
        }
        if quitAfterRecording { return finishQuitIfReady() }
        if byAgent { return }
        if let alert = RecordingAlert.message(place: saved.map { ($0.folder ?? $0.video).path },
                                                        partial: saved?.partial ?? false, hasFolder: saved?.folder != nil,
                                                        copied: copied, error: error?.localizedDescription,
                                                        logError: saved?.logError) {
            Alerts.show(alert.title, alert.detail)
        }
    }

    func open(_ url: URL) {
        guard let doc = Renderer.loadDocument(at: url) else {
            Alerts.show("Yapshot can't open \(url.lastPathComponent)", "It isn't an image Yapshot can read.")
            return
        }
        edit(doc, fileURL: url, ownsFile: false)
    }

    /// Yapshot lives in the menu bar only: no Dock icon, even while an editor is open. The editor
    /// window activates the app to take keyboard focus, and the hidden main menu still routes ⌘V,
    /// ⌘A and friends to text labels.
    private func edit(_ doc: Document, fileURL: URL, ownsFile: Bool, capturePNG: Data? = nil, review: Bool = false) {
        let editor = EditorWindowController(document: doc, fileURL: fileURL, ownsFile: ownsFile, capturePNG: capturePNG,
                                            settings: settings, review: review)
        editor.onClose = { [weak self] e in
            self?.editors.removeAll { $0 === e }
            if review { self?.bindShortcuts() }
            // Let the window finish closing before checking what else is still open.
            DispatchQueue.main.async { self?.returnFocusIfDone() }
        }
        editors.append(editor)
        if review { bindShortcuts() }
        editor.present()
    }

    /// Yapshot has no Dock icon, so once the last editor closes nothing of it is left to use, yet
    /// it stays the active app and keys go nowhere. Hand focus back to the app you came from.
    private func returnFocusIfDone() {
        guard editors.isEmpty else { return }
        let app = returnTo
        guard NSApp.isActive, !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) })
        else { return }
        if let app, !app.isTerminated { app.activate() } else { NSApp.hide(nil) }
    }

    @objc func openImagePanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.directoryURL = settings.saveFolder
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    // MARK: Menu bar

    /// The app icon's mark, crop corners around a marker loop, as a template image so macOS tints it
    /// for light and dark menu bars.
    static let menuBarIcon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let box = r.insetBy(dx: 1.5, dy: 2.5), arm: CGFloat = 4.5
            ctx.setStrokeColor(.black)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setLineWidth(1.6)
            for (x, y, dx, dy) in [(box.minX, box.minY, 1.0, 1.0), (box.maxX, box.minY, -1.0, 1.0),
                                   (box.minX, box.maxY, 1.0, -1.0), (box.maxX, box.maxY, -1.0, -1.0)] {
                ctx.move(to: CGPoint(x: x + dx * arm, y: y)); ctx.addLine(to: CGPoint(x: x, y: y))
                ctx.addLine(to: CGPoint(x: x, y: y + dy * arm))
            }
            ctx.strokePath()
            // A little more than one turn, growing, like the icon's loop.
            ctx.setLineWidth(1.9)
            let c = CGPoint(x: r.midX, y: r.midY), start = CGFloat.pi * 0.7, sweep = CGFloat.pi * 2.18
            for i in 0...60 {
                let t = CGFloat(i) / 60, a = start - sweep * t, grow = 0.86 + 0.24 * t
                let x = cos(a) * 4.6 * grow, y = sin(a) * 3.1 * grow
                let p = CGPoint(x: c.x + x * cos(0.28) - y * sin(0.28), y: c.y + x * sin(0.28) + y * cos(0.28))
                i == 0 ? ctx.move(to: p) : ctx.addLine(to: p)
            }
            ctx.strokePath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Yapshot"
        return image
    }()

    private func installStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        updateStatusIcon()
    }

    /// A stop button while recording, so the menu bar says how to end it.
    private func updateStatusIcon() {
        statusItem?.button?.image = isRecording
            ? NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "Yapshot is recording")
            : Self.menuBarIcon
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if !ScreenRecording.isGranted {
            let fix = NSMenuItem(title: "Allow Screen Recording…", action: #selector(showWelcome), keyEquivalent: "")
            fix.target = self
            fix.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
            menu.addItem(fix)
            menu.addItem(.separator())
        }
        if isRecording {
            let stop = NSMenuItem(title: "Stop Recording", action: #selector(stopRecording), keyEquivalent: "")
            stop.target = self
            stop.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: nil)
            stop.toolTip = "Or press any record shortcut again"
            menu.addItem(stop)
            menu.addItem(.separator())
        }
        if VoiceRecorder.shared.isRecording || QuickVoiceNote.shared.isVisible {
            let stop = NSMenuItem(title: VoiceRecorder.shared.isRecording ? "Stop Voice Note" : "Dismiss Voice Note Badge",
                                  action: #selector(stopVoiceNote), keyEquivalent: "")
            stop.target = self
            stop.image = NSImage(systemSymbolName: "mic.circle.fill", accessibilityDescription: nil)
            stop.toolTip = "Stops the voice note and copies the audio file to the clipboard"
            menu.addItem(stop)
            menu.addItem(.separator())
        }
        if let offer = updater.available {
            let update = NSMenuItem(title: Updater.menuTitle(offer), action: #selector(installUpdate), keyEquivalent: "")
            update.target = self
            update.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)
            menu.addItem(update)
            menu.addItem(.separator())
        }
        func item(_ title: String, _ action: Selector, shortcut name: String) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            if let s = settings.shortcut(name), s.key.count == 1,
               name == "captureRedact" || s != settings.shortcut("captureRedact") {
                // Shown, not bound: the global hotkey does the work.
                i.keyEquivalent = s.key
                i.keyEquivalentModifierMask = s.modifierFlags
            }
            return i
        }
        let video = item("Preview iPhone Video…", #selector(startPhoneVideo), shortcut: "phoneVideo")
        if let phone, phone.isRecording {
            video.title = "Stop iPhone Video"
            video.keyEquivalent = ""
            video.action = #selector(stopPhoneVideo(_:))
            video.representedObject = phone
        }
        // While recording, Stop Recording at the top replaces the record items.
        let record = canRecord && !isRecording
            ? [.separator(), item("Record Area", #selector(recordArea), shortcut: "recordArea"),
               item("Record Full Screen", #selector(recordScreen), shortcut: "recordScreen"),
               item("Record App and Its Log…", #selector(recordApp), shortcut: "recordApp")]
            : [NSMenuItem]()
        for i in [item("Capture Area", #selector(captureArea), shortcut: "captureArea"),
                  item("Capture & Redact", #selector(captureRedact), shortcut: "captureRedact"),
                  item("Capture Window", #selector(captureWindow), shortcut: "captureWindow"),
                  item("Capture Full Screen", #selector(captureScreen), shortcut: "captureScreen")]
                  + record + [
                  .separator(),
                  item("Preview iPhone Photo…", #selector(phonePhoto), shortcut: "phonePhoto"), video,
                  .separator(),
                  NSMenuItem(title: "Voice Notes…", action: #selector(showVoiceNotes), keyEquivalent: ""),
                  scriptsItem(),
                  .separator(),
                  NSMenuItem(title: "Open Image…", action: #selector(openImagePanel), keyEquivalent: ""),
                  NSMenuItem(title: "Open Screenshots Folder", action: #selector(openFolder), keyEquivalent: ""),
                  .separator(),
                  history.menuItem(),
                  choosePasteItem(),
                  agentControlItem(),
                  // Settings, then the app itself, then Quit on its own, as menu bar apps group them.
                  .separator(),
                  NSMenuItem(title: "Change Shortcuts…", action: #selector(changeShortcuts), keyEquivalent: ""),
                  NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ","),
                  NSMenuItem(title: "Edit Config File…", action: #selector(openConfig), keyEquivalent: ""),
                  .separator(),
                  NSMenuItem(title: "About Yapshot", action: #selector(showAbout), keyEquivalent: ""),
                  NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: ""),
                  .separator(),
                  NSMenuItem(title: "Quit Yapshot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")] {
            if i.action != #selector(NSApplication.terminate(_:)) { i.target = self }
            menu.addItem(i)
        }
    }

    /// Scripts agents sent (or you saved), newest first: one opens the teleprompter.
    private func scriptsItem() -> NSMenuItem {
        let menu = NSMenu()
        let scripts = Scripts.list(in: settings.voiceFolder)
        for s in scripts.prefix(20) {
            let i = NSMenuItem(title: s.name, action: #selector(openScript(_:)), keyEquivalent: "")
            i.representedObject = s.url
            i.target = self
            menu.addItem(i)
        }
        if scripts.isEmpty {
            let none = NSMenuItem(title: "No Scripts Yet", action: nil, keyEquivalent: "")
            none.toolTip = "An AI agent connected over MCP can send you one (send_script)."
            menu.addItem(none)
        }
        menu.addItem(.separator())
        let folder = NSMenuItem(title: "Show Scripts Folder", action: #selector(openScriptsFolder), keyEquivalent: "")
        folder.target = self
        menu.addItem(folder)
        let i = NSMenuItem(title: "Scripts", action: nil, keyEquivalent: "")
        i.submenu = menu
        return i
    }

    @objc private func openScript(_ sender: NSMenuItem) {
        if let u = sender.representedObject as? URL { Teleprompter.shared.show(u) }
    }

    @objc private func openScriptsFolder() {
        let dir = Scripts.folder(in: settings.voiceFolder)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    /// A checkmark to turn "⌘V asks which screenshot" on and off without opening Settings.
    private func choosePasteItem() -> NSMenuItem {
        let i = NSMenuItem(title: "Ask Which Screenshot to Paste", action: #selector(toggleChoosePaste), keyEquivalent: "")
        i.state = settings.choosePaste ? .on : .off
        i.toolTip = "When you take screenshots within 3 seconds of each other, ⌘V lets you choose which one to paste."
        return i
    }

    @objc private func toggleChoosePaste() { setChoosePaste(!settings.choosePaste) }

    /// Lets the `yapshot` command and coding agents capture and record without a click.
    private func agentControlItem() -> NSMenuItem {
        let i = NSMenuItem(title: "Let Agents Control Yapshot", action: #selector(toggleAgentControl), keyEquivalent: "")
        i.state = settings.agentControl ? .on : .off
        i.toolTip = "Programs you run on this Mac (the yapshot command, coding agents) can take screenshots"
            + (canRecord ? " and start and stop recordings without a click. The recording bar still shows." : " without a click.")
        return i
    }

    @objc private func toggleAgentControl() {
        settings.agentControl.toggle()
        applySettings()
    }

    @objc func captureRedact() { capture(.area, redactFirst: true) }
    @objc func captureArea() { capture(.area) }
    @objc func captureWindow() { capture(.window) }
    @objc func captureScreen() { capture(.screen) }
    @objc private func phonePhoto() { startPhone(video: false) }
    @objc private func startPhoneVideo() { startPhone(video: true) }
    @objc func stopPhoneVideo(_ sender: NSMenuItem) { (sender.representedObject as? PhoneCapture)?.stop() }
    var canInvite: Bool {
        settings.agentControl && !quitAfterRecording && !capturing && phone == nil && !isRecording
            && !Recording.isSaving && !VoiceRecorder.shared.isRecording && !QuickVoiceNote.shared.isVisible
    }

    func startPhone(video: Bool) {
        guard !quitAfterRecording else { return }
        if let phone { return phone.present() }
        let capture = PhoneCapture(video: video) { [weak self] message in
            self?.phone = nil
            self?.pastePicker.update()
            if let message { Alerts.show("iPhone capture failed", message) }
            if self?.quitAfterRecording == true { self?.finishQuitIfReady() }
        }
        phone = capture
        capture.start(settings: settings)
    }

    @objc func recordArea() { toggleRecording(.area) }
    @objc func recordScreen() { toggleRecording(.screen) }
    @objc func recordApp() { toggleRecording(.app) }
    @objc func openFolder() {
        try? FileManager.default.createDirectory(at: settings.saveFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(settings.saveFolder)
    }

    @objc func showAbout() { Credits.showAbout() }

    @objc func stopVoiceNote() { QuickVoiceNote.shared.finish() }

    @objc func showVoiceNotes() {
        if voiceNotesWindow == nil {
            let w = VoiceNotesWindowController()
            w.onClose = { [weak self] in DispatchQueue.main.async { self?.returnFocusIfDone() } }
            voiceNotesWindow = w
        }
        voiceNotesWindow?.present()
    }

    // MARK: Updates

    /// Checks now and says what it found, with the choice to install.
    @objc func checkForUpdates() {
        updater.check(manual: true) { [weak self] _ in self?.showUpdateResult() }
    }

    @objc func installUpdate() {
        guard let offer = updater.available else { return checkForUpdates() }
        confirmInstall(offer)
    }

    func showUpdateResult() {
        NSApp.activate(ignoringOtherApps: true)
        switch updater.state {
        case let .available(offer):
            confirmInstall(offer)
        case let .failed(why):
            Alerts.show("Yapshot couldn't update", why)
        case .installing:
            Alerts.show("Yapshot is updating", "The update is building and Yapshot restarts by itself when it's done.")
        case .idle, .checking:
            break
        case .upToDate:
            let a = NSAlert()
            a.messageText = "Yapshot is up to date"
            a.informativeText = "You have Yapshot \(updater.build.version) on the \(updater.channel) channel. "
                + "Change channels in Settings."
            a.runModal()
        }
    }

    private func confirmInstall(_ offer: Updates.Offer) {
        let m = offer.manifest
        let a = NSAlert()
        a.icon = NSApp.applicationIconImage
        switch offer {
        case .update:
            a.messageText = "\(Updater.name(of: m)) is available"
            a.informativeText = "You have \(updater.build.version). Yapshot builds the update on this Mac, "
                + "which takes a minute or two, then restarts. Your settings and permission stay as they are."
        case .switchToStable:
            a.messageText = "Switch to \(Updater.name(of: m))?"
            a.informativeText = "You're on a nightly build. This installs the newest stable release, "
                + "which may be a little older. Your settings and permission stay as they are."
        }
        a.addButton(withTitle: "Install Update")
        a.addButton(withTitle: "Later")
        a.addButton(withTitle: "What's New")
        switch a.runModal() {
        case .alertFirstButtonReturn: updater.install(offer)
        case .alertThirdButtonReturn: NSWorkspace.shared.open(m.notes)
        default: break
        }
    }

    @objc func showWelcome() {
        if welcomeWindow == nil { welcomeWindow = WelcomeWindowController(app: self) }
        welcomeWindow?.present()
    }

    @objc func changeShortcuts() {
        if settingsWindow == nil { settingsWindow = SettingsWindowController(app: self) }
        settingsWindow?.present(shortcuts: true)
    }

    @objc func showSettings() {
        if settingsWindow == nil { settingsWindow = SettingsWindowController(app: self) }
        settingsWindow?.present()
    }

    // MARK: Launch at login

    /// Open at login may still reference an older app. Registering again once points it at
    /// Yapshot.app; macOS keeps the old path otherwise, and the item stops working once that app is gone.
    /// The wish is saved before unregistering, so a failed register is tried again on the next launch.
    private func moveLoginItem() {
        let key = "loginItemMovedToYapshot", wanted = "loginItemMoveWanted"
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: key) else { return }
        guard launchAtLogin || defaults.bool(forKey: wanted) else { return defaults.set(true, forKey: key) }
        defaults.set(true, forKey: wanted)
        do {
            try? SMAppService.mainApp.unregister()
            try SMAppService.mainApp.register()
            defaults.set(true, forKey: key)
            defaults.removeObject(forKey: wanted)
        } catch {
            NSLog("Yapshot: moving the login item: %@", error.localizedDescription)
        }
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("Yapshot: launch at login: %@", error.localizedDescription)
            }
        }
    }
}
