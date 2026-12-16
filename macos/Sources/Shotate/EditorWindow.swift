import AppKit
import ShotateCore

/// One screenshot's editor. Capture & Redact stays in memory until confirmed.
/// Edits are written back into Yapshot's own captures; an image opened from elsewhere is never
/// overwritten, its edits go to a "… (edited).png" copy next to it.
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    let doc: Document
    let fileURL: URL
    /// True for Yapshot's own captures, false for images opened from Finder or the Open panel.
    let ownsFile: Bool
    let canvas: CanvasView
    var onClose: ((EditorWindowController) -> Void)?
    private var toolControl = ToolControl()
    /// The tool name and key under the tool the pointer is on.
    private let toolTip = HoverLabel()
    private var nameTimer: Timer?
    private var sizeControl = NSSegmentedControl()
    private var colorButtons: [ColorSwatch] = []
    private var undoButton = NSButton()
    private var redoButton = NSButton()
    private var deleteButton = NSButton()
    private var finished = false
    private let review: RedactionReview?
    private var confirmButton: NSButton?
    var isReviewing: Bool { review?.closed == false }
    private let status = NSTextField(labelWithString: "")

    /// For the editor's tool keys and the fallback save folder. The app hands over every change, so
    /// a tool key remapped in Settings works in editors that are already open.
    var settings: Settings { didSet { showToolKeys() } }

    /// The capture's PNG as screencapture wrote it, for copying before any edit is saved.
    private let capturePNG: Data?
    private let clipboard: NSPasteboard

    init(document: Document, fileURL: URL, ownsFile: Bool, capturePNG: Data? = nil, settings: Settings, review: Bool = false,
         clipboard: NSPasteboard = .general) {
        self.clipboard = clipboard
        doc = document
        self.review = review ? RedactionReview() : nil
        self.capturePNG = review ? nil : capturePNG
        self.settings = settings
        self.fileURL = fileURL
        self.ownsFile = ownsFile
        canvas = CanvasView(document: document)

        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        var size = CGSize(width: CGFloat(document.image.width) / scale, height: CGFloat(document.image.height) / scale)
        let fit = min(1, screen.width * 0.85 / size.width, (screen.height * 0.85 - 60) / size.height)
        size = CGSize(width: max(size.width * fit, 720), height: max(size.height * fit, 240) + 76)

        let window = EditorWindow(contentRect: CGRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        // macOS may decline to activate Yapshot when a capture ends (the shortcut and the capture
        // overlay leave the other app active), and keys would go to that app. A nonactivating panel
        // takes keys as the key window either way, like the capture overlay and the paste chooser.
        window.becomesKeyOnlyIfNeeded = false
        window.hidesOnDeactivate = false
        window.title = review ? "Capture & Redact" : fileURL.deletingPathExtension().lastPathComponent
        if !review { window.representedURL = fileURL }
        window.minSize = CGSize(width: 720, height: 320)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.moveToActiveSpace)  // open on the Space the user is looking at
        window.center()
        super.init(window: window)
        window.delegate = self
        window.controller = self
        buildContent()
        canvas.onChange = { [weak self] in self?.refresh() }
        // Select first, so a click on a fresh screenshot never drops an arrow by accident.
        select(tool: review ? .redact : .select)
        select(colorIndex: 0)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        window?.makeFirstResponder(canvas)
    }

    // MARK: Layout

    private func buildContent() {
        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)

        toolControl = ToolControl(images: Tool.allCases.map {
            NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.title)!
        }, trackingMode: .selectOne, target: self, action: #selector(toolChanged))
        // Equal segments, so the pointer's position says which tool it is on.
        toolControl.segmentDistribution = .fillEqually
        toolControl.widthAnchor.constraint(equalToConstant: CGFloat(Tool.allCases.count) * 28).isActive = true
        toolControl.onHover = { [weak self] i in self?.showToolTip(i) }
        bar.addArrangedSubview(toolControl)

        // The tools, the colors, the sizes: a wider gap between groups than inside one.
        bar.setCustomSpacing(16, after: toolControl)
        for (i, c) in RGBA.palette.enumerated() {
            let b = ColorSwatch(color: NSColor(cgColor: c.cgColor) ?? .black, target: self, action: #selector(colorClicked(_:)))
            b.tag = i
            let name = ["Red", "Amber", "Blue", "Green", "Purple", "White"][i]
            b.toolTip = "\(name) (\(i + 1))"
            b.setAccessibilityLabel(name)
            colorButtons.append(b)
            bar.addArrangedSubview(b)
            bar.setCustomSpacing(i == RGBA.palette.count - 1 ? 16 : 2, after: b)
        }

        // Three dots of growing size read as stroke weight at a glance.
        sizeControl = NSSegmentedControl(images: [5.0, 8.0, 11.0].enumerated().map { i, pt in
            NSImage(systemSymbolName: "circle.fill", accessibilityDescription: ["Small", "Medium", "Large"][i])!
                .withSymbolConfiguration(.init(pointSize: pt, weight: .regular))!
        }, trackingMode: .selectOne, target: self, action: #selector(sizeChanged))
        sizeControl.selectedSegment = 1
        for (i, name) in ["Small", "Medium", "Large"].enumerated() {
            sizeControl.setToolTip("\(name) ([ and ] change size)", forSegment: i)
        }
        sizeControl.setAccessibilityLabel("Size")
        bar.addArrangedSubview(sizeControl)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.setCustomSpacing(16, after: sizeControl)

        undoButton = iconButton("arrow.uturn.backward", "Undo (⌘Z)", #selector(undoClicked))
        redoButton = iconButton("arrow.uturn.forward", "Redo (⇧⌘Z)", #selector(redoClicked))
        let deleteTip = review == nil ? "Delete the selected mark (Delete). ⌘⌫ moves the whole capture to the Trash."
            : "Delete the selected mark (Delete)"
        deleteButton = iconButton("trash", deleteTip, #selector(deleteClicked))
        bar.addArrangedSubview(deleteButton)
        bar.addArrangedSubview(undoButton)
        bar.addArrangedSubview(redoButton)
        bar.addArrangedSubview(spacer)
        if review == nil {
            // Editing, then the ways out (drag, copy the path, save a copy), then Copy & Close.
            bar.addArrangedSubview(DragOutButton(controller: self))
            bar.addArrangedSubview(iconButton("doc.on.clipboard", "Copy file path (⇧⌘C), for terminals", #selector(copyPathClicked)))
            let save = iconButton("square.and.arrow.down", "Save a copy as… (⌘S)", #selector(saveCopyClicked))
            bar.addArrangedSubview(save)
            bar.setCustomSpacing(12, after: save)
            let copy = NSButton(title: "Copy & Close", target: self, action: #selector(copyClicked))
            copy.bezelStyle = .rounded
            copy.bezelColor = .controlAccentColor
            // Return is handled in handleKey so it can go to a text label being typed instead.
            copy.toolTip = "Copy the image and close (Return or ⌘C)"
            bar.addArrangedSubview(copy)
        } else {
            let dimensions = NSTextField(labelWithString: "\(doc.image.width) × \(doc.image.height) px")
            dimensions.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            dimensions.setAccessibilityLabel("Source dimensions, \(dimensions.stringValue)")
            bar.addArrangedSubview(dimensions)
        }

        let barBackground = NSVisualEffectView()
        barBackground.material = .titlebar
        barBackground.blendingMode = .withinWindow
        bar.translatesAutoresizingMaskIntoConstraints = false
        barBackground.addSubview(bar)

        let reviewing = review != nil
        status.textColor = reviewing ? .labelColor : .secondaryLabelColor
        status.font = .systemFont(ofSize: reviewing ? 13 : 11)
        status.lineBreakMode = .byTruncatingMiddle
        status.translatesAutoresizingMaskIntoConstraints = false
        let hint = NSTextField(labelWithString: reviewing ? "Esc to discard  ·  ⌘Return to confirm"
            : "Return or Esc copies and closes · ⌘Z undo")
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 11)
        hint.translatesAutoresizingMaskIntoConstraints = false
        hint.setContentCompressionResistancePriority(.required, for: .horizontal)

        let root = EditorBackground()
        let canvasHolder = NSView()
        canvasHolder.wantsLayer = true
        canvasHolder.layer?.backgroundColor = NSColor.underPageBackgroundColor.cgColor
        for v in [barBackground, canvasHolder] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        let footer = NSStackView(views: [status, NSView(), hint])
        footer.spacing = 12
        footer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(footer)
        if reviewing {
            let discard = NSButton(title: "Discard", target: self, action: #selector(discardReview))
            let confirm = NSButton(title: "Save & Copy", target: self, action: #selector(confirmReview))
            confirm.isBordered = false
            confirm.wantsLayer = true
            confirm.layer?.cornerRadius = 6
            confirm.attributedTitle = NSAttributedString(string: confirm.title, attributes: [
                .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
            confirm.widthAnchor.constraint(equalToConstant: 112).isActive = true
            confirm.heightAnchor.constraint(equalToConstant: 28).isActive = true
            confirm.setAccessibilityHelp("Save and copy only the redacted image with Command Return")
            discard.setAccessibilityHelp("Discard this capture with Escape")
            footer.addArrangedSubview(discard)
            footer.addArrangedSubview(confirm)
            confirmButton = confirm
        }
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvasHolder.addSubview(canvas)
        NSLayoutConstraint.activate([
            barBackground.topAnchor.constraint(equalTo: root.topAnchor),
            barBackground.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            barBackground.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.topAnchor.constraint(equalTo: barBackground.topAnchor),
            bar.bottomAnchor.constraint(equalTo: barBackground.bottomAnchor),
            bar.leadingAnchor.constraint(equalTo: barBackground.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: barBackground.trailingAnchor),
            canvasHolder.topAnchor.constraint(equalTo: barBackground.bottomAnchor),
            canvasHolder.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            canvasHolder.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            canvasHolder.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: reviewing ? -48 : -24),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            footer.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: reviewing ? -24 : -12),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            canvas.topAnchor.constraint(equalTo: canvasHolder.topAnchor, constant: 12),
            canvas.bottomAnchor.constraint(equalTo: canvasHolder.bottomAnchor, constant: -12),
            canvas.leadingAnchor.constraint(equalTo: canvasHolder.leadingAnchor, constant: 12),
            canvas.trailingAnchor.constraint(equalTo: canvasHolder.trailingAnchor, constant: -12),
        ])
        toolTip.isHidden = true
        root.addSubview(toolTip)
        window?.contentView = root
    }

    /// Shows the hovered tool's key under it, then after another second its name too. System tooltips
    /// only appear while Yapshot is the active app, which it may not be when an editor opens over
    /// another app, so the editor draws its own.
    private func showToolTip(_ i: Int?, named: Bool = false) {
        nameTimer?.invalidate()
        guard let i, Tool.allCases.indices.contains(i), let root = window?.contentView else {
            toolTip.isHidden = true
            return
        }
        let t = Tool.allCases[i]
        let name = switch t {
        case .line: "Line. Shift snaps to 45°. Use Select to move either end."
        case .pen: "Pen. Shift-drag for a straight line."
        case .highlight: "Draw a highlight. Shift for a line, Option for an area."
        case .arrow: "Arrow. Double-click to label, ⌥R to reverse."
        case .text: "Text. Right-click a label for plain text."
        default: t.title
        }
        toolTip.set(title: named ? name : nil, key: settings.key(for: t).uppercased())
        if !named {
            nameTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in
                guard let self, self.toolControl.hovered == i else { return }
                self.showToolTip(i, named: true)
            }
        }
        let w = toolControl.bounds.width / CGFloat(Tool.allCases.count)
        let below = toolControl.convert(CGPoint(x: w * (CGFloat(i) + 0.5), y: toolControl.isFlipped ? toolControl.bounds.maxY : 0), to: root)
        let size = toolTip.fittingSize
        let x = min(max(8, below.x - size.width / 2), root.bounds.width - size.width - 8)
        toolTip.frame = CGRect(x: x, y: below.y - size.height - 10, width: size.width, height: size.height)
        toolTip.isHidden = false
    }

    private func iconButton(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip)!, target: self,
                         action: action)
        b.bezelStyle = .texturedRounded
        b.image = b.image?.withSymbolConfiguration(.init(paletteColors: [.labelColor]))
        b.toolTip = tip
        return b
    }

    // MARK: State

    /// The hover label shows each tool's key; a system tooltip too would show a second popup. The
    /// key goes in each tool's accessibility description for VoiceOver.
    private func showToolKeys() {
        let keys = settings.resolvedToolKeys
        let labels = Tool.allCases.map { "\($0.title) (\((keys[$0] ?? $0.rawValue).uppercased()))" }
        canvas.setAccessibilityHelp("Draw with the selected tool. \(labels.joined(separator: ", ")). "
            + "Shift snaps lines and arrows to 45°. Shift-drag with Pen for a straight line. "
            + "With Highlight, hold Shift for a line or Option for an area. Right-click to add text or reverse an arrow.")
        for (i, t) in Tool.allCases.enumerated() {
            let label = labels[i]
            let icon = NSImage(systemSymbolName: t.symbol, accessibilityDescription: label)
            let selected = icon?.withSymbolConfiguration(.init(paletteColors: [.linkColor]))
            toolControl.setImage(canvas.tool == t ? selected : icon, forSegment: i)
        }
        if !toolTip.isHidden { showToolTip(toolControl.hovered, named: true) }
    }

    func select(tool: Tool) {
        canvas.tool = tool
        toolControl.selectedSegment = Tool.allCases.firstIndex(of: tool) ?? 0
        showToolKeys()
    }

    func select(colorIndex i: Int) {
        canvas.applyColorToSelection(RGBA.palette[i])
        showColor(i)
    }

    private func showColor(_ i: Int) {
        for (j, b) in colorButtons.enumerated() { b.isChosen = j == i }
    }

    func select(size: StrokeSize) {
        canvas.applySizeToSelection(size)
        sizeControl.selectedSegment = size.rawValue - 1
    }

    private var displayedSize: StrokeSize {
        if let selected = canvas.selectedMark, selected.tool == .highlight { return selected.size }
        return canvas.size
    }

    private func refresh() {
        sizeControl.selectedSegment = displayedSize.rawValue - 1
        deleteButton.isEnabled = canvas.hasSelection
        undoButton.isEnabled = doc.canUndo
        redoButton.isEnabled = doc.canRedo
        window?.isDocumentEdited = doc.revision != savedRevision
        if let review {
            let ready = review.canConfirm(doc)
            confirmButton?.isEnabled = ready
            let blue = NSColor.systemBlue.blended(withFraction: 0.25, of: .black) ?? .systemBlue
            confirmButton?.layer?.backgroundColor = (ready ? blue : NSColor.systemGray).cgColor
            status.stringValue = ready ? "Nothing saved or copied. Check every detail."
                : "Nothing saved or copied. Drag to redact."
            return
        }
        let where_ = ((savedCopy ?? fileURL).path as NSString).abbreviatingWithTildeInPath
        status.stringValue = !ownsFile && savedCopy == nil ? "Edits will be saved next to the original"
            : doc.revision != savedRevision ? "Unsaved edits · \(where_)" : "Saved to \(where_)"
    }

    @objc private func toolChanged() { select(tool: Tool.allCases[toolControl.selectedSegment]) }
    @objc private func colorClicked(_ b: NSButton) { select(colorIndex: b.tag) }
    @objc private func sizeChanged() { select(size: StrokeSize(rawValue: sizeControl.selectedSegment + 1) ?? .medium) }
    @objc private func undoClicked() { canvas.undo() }
    @objc private func deleteClicked() { canvas.deleteSelection() }
    @objc private func redoClicked() { canvas.redo() }
    @objc private func copyClicked() { finish(copyImage: true) }
    @objc private func saveCopyClicked() { saveCopy() }
    @objc private func copyPathClicked() { finish(copyImage: false, copyPath: true) }

    // MARK: Keys

    /// Single-key shortcuts while the canvas has focus. Returns true when handled.
    func handleKey(_ e: NSEvent) -> Bool {
        if canvas.isEditingText { return false }
        let chars = e.charactersIgnoringModifiers?.lowercased() ?? ""
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        if review != nil {
            if e.keyCode == 36 || e.keyCode == 76 {
                if mods == [.command] { confirmReview() }
                return true
            }
            if e.keyCode == 53 { escape(); return true }
        }
        switch (mods, chars) {
        case ([.option], "r") where canvas.selectedMark?.tool == .arrow: canvas.reverseArrow(); return true
        case ([.command], "z"): canvas.undo(); return true
        case ([.command, .shift], "z"): canvas.redo(); return true
        case ([.command], "c"): finish(copyImage: true); return true
        case ([.command, .shift], "c"): finish(copyImage: false, copyPath: true); return true
        case ([.command], "s"): saveCopy(); return true
        case ([.command], "d"): canvas.duplicateSelection(); return true
        case ([.command, .option], "c"): canvas.copyStyle(); return true
        case ([.command, .option], "v"):
            if let s = canvas.pasteStyle() {
                if let i = RGBA.palette.firstIndex(of: s.color) { showColor(i) }
                sizeControl.selectedSegment = s.size.rawValue - 1
            }
            return true
        case ([.command], "]"): canvas.reorderSelection(toFront: true); return true
        case ([.command], "["): canvas.reorderSelection(toFront: false); return true
        default: break
        }
        if mods == [.command], e.keyCode == 51 { trashCapture(); return true }   // ⌘⌫
        let pixels = mods.contains(.option) && (123...126).contains(e.keyCode)
        let other = pixels ? mods.subtracting(.option) : mods
        guard other.isEmpty || other == [.shift] else { return false }
        let step: CGFloat = other == [.shift] ? 10 : 1
        switch e.keyCode {
        case 36, 76: finish(copyImage: true); return true                       // Return
        case 53:
            // Keep Shift-Escape as a way to back out without closing the editor.
            if other == [.shift], canvas.tool != .select { select(tool: .select) }
            else if other == [.shift], canvas.hasSelection { canvas.deselect() }
            else { escape() }
            return true
        case 51, 117: canvas.deleteSelection(); return true                     // Delete, Forward Delete
        case 123: canvas.nudgeSelection(dx: -step, dy: 0, pixels: pixels); return true
        case 124: canvas.nudgeSelection(dx: step, dy: 0, pixels: pixels); return true
        case 125: canvas.nudgeSelection(dx: 0, dy: -step, pixels: pixels); return true
        case 126: canvas.nudgeSelection(dx: 0, dy: step, pixels: pixels); return true
        default: break
        }
        if let t = settings.tool(forKey: chars) { select(tool: t); return true }
        if let n = Int(chars), (1...RGBA.palette.count).contains(n) { select(colorIndex: n - 1); return true }
        if chars == "[" { select(size: StrokeSize(rawValue: max(1, displayedSize.rawValue - 1))!); return true }
        if chars == "]" { select(size: StrokeSize(rawValue: min(3, displayedSize.rawValue + 1))!); return true }
        return false
    }

    // MARK: Output

    @objc private func discardReview() {
        guard isReviewing, let window, window.attachedSheet == nil else { return }
        if !doc.isEdited { window.close(); return }
        let alert = NSAlert()
        alert.messageText = "Discard this capture and its edits?"
        alert.informativeText = "Nothing will be saved or copied."
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Discard")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.window?.close() }
        }
    }

    @objc private func confirmReview() {
        guard let review, let window, window.attachedSheet == nil, !canvas.redactionPending else { return }
        canvas.commitText()
        do {
            let result = try review.confirm(doc, pending: canvas.redactionPending, destination: settings.newCaptureURL(),
                write: { png, url, options in
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try png.write(to: url, options: options)
                }, copy: Output.copy(png:fileURL:))
            switch result {
            case .blocked: return
            case .copied: window.close()
            case .saved: retryCopy(result)
            }
        } catch {
            Alerts.show("Couldn't save the redacted image. Your edits are still open.", error: error, in: window)
        }
    }

    private func retryCopy(_ result: RedactionReview.Result) {
        guard let window, case let .saved(url, _) = result else { return }
        let alert = NSAlert()
        alert.messageText = "Saved, but couldn't copy"
        alert.informativeText = "The redacted image is at \(url.path)."
        alert.addButton(withTitle: "Retry Copy")
        alert.addButton(withTitle: "Close")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn, !result.retryCopy(Output.copy(png:fileURL:)) {
                self?.retryCopy(result)
            } else { self?.window?.close() }
        }
    }

    func flattened() -> CGImage? { Renderer.flatten(doc) }

    /// Where edits are saved: the capture itself, or a sibling copy for an opened file.
    var outputURL: URL {
        guard !ownsFile else { return fileURL }
        let base = fileURL.deletingPathExtension().lastPathComponent
        let dir = fileURL.deletingLastPathComponent()
        var url = dir.appendingPathComponent("\(base) (edited).png")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path), url != savedCopy {
            url = dir.appendingPathComponent("\(base) (edited \(n)).png")
            n += 1
        }
        return url
    }
    private var savedCopy: URL?
    private var savedRevision = 0

    /// Saves changes made since the last save and returns the file that now holds the image.
    /// Returns nil when the save failed; the user has been told and the window stays open.
    @discardableResult
    func saveEdits() -> URL? {
        guard review == nil else { return nil }
        guard !canvas.redactionPending else { NSSound.beep(); return nil }
        canvas.commitText()
        guard doc.revision != savedRevision else { return savedCopy ?? fileURL }
        guard let image = flattened() else {
            Alerts.show("Yapshot couldn't render this image", "Your edits are still open. Try Save a Copy (⌘S).",
                        in: window)
            return nil
        }
        var url = outputURL
        do {
            try Output.write(image, to: url, dpi: doc.dpi)
        } catch {
            // A read-only folder (a mounted disk image, a locked folder): fall back to the screenshots folder.
            let fallback = settings.newCaptureURL()
            do {
                try Output.write(image, to: fallback, dpi: doc.dpi)
                url = fallback
            } catch {
                Alerts.show("Yapshot couldn't save this image", error: error, in: window)
                return nil
            }
        }
        savedRevision = doc.revision
        if !ownsFile || url != fileURL { savedCopy = url }
        refresh()
        return url
    }

    func escape() {
        guard !canvas.isEditingText, window?.attachedSheet == nil else { return }
        if isReviewing { discardReview() }
        else { finish(copyImage: true) }
    }

    /// Esc, Return, ⌘C, ⇧⌘C: save edits, copy the image or its path, close.
    func finish(copyImage: Bool, copyPath: Bool = false) {
        guard !finished, let url = saveEdits() else { return }
        finished = true
        if copyImage, !copy(savedAt: url) {
            finished = false
            Alerts.show("Yapshot couldn't copy the image", "It is saved at \(url.path).", in: window)
            return
        }
        if copyPath { Output.copyPath(url) }
        window?.close()
    }

    /// Copies the image `saveEdits` just saved at `url` without rendering and encoding it again: an
    /// unedited capture copies the bytes it was captured with, and a PNG Yapshot saved copies that
    /// file. An opened original may be another format, so it is rendered.
    private func copy(savedAt url: URL) -> Bool {
        if savedRevision == 0, let png = capturePNG { return Output.copy(png: png, fileURL: url, to: clipboard) }
        if ownsFile || url == savedCopy, let png = try? Data(contentsOf: url) { return Output.copy(png: png, fileURL: url, to: clipboard) }
        return flattened().map { Output.copy($0, fileURL: url, dpi: doc.dpi, to: clipboard) } ?? false
    }

    /// The close button: discard unsaved edits only after asking.
    func closeAsking() {
        guard review == nil else { return discardReview() }
        canvas.commitText()
        guard doc.revision != savedRevision, doc.isEdited || savedRevision != 0, let window else {
            finished = true
            self.window?.close()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Keep your annotations?"
        alert.informativeText = ownsFile ? "The capture is already saved; this only affects your edits."
            : "Edits are saved as a copy next to the original."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] r in
            guard let self else { return }
            switch r {
            case .alertFirstButtonReturn: if self.saveEdits() == nil { return }
            case .alertSecondButtonReturn:
                // Discard: put an owned capture back to the clean original if a drag-out saved marks.
                if self.ownsFile, self.savedRevision != 0 {
                    try? Output.write(self.doc.image, to: self.fileURL, dpi: self.doc.dpi)
                }
            default: return
            }
            self.finished = true
            self.window?.close()
        }
    }

    /// ⌘⌫: a capture you didn't want goes to the Trash (recoverable). An opened image is never trashed;
    /// only Yapshot's edited copy of it is.
    func trashCapture() {
        guard review == nil else { return discardReview() }
        canvas.commitText()
        guard let window else { return }
        let target = ownsFile ? fileURL : savedCopy
        let alert = NSAlert()
        alert.messageText = target == nil ? "Discard your annotations?" : "Move \(target!.lastPathComponent) to the Trash?"
        alert.informativeText = ownsFile ? "The capture is removed from your screenshots folder. You can restore it from the Trash."
            : "The original image is not touched."
        alert.addButton(withTitle: target == nil ? "Discard" : "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] r in
            guard let self, r == .alertFirstButtonReturn else { return }
            if let target {
                do { try FileManager.default.trashItem(at: target, resultingItemURL: nil) } catch {
                    Alerts.show("Yapshot couldn't move \(target.lastPathComponent) to the Trash", error: error, in: window)
                    return
                }
            }
            self.finished = true
            self.window?.close()
        }
    }

    func saveCopy() {
        guard review == nil else { return }
        guard !canvas.redactionPending else { NSSound.beep(); return }
        guard let window, let image = flattened() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = fileURL.lastPathComponent
        panel.beginSheetModal(for: window) { [doc] r in
            guard r == .OK, let url = panel.url else { return }
            do { try Output.write(image, to: url, dpi: doc.dpi) } catch {
                Alerts.show("Yapshot couldn't save \(url.lastPathComponent)", error: error, in: window)
            }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isReviewing { discardReview(); return false }
        if finished || doc.revision == savedRevision { return true }
        closeAsking()
        return false
    }

    func windowWillClose(_ notification: Notification) {
        review?.discard()
        finished = true
        onClose?(self)
    }
}

/// One color in the toolbar: a dot with a thin edge, so white shows on a light toolbar, and a ring
/// around it when it is the current color. Drawn, so both follow light and dark mode.
final class ColorSwatch: NSButton {
    let color: NSColor
    var isChosen = false { didSet { needsDisplay = true; setAccessibilityValue(isChosen ? "Selected" : nil) } }

    init(color: NSColor, target: AnyObject, action: Selector) {
        self.color = color
        super.init(frame: .zero)
        self.target = target
        self.action = action
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        widthAnchor.constraint(equalToConstant: 24).isActive = true
        heightAnchor.constraint(equalToConstant: 24).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let dot = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
        color.setFill()
        dot.fill()
        NSColor.labelColor.withAlphaComponent(0.22).setStroke()
        let edge = NSBezierPath(ovalIn: bounds.insetBy(dx: 4.5, dy: 4.5))
        edge.lineWidth = 1
        edge.stroke()
        guard isChosen else { return }
        NSColor.labelColor.setStroke()
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
        ring.lineWidth = 2
        ring.stroke()
    }
}

/// The tool picker, reporting which segment the pointer is on, even while another app is active.
final class ToolControl: NSSegmentedControl {
    var onHover: ((Int?) -> Void)?
    private(set) var hovered: Int? { didSet { if hovered != oldValue { onHover?(hovered) } } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }
    override func mouseMoved(with e: NSEvent) { track(e) }
    override func mouseEntered(with e: NSEvent) { track(e) }
    override func mouseExited(with e: NSEvent) { hovered = nil }
    override func mouseDown(with e: NSEvent) {
        hovered = nil
        super.mouseDown(with: e)
    }
    private func track(_ e: NSEvent) {
        let x = convert(e.locationInWindow, from: nil).x
        hovered = bounds.width > 0 && segmentCount > 0 ? min(segmentCount - 1, max(0, Int(x / (bounds.width / CGFloat(segmentCount))))) : nil
    }
}

/// A small dark label: the tool's name and, in a key cap, its key.
final class HoverLabel: NSView {
    private let title = NSTextField(labelWithString: "")
    private let key = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.92).cgColor
        layer?.cornerRadius = 6
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.textColor = .white
        key.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
        key.textColor = .white
        key.alignment = .center
        key.wantsLayer = true
        key.layer?.borderColor = NSColor(white: 1, alpha: 0.5).cgColor
        key.layer?.borderWidth = 1
        key.layer?.cornerRadius = 4
        let row = NSStackView(views: [title, key])
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            key.widthAnchor.constraint(greaterThanOrEqualToConstant: 20),
        ])
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The key alone, or the name and the key.
    func set(title t: String?, key k: String) {
        title.stringValue = t ?? ""
        title.isHidden = t == nil
        key.stringValue = k
        layoutSubtreeIfNeeded()
    }
}

private final class EditorBackground: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
}

final class EditorWindow: NSPanel {
    weak var controller: EditorWindowController?
    override func cancelOperation(_ sender: Any?) {
        controller?.escape()
    }
    override func keyDown(with e: NSEvent) {
        if controller?.handleKey(e) != true { super.keyDown(with: e) }
    }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        // While a label is being typed, plain keys (Return included) belong to the text field.
        if controller?.canvas.isEditingText == true, !e.modifierFlags.contains(.command) { return false }
        if e.modifierFlags.contains(.command), controller?.handleKey(e) == true { return true }
        return super.performKeyEquivalent(with: e)
    }
}

/// Drag the finished PNG into another app: a chat, a terminal running Claude Code, Finder.
final class DragOutButton: NSButton, NSDraggingSource {
    weak var controller: EditorWindowController?
    init(controller: EditorWindowController) {
        self.controller = controller
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: "hand.draw", accessibilityDescription: "Drag the image out")
        image = image?.withSymbolConfiguration(.init(paletteColors: [.labelColor]))
        bezelStyle = .texturedRounded
        toolTip = "Drag the image into another app"
    }
    required init?(coder: NSCoder) { fatalError() }

    /// An open hand says the image can be picked up.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDown(with e: NSEvent) {
        guard let c = controller, let url = c.saveEdits() else { return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: NSWorkspace.shared.icon(forFile: url.path))
        beginDraggingSession(with: [item], event: e, source: self)
    }
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { .copy }
    /// Back from a drag over this button: the open hand again, not the drag's cursor.
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) {
        window?.invalidateCursorRects(for: self)
    }
}

enum Output {
    static func write(_ image: CGImage, to url: URL, dpi: CGFloat) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = Renderer.pngData(image, dpi: dpi) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "The image couldn't be encoded as PNG."])
        }
        try data.write(to: url, options: .atomic)
    }

    /// Moves a finished PNG (a fresh capture) to `url`, making its folder if needed.
    static func place(_ file: URL, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: file, to: url)
    }

    /// One clipboard item with PNG data, a TIFF made only if an app asks for it, and the file.
    /// Terminals such as Claude Code paste the image with Ctrl+V; Finder and chat apps get the file.
    /// Returns false when nothing was copied.
    @discardableResult
    static func copy(_ image: CGImage, fileURL: URL, dpi: CGFloat, to pb: NSPasteboard = .general) -> Bool {
        guard let png = Renderer.pngData(image, dpi: dpi) else { return false }
        return copy(png: png, fileURL: fileURL, to: pb)
    }

    /// The same, from PNG data already in hand.
    @discardableResult
    static func copy(png: Data, fileURL: URL) -> Bool {
        copy(png: png, fileURL: fileURL, to: .general)
    }

    static func copy(png: Data, fileURL: URL, to pb: NSPasteboard) -> Bool {
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setDataProvider(TIFFProvider(png: png), forTypes: [.tiff])
        item.setString(fileURL.absoluteString, forType: .fileURL)
        pb.clearContents()
        let ok = pb.writeObjects([item])
        if ok, pb.name == .general { onCopied(fileURL, png, pb.changeCount) }
        return ok
    }

    /// Every screenshot put on the clipboard, with the pasteboard's change count right after, so
    /// the paste picker can list it and tell whether the clipboard still holds it.
    static var onCopied: (URL, Data, Int) -> Void = { _, _, _ in }

    /// The path as text, for pasting into a terminal prompt.
    static func copyPath(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }
}

/// Builds TIFF on demand for older apps that don't read PNG from the clipboard.
private final class TIFFProvider: NSObject, NSPasteboardItemDataProvider {
    let png: Data
    init(png: Data) { self.png = png }
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if let tiff = NSBitmapImageRep(data: png)?.tiffRepresentation(using: .lzw, factor: 0) {
            item.setData(tiff, forType: .tiff)
        }
    }
}
