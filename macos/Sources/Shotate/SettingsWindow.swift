import AppKit
import ShotateCore

/// Yapshot Settings: a standard macOS settings window with a toolbar of panes. Every control
/// applies at once and writes ~/.config/yapshot/config.json; edits to that file (by hand or by
/// an agent) show up here as soon as Yapshot reloads it.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private weak var app: AppDelegate?
    private let panes: [SettingsPane]

    init(app: AppDelegate) {
        self.app = app
        panes = [GeneralPane(app: app), ShortcutsPane(app: app), CommandsPane(app: app), VoiceNotesPane(app: app),
                 AdvancedPane(app: app)]
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.canPropagateSelectedChildViewControllerTitle = false
        for pane in panes {
            let item = NSTabViewItem(viewController: pane)
            item.label = pane.title ?? ""
            item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.title = "Yapshot Settings"
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.moveToActiveSpace)  // open on the Space the user is looking at
        super.init(window: window)
        window.delegate = self
    }
    required init?(coder: NSCoder) { fatalError() }

    func present(shortcuts: Bool = false) {
        if shortcuts, let tabs = window?.contentViewController as? NSTabViewController,
           let index = panes.firstIndex(where: { $0 is ShortcutsPane }) {
            tabs.selectedTabViewItemIndex = index
        }
        reload()
        NSApp.activate(ignoringOtherApps: true)
        if window?.isVisible != true { window?.center() }
        window?.makeKeyAndOrderFront(nil)
    }

    // Refresh permission status when the user returns from System Settings.
    func windowDidBecomeKey(_ notification: Notification) {
        for case let general as GeneralPane in panes { general.reload() }
    }

    /// Shows the app's current settings, e.g. after the config file changed on disk.
    func reload() { panes.forEach { $0.reload() } }
}

// MARK: - Building blocks

class SettingsPane: NSViewController {
    weak var app: AppDelegate?
    let symbol: String
    private let width: CGFloat = 540

    init(app: AppDelegate, title: String, symbol: String) {
        self.app = app
        self.symbol = symbol
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let stack = NSStackView(views: build())
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 28, bottom: 22, right: 28)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: width),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        for v in stack.arrangedSubviews where v is NSBox || (v as? NSTextField)?.maximumNumberOfLines == 0 {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -56).isActive = true
        }
        view = root
        reload()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        preferredContentSize = view.fittingSize
    }

    func build() -> [NSView] { [] }
    func reload() {}

    /// Applies a change and writes the config file.
    func apply(_ change: (inout Settings) -> Void) {
        guard let app else { return }
        change(&app.settings)
        app.applySettings()
    }

    // Small factories so every pane looks the same.
    func label(_ s: String) -> NSTextField { NSTextField(labelWithString: s) }
    func heading(_ s: String) -> NSTextField {
        let f = NSTextField(labelWithString: s)
        f.font = .systemFont(ofSize: 13, weight: .semibold)
        return f
    }
    func note(_ s: String) -> NSTextField {
        let f = NSTextField(wrappingLabelWithString: s)
        f.textColor = .secondaryLabelColor
        f.font = .systemFont(ofSize: 11)
        f.maximumNumberOfLines = 0
        return f
    }
    func separator() -> NSBox {
        let b = NSBox()
        b.boxType = .separator
        return b
    }
    func form(_ rows: [(String, NSView)]) -> NSGridView {
        let grid = NSGridView(views: rows.map { [label($0.0), $0.1] })
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 0).width = 150
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 10
        grid.columnSpacing = 12
        return grid
    }
}

// MARK: - General

final class GeneralPane: SettingsPane {
    private let permissionIcon = NSImageView()
    private let permissionLabel = NSTextField(labelWithString: "")
    private let permissionButton = NSButton(title: "Set Up…", target: nil, action: nil)
    private let axIcon = NSImageView()
    private let axLabel = NSTextField(labelWithString: "")
    private let axButton = NSButton(title: "Set Up…", target: nil, action: nil)
    private let folderMenu = NSPopUpButton()
    private let copyBox = NSButton(checkboxWithTitle: "Copy every capture to the clipboard", target: nil, action: nil)
    private let menuBox = NSButton(checkboxWithTitle: "Show Yapshot in the menu bar", target: nil, action: nil)
    private let loginBox = NSButton(checkboxWithTitle: "Open Yapshot when I log in", target: nil, action: nil)
    private let channelMenu = NSPopUpButton()
    private let autoUpdateBox = NSButton(checkboxWithTitle: "Check for updates automatically", target: nil, action: nil)
    private let pasteBox = NSButton(checkboxWithTitle: "Ask which screenshot to paste with ⌘V", target: nil, action: nil)
    private let checkButton = NSButton(title: "Check Now", target: nil, action: nil)
    private let installButton = NSButton(title: "Install Update", target: nil, action: nil)
    private let updateStatus = NSTextField(wrappingLabelWithString: "")

    /// The folders offered by name; anything else shows as its own item.
    private static let presets: [(String, URL)] = [
        ("Pictures › Screenshots", Settings.defaultFolder),
        ("Desktop", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)),
        ("Downloads", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)),
    ]

    init(app: AppDelegate) { super.init(app: app, title: "General", symbol: "gearshape") }
    required init?(coder: NSCoder) { fatalError() }

    override func build() -> [NSView] {
        permissionIcon.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        permissionButton.target = self
        permissionButton.action = #selector(setUp)
        let permission = NSStackView(views: [permissionIcon, permissionLabel, permissionButton])
        permission.spacing = 8

        axIcon.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        axButton.target = self
        axButton.action = #selector(setUp)
        let accessibility = NSStackView(views: [axIcon, axLabel, axButton])
        accessibility.spacing = 8

        folderMenu.target = self
        folderMenu.action = #selector(folderChosen)
        let show = NSButton(title: "Show", target: self, action: #selector(showFolder))
        let folderRow = NSStackView(views: [folderMenu, show])
        folderMenu.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true

        for b in [copyBox, menuBox, loginBox, autoUpdateBox, pasteBox] { b.target = self; b.action = #selector(toggled(_:)) }
        pasteBox.toolTip = "Take screenshots within 3 seconds of each other, then press ⌘V: a panel shows them so you pick one. "
            + "Yapshot types the paste for you, which needs Accessibility."
        let history = NSButton(title: "Clipboard History…", target: app?.history, action: #selector(ClipboardHistory.showSettings))
        let options = NSStackView(views: [copyBox, pasteBox, menuBox, loginBox, history])
        options.orientation = .vertical
        options.alignment = .leading
        options.spacing = 8

        channelMenu.addItems(withTitles: ["Stable", "Nightly"])
        channelMenu.target = self
        channelMenu.action = #selector(channelChosen)
        checkButton.target = self
        checkButton.action = #selector(checkNow)
        installButton.target = self
        installButton.action = #selector(install)
        updateStatus.textColor = .secondaryLabelColor
        updateStatus.font = .systemFont(ofSize: 11)
        updateStatus.preferredMaxLayoutWidth = 320
        let channelRow = NSStackView(views: [channelMenu, checkButton, installButton])
        let updates = NSStackView(views: [channelRow, autoUpdateBox, updateStatus])
        updates.orientation = .vertical
        updates.alignment = .leading
        updates.spacing = 8

        return [
            form([("Screen Recording:", permission), ("Accessibility:", accessibility), ("Save captures to:", folderRow), ("Options:", options),
                  ("Updates:", updates)]),
            separator(),
            note("Stable gets tested releases. Nightly is built every day from the newest code and may have "
                 + "rough edges; switch back any time. Checking asks GitHub for one small file and sends "
                 + "nothing about you. Captures are saved and copied the moment you take them, and opened "
                 + "images are never overwritten."),
            separator(),
            Credits.label(),
        ]
    }

    override func reload() {
        guard let s = app?.settings else { return }
        let granted = ScreenRecording.isGranted
        permissionIcon.image = NSImage(systemSymbolName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                       accessibilityDescription: nil)
        permissionIcon.contentTintColor = granted ? .systemGreen : .systemOrange
        permissionLabel.stringValue = granted ? "Allowed" : "Off: Yapshot can't capture yet"
        permissionButton.isHidden = granted
        let ax = AXIsProcessTrusted()
        axIcon.image = NSImage(systemSymbolName: ax ? "checkmark.circle.fill" : "circle.dashed", accessibilityDescription: nil)
        axIcon.contentTintColor = ax ? .systemGreen : .secondaryLabelColor
        axLabel.stringValue = ax ? "Allowed" : (s.choosePaste ? "Off: needed for ⌘V paste chooser" : "Optional (for ⌘V paste chooser)")
        axButton.isHidden = ax
        reloadFolderMenu(s.saveFolder)
        copyBox.state = s.copyOnCapture ? .on : .off
        pasteBox.state = s.choosePaste ? .on : .off
        menuBox.state = s.showMenuBarIcon ? .on : .off
        loginBox.state = (app?.launchAtLogin ?? false) ? .on : .off
        if let updater = app?.updater {
            channelMenu.selectItem(at: updater.channel == "nightly" ? 1 : 0)
            autoUpdateBox.state = s.checkForUpdates ? .on : .off
            updateStatus.stringValue = updater.statusText
            installButton.isHidden = updater.available == nil
            checkButton.isEnabled = updater.state != .checking && updater.state != .installing
        }
    }

    /// The presets, the current folder if it is none of them, and "Other Folder…".
    private func reloadFolderMenu(_ current: URL) {
        folderMenu.removeAllItems()
        func add(_ title: String, _ url: URL?) {
            folderMenu.addItem(withTitle: title)
            folderMenu.lastItem?.representedObject = url
            if let url {
                let icon = NSWorkspace.shared.icon(forFile: url.path)
                icon.size = NSSize(width: 16, height: 16)
                folderMenu.lastItem?.image = icon
            }
        }
        let currentPath = current.standardizedFileURL.path
        for (title, url) in Self.presets { add(title, url) }
        if !Self.presets.contains(where: { $0.1.standardizedFileURL.path == currentPath }) {
            folderMenu.menu?.addItem(.separator())
            add(FileManager.default.displayName(atPath: currentPath), current)
        }
        folderMenu.menu?.addItem(.separator())
        add("Other Folder…", nil)
        let index = folderMenu.itemArray.firstIndex {
            ($0.representedObject as? URL)?.standardizedFileURL.path == currentPath
        }
        folderMenu.selectItem(at: index ?? 0)
        folderMenu.toolTip = (currentPath as NSString).abbreviatingWithTildeInPath
    }

    @objc private func setUp() { app?.showWelcome() }

    @objc private func toggled(_ b: NSButton) {
        switch b {
        case loginBox: app?.launchAtLogin = b.state == .on
        case copyBox: apply { $0.copyOnCapture = b.state == .on }
        case autoUpdateBox: apply { $0.checkForUpdates = b.state == .on }
        case pasteBox: app?.setChoosePaste(b.state == .on)
        default: apply { $0.showMenuBarIcon = b.state == .on }
        }
        reload()
    }

    @objc private func folderChosen() {
        if let url = folderMenu.selectedItem?.representedObject as? URL { setFolder(url) } else { chooseFolder() }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = app?.settings.saveFolder
        guard let window = view.window else { return }
        panel.beginSheetModal(for: window) { [weak self] r in
            if r == .OK, let url = panel.url { self?.setFolder(url) } else { self?.reload() }
        }
    }

    private func setFolder(_ url: URL) {
        apply { $0.saveFolder = URL(fileURLWithPath: url.path, isDirectory: true) }
        reload()
    }

    @objc private func showFolder() { app?.openFolder() }

    @objc private func channelChosen() {
        let channel = channelMenu.indexOfSelectedItem == 1 ? "nightly" : "stable"
        apply { $0.updateChannel = channel }
    }

    @objc private func checkNow() { app?.checkForUpdates() }
    @objc private func install() { app?.installUpdate() }
}

// MARK: - Shortcuts

final class ShortcutsPane: SettingsPane {
    private var recorders: [String: ShortcutRecorder] = [:]
    private var resets: [String: NSButton] = [:]
    private let feedback = NSTextField(wrappingLabelWithString: "")

    static func conflict(_ value: String, for name: String?, settings: Settings, previousCommand: String? = nil,
                         available: (Shortcut) -> Bool = Hotkeys.available) -> String? {
        guard !value.isEmpty else { return nil }
        guard let key = Shortcut(value) else { return "Choose a key and at least one modifier." }
        if let name, settings.shortcut(name) == key { return nil }
        if let other = Settings.actions.first(where: { $0 != name && settings.shortcut($0) == key }) {
            return "\(key.displayString) is used by \(AppDelegate.actionTitles[other] ?? other)."
        }
        if name != nil, settings.commandHotkeys.keys.contains(where: { $0 != previousCommand && Shortcut($0) == key }) {
            return "\(key.displayString) is assigned in Commands."
        }
        if let previousCommand, settings.commandHotkeys[previousCommand] != nil, Shortcut(previousCommand) == key { return nil }
        return available(key) ? nil : "\(key.displayString) is unavailable on this Mac."
    }

    private func change(_ value: String, for name: String) {
        guard let app else { return }
        if let reason = Self.conflict(value, for: name, settings: app.settings) {
            feedback.stringValue = reason + " Pick another shortcut."
            feedback.textColor = .systemRed
        } else {
            apply { $0.shortcuts[name] = value }
            describeKeys()
        }
        reload()
    }

    private func describeKeys() {
        feedback.textColor = .secondaryLabelColor
        feedback.stringValue = "Click a shortcut and press new keys. Esc cancels, Delete clears, and the curved arrow restores the default."
    }

    @objc private func resetShortcut(_ button: NSButton) {
        guard let name = resets.first(where: { $0.value === button })?.key else { return }
        change(Settings.defaultShortcuts[name] ?? "", for: name)
    }
    private var toolFields: [Tool: NSTextField] = [:]

    init(app: AppDelegate) { super.init(app: app, title: "Shortcuts", symbol: "command") }
    required init?(coder: NSCoder) { fatalError() }

    override func build() -> [NSView] {
        let record = app?.canRecord == true
            ? [("recordArea", "Record area:"), ("recordScreen", "Record full screen:"), ("recordApp", "Record app and log:")]
            : []
        let global = form(([("captureArea", "Capture area:"), ("captureRedact", "Capture & Redact:"),
                            ("captureWindow", "Capture window:"),
                            ("captureScreen", "Capture full screen:")] + record
                           + [("voiceNote", "Quick voice note:"), ("phonePhoto", "iPhone photo preview:"),
                              ("phoneVideo", "iPhone video preview:")]).map { name, title in
            let r = ShortcutRecorder(value: app?.settings.shortcuts[name] ?? "")
            r.onChange = { [weak self] v in self?.change(v, for: name) }
            recorders[name] = r
            let reset = NSButton(image: NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: "Restore \(AppDelegate.actionTitles[name] ?? name)")!,
                                 target: self, action: #selector(resetShortcut(_:)))
            reset.isBordered = false
            reset.toolTip = "Restore default (\(Settings.defaultShortcuts[name].flatMap(Shortcut.init)?.displayString ?? "Off"))"
            resets[name] = reset
            return (title, NSStackView(views: [r, reset]))
        })

        let tools = NSGridView(numberOfColumns: 6, rows: 0)
        tools.rowSpacing = 8
        tools.columnSpacing = 8
        tools.rowAlignment = .firstBaseline
        let all = Tool.allCases
        for row in stride(from: 0, to: all.count, by: 3) {
            var cells: [NSView] = []
            for t in all[row..<min(row + 3, all.count)] {
                let name = NSTextField(labelWithString: t.title)
                let image = NSImageView(image: NSImage(systemSymbolName: t.symbol, accessibilityDescription: nil)!)
                image.contentTintColor = .secondaryLabelColor
                // Symbols differ in width; a fixed column keeps the tool names lined up.
                image.widthAnchor.constraint(equalToConstant: 20).isActive = true
                let title = NSStackView(views: [image, name])
                title.spacing = 5
                title.alignment = .firstBaseline
                let field = NSTextField(string: "")
                field.alignment = .center
                field.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
                field.widthAnchor.constraint(equalToConstant: 30).isActive = true
                field.delegate = self
                field.toolTip = "The letter that picks \(t.title) in the editor"
                toolFields[t] = field
                title.widthAnchor.constraint(equalToConstant: 105).isActive = true
                cells += [title, field]
            }
            tools.addRow(with: cells)
        }

        describeKeys()
        feedback.font = .systemFont(ofSize: 12)
        feedback.preferredMaxLayoutWidth = 480
        return [
            heading("Global shortcuts"),
            global, feedback,
            note("iPhone shortcuts open a preview. Click Take Photo or Record, then Stop for video. Repeat a screen or voice shortcut to stop recording."),
            separator(),
            heading("Editor tool keys"),
            tools,
            note("One letter per tool. A letter another tool already uses is ignored, so every tool stays reachable. "
                 + "Digits 1–6 always pick colors."),
        ]
    }

    override func reload() {
        guard let s = app?.settings else { return }
        for (name, r) in recorders {
            r.value = s.shortcuts[name] ?? ""
            resets[name]?.isEnabled = s.shortcut(name) != Settings.defaultShortcuts[name].flatMap(Shortcut.init)
        }
        for (t, f) in toolFields where f.currentEditor() == nil { f.stringValue = s.key(for: t).uppercased() }
    }

    @objc private func toolKeyChanged(_ f: NSTextField) {
        guard let tool = toolFields.first(where: { $0.value === f })?.key else { return }
        let k = f.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        apply { $0.toolKeys[tool.title.lowercased()] = k.isEmpty ? tool.rawValue : k }
        if app?.settings.key(for: tool) != k, !k.isEmpty { NSSound.beep() }
        reload()
    }
}

extension ShortcutsPane: NSTextFieldDelegate {
    /// Keep tool-key fields to a single letter while typing.
    func controlTextDidChange(_ n: Notification) {
        guard let f = n.object as? NSTextField else { return }
        let letters = f.stringValue.filter { $0.isLetter && $0.isASCII }
        f.stringValue = String(letters.suffix(1)).uppercased()
    }
    func controlTextDidEndEditing(_ n: Notification) {
        if let f = n.object as? NSTextField { toolKeyChanged(f) }
    }
}

// MARK: - Commands

/// Global shortcuts that run a shell command, one row each.
final class CommandsPane: SettingsPane {
    private let list = NSStackView()
    private let empty = NSTextField(labelWithString: "No command shortcuts yet.")

    init(app: AppDelegate) { super.init(app: app, title: "Commands", symbol: "terminal") }
    required init?(coder: NSCoder) { fatalError() }

    override func build() -> [NSView] {
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 8
        empty.textColor = .tertiaryLabelColor
        let add = NSButton(title: "Add Command Shortcut", target: self, action: #selector(addRow))
        add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        add.imagePosition = .imageLeading
        return [
            note("Run any shell command from a global shortcut, such as opening a terminal or a notes script. "
                 + "Commands run in your login shell, so your PATH applies."),
            list, add,
        ]
    }

    override func reload() {
        guard let s = app?.settings, list.window?.firstResponder as? NSText == nil else { return }
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let sorted = s.commandHotkeys.sorted { $0.key < $1.key }
        if sorted.isEmpty { list.addArrangedSubview(empty) }
        for (keys, command) in sorted { list.addArrangedSubview(row(keys: keys, command: command)) }
    }

    private func row(keys: String, command: String) -> NSView {
        let recorder = ShortcutRecorder(value: keys, placeholder: "Set Shortcut")
        let field = NSTextField(string: command)
        field.placeholderString = "open -a Terminal"
        field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        field.widthAnchor.constraint(equalToConstant: 240).isActive = true
        let remove = NSButton(image: NSImage(systemSymbolName: "minus.circle", accessibilityDescription: "Remove")!,
                              target: nil, action: nil)
        remove.isBordered = false
        remove.contentTintColor = .secondaryLabelColor
        let row = CommandRow(views: [recorder, field, remove])
        row.savedKey = keys
        row.recorder = recorder
        row.field = field
        recorder.onChange = { [weak self] _ in self?.save() }
        field.target = self
        field.action = #selector(save)
        remove.target = row
        remove.action = #selector(CommandRow.removeSelf)
        row.onRemove = { [weak self] in self?.save(); self?.reload() }
        return row
    }

    @objc private func addRow() {
        empty.removeFromSuperview()
        let r = row(keys: "", command: "")
        list.addArrangedSubview(r)
        view.window?.makeFirstResponder((r as? CommandRow)?.field)
    }

    /// Compare proposed rows with one another. Old aliases only establish who owns the keys now.
    static func conflict(in rows: [(keys: String, command: String, saved: String)], settings: Settings,
                         available: (Shortcut) -> Bool = Hotkeys.available) -> (Int, String)? {
        var seen: [Shortcut: Int] = [:]
        for (i, row) in rows.enumerated() where !row.keys.isEmpty && !row.command.isEmpty {
            if let key = Shortcut(row.keys), let index = seen.updateValue(i, forKey: key) {
                return (i, "These keys are also assigned to command \(index + 1).")
            }
            if let reason = ShortcutsPane.conflict(row.keys, for: nil, settings: settings,
                                                   previousCommand: row.saved, available: available) { return (i, reason) }
        }
        return nil
    }

    /// Incomplete commands wait on screen.
    @objc private func save() {
        guard let settings = app?.settings else { return }
        let rows = list.arrangedSubviews.compactMap { $0 as? CommandRow }
        let proposed = rows.map { ($0.recorder?.value ?? "", $0.field?.stringValue.trimmingCharacters(in: .whitespaces) ?? "", $0.savedKey) }
        if let (i, reason) = Self.conflict(in: proposed, settings: settings) {
            rows[i].recorder?.value = rows[i].savedKey
            Alerts.show("Command \(i + 1) needs another shortcut", reason)
            return
        }
        var map: [String: String] = [:]
        for (keys, command, _) in proposed where !keys.isEmpty && !command.isEmpty { map[keys] = command }
        for row in rows {
            let value = row.recorder?.value ?? ""
            row.savedKey = map[value] == nil ? "" : value
        }
        apply { $0.commandHotkeys = map }
    }
}

private final class CommandRow: NSStackView {
    var savedKey = ""
    weak var recorder: ShortcutRecorder?
    weak var field: NSTextField?
    var onRemove: (() -> Void)?
    @objc func removeSelf() {
        removeFromSuperview()
        onRemove?()
    }
}

// MARK: - Voice Notes

/// Where voice notes go and how they are recorded. The quick voice note shortcut is in Shortcuts.
final class VoiceNotesPane: SettingsPane {
    private let folderMenu = NSPopUpButton()
    private let qualityMenu = NSPopUpButton()
    private let qualityNote = NSTextField(labelWithString: "")
    private let stereoBox = NSButton(checkboxWithTitle: "Record in stereo", target: nil, action: nil)

    init(app: AppDelegate) { super.init(app: app, title: "Voice Notes", symbol: "mic") }
    required init?(coder: NSCoder) { fatalError() }

    override func build() -> [NSView] {
        folderMenu.target = self
        folderMenu.action = #selector(folderChosen)
        folderMenu.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        let folderRow = NSStackView(views: [folderMenu, NSButton(title: "Show", target: self, action: #selector(showFolder))])
        qualityMenu.addItems(withTitles: VoiceQuality.allCases.map(\.title))
        qualityMenu.target = self
        qualityMenu.action = #selector(qualityChosen)
        qualityNote.textColor = .secondaryLabelColor
        qualityNote.font = .systemFont(ofSize: 11)
        let quality = NSStackView(views: [qualityMenu, qualityNote])
        quality.orientation = .vertical
        quality.alignment = .leading
        quality.spacing = 4
        stereoBox.target = self
        stereoBox.action = #selector(stereoToggled)
        stereoBox.toolTip = "Two channels. Leave off for the built-in microphone."
        let open = NSButton(title: "Open Voice Notes…", target: self, action: #selector(openLibrary))
        return [
            form([("Save voice notes to:", folderRow), ("Quality:", quality), ("Channels:", stereoBox)]),
            separator(),
            note("Each voice note is an audio file in this folder. Markers are kept beside it in a hidden .meta "
                 + "folder. Stopping a quick voice note copies the audio file to the clipboard."),
            open,
        ]
    }

    override func reload() {
        guard let s = app?.settings else { return }
        folderMenu.removeAllItems()
        let current = s.voiceFolder.standardizedFileURL
        for (title, url) in [("Music › Voice Notes", Settings.defaultVoiceFolder.standardizedFileURL)]
            + (current.path == Settings.defaultVoiceFolder.standardizedFileURL.path
                ? [] : [(FileManager.default.displayName(atPath: current.path), current)]) {
            folderMenu.addItem(withTitle: title)
            folderMenu.lastItem?.representedObject = url
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            folderMenu.lastItem?.image = icon
        }
        folderMenu.menu?.addItem(.separator())
        folderMenu.addItem(withTitle: "Other Folder…")
        folderMenu.selectItem(at: folderMenu.itemArray.firstIndex {
            ($0.representedObject as? URL)?.path == current.path
        } ?? 0)
        folderMenu.toolTip = (current.path as NSString).abbreviatingWithTildeInPath
        qualityMenu.selectItem(at: VoiceQuality.allCases.firstIndex(of: s.voiceQuality) ?? 0)
        qualityNote.stringValue = s.voiceQuality.detail
        stereoBox.state = s.voiceStereo ? .on : .off
    }

    @objc private func folderChosen() {
        if let url = folderMenu.selectedItem?.representedObject as? URL { return setFolder(url) }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = app?.settings.voiceFolder
        guard let window = view.window else { return }
        panel.beginSheetModal(for: window) { [weak self] r in
            if r == .OK, let url = panel.url { self?.setFolder(url) } else { self?.reload() }
        }
    }

    private func setFolder(_ url: URL) {
        apply { $0.voiceFolder = URL(fileURLWithPath: url.path, isDirectory: true) }
        reload()
    }

    @objc private func showFolder() {
        guard let dir = app?.settings.voiceFolder else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    @objc private func qualityChosen() {
        let q = VoiceQuality.allCases[max(0, qualityMenu.indexOfSelectedItem)]
        apply { $0.voiceQuality = q }
        reload()
    }

    @objc private func stereoToggled() { apply { $0.voiceStereo = self.stereoBox.state == .on } }
    @objc private func openLibrary() { app?.showVoiceNotes() }
}

// MARK: - Advanced

final class AdvancedPane: SettingsPane {
    init(app: AppDelegate) { super.init(app: app, title: "Advanced", symbol: "slider.horizontal.3") }
    required init?(coder: NSCoder) { fatalError() }

    override func build() -> [NSView] {
        let path = NSTextField(labelWithString: (Settings.configURL.path as NSString).abbreviatingWithTildeInPath)
        path.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        path.isSelectable = true
        let edit = NSButton(title: "Edit Config File…", target: self, action: #selector(editConfig))
        let reveal = NSButton(title: "Show in Finder", target: self, action: #selector(revealConfig))
        let reload = NSButton(title: "Reload", target: self, action: #selector(reloadConfig))
        let buttons = NSStackView(views: [edit, reveal, reload])

        // Two even columns, so the list fits the pane and the window keeps one width for every pane.
        let names = ["yapshot://capture", "yapshot://capture/window", "yapshot://capture/screen", "yapshot://open?path=…",
                     "yapshot://settings", "yapshot://config", "yapshot://reload", "yapshot://relaunch"]
        let urls = NSGridView(views: stride(from: 0, to: names.count, by: 2).map { i in
            names[i..<i + 2].map { name -> NSView in
                let f = NSTextField(labelWithString: name)
                f.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                f.textColor = .secondaryLabelColor
                f.isSelectable = true
                return f
            }
        })
        urls.rowSpacing = 4
        urls.columnSpacing = 24

        let connect = NSButton(title: "Connect to AI Agents…", target: self, action: #selector(connectAgents))
        let permissions = NSButton(title: "Set Up Screen Recording…", target: self, action: #selector(welcome))
        let relaunch = NSButton(title: "Relaunch Yapshot", target: self, action: #selector(relaunchApp))
        return [
            heading("Config file"),
            note("Every setting lives in one JSON file. Edit it yourself or let a script or AI agent change it; "
                 + "Yapshot applies changes the moment the file is saved."),
            path, buttons,
            separator(),
            heading("Automation"),
            urls,
            separator(),
            heading("AI agents"),
            note("Adds Yapshot's MCP server to Claude Code, Codex, Cursor and Claude Desktop, so they can send you a script "
                 + "to read aloud and list your voice notes. It runs on this Mac only. Each config file is backed up first."),
            connect,
            separator(),
            heading("Troubleshooting"),
            NSStackView(views: [permissions, relaunch]),
        ]
    }

    @objc private func editConfig() { app?.openConfig() }
    @objc private func revealConfig() {
        if !FileManager.default.fileExists(atPath: Settings.configURL.path) { try? app?.settings.save() }
        NSWorkspace.shared.activateFileViewerSelecting([Settings.configURL])
    }
    @objc private func reloadConfig() { app?.reloadConfig() }
    @objc private func welcome() { app?.showWelcome() }

    /// Runs `yapshot mcp install` for every client off the main thread, then says what it did.
    @objc private func connectAgents(_ sender: NSButton) {
        sender.isEnabled = false
        DispatchQueue.global(qos: .userInitiated).async {
            let results = MCPSetup.run(install: true, clients: MCPInstall.Client.allCases)
            DispatchQueue.main.async {
                sender.isEnabled = true
                let alert = NSAlert()
                alert.messageText = results.contains { $0.outcome == "error" } ? "Some agents weren't connected" : "Connected to AI agents"
                alert.informativeText = results.map { "\($0.client.title): \($0.detail)" }.joined(separator: "\n\n")
                    + "\n\nRestart an agent that is open to pick it up. To undo: yapshot mcp uninstall"
                if let w = sender.window { alert.beginSheetModal(for: w) } else { alert.runModal() }
            }
        }
    }
    @objc private func relaunchApp() { ScreenRecording.relaunch() }
}
