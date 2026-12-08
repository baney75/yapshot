import AppKit
import CoreGraphics
import ShotateCore

/// A crisp System-Settings-row pill carrying Yapshot's `.app` bundle URL so the user can drag
/// Yapshot straight into a macOS Privacy & Security list.
final class YapshotDragTileView: NSView, NSDraggingSource {
    let url: URL
    private let compact: Bool
    private var mouseDownEvent: NSEvent?
    private var dragging = false

    init(url: URL, compact: Bool = false) {
        self.url = url
        self.compact = compact
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Drag Yapshot into System Settings")
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        layer?.cornerRadius = 9
        layer?.borderWidth = 1
        updateColors()

        let iconSize: CGFloat = compact ? 22 : 28
        let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: url.path))
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: iconSize),
            icon.heightAnchor.constraint(equalToConstant: iconSize),
        ])

        var appName = FileManager.default.displayName(atPath: url.path)
        if appName.lowercased().hasSuffix(".app") {
            appName = String(appName.dropLast(4))
        }
        let name = NSTextField(labelWithString: appName.isEmpty ? "Yapshot" : appName)
        name.font = .systemFont(ofSize: compact ? 12 : 13, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail

        let hint = NSTextField(labelWithString: "Drag")
        hint.font = .systemFont(ofSize: 11, weight: .medium)
        hint.textColor = .secondaryLabelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [icon, name, spacer, hint])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = compact ? 8 : 10
        row.edgeInsets = NSEdgeInsets(top: compact ? 5 : 7, left: compact ? 9 : 11, bottom: compact ? 5 : 7, right: compact ? 9 : 11)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: compact ? 36 : 44),
        ])
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.92).cgColor
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, let down = mouseDownEvent else { return }
        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        guard hypot(dx, dy) >= 3 else { return }
        dragging = true

        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let snapshot = renderSnapshot()
        item.setDraggingFrame(bounds, contents: snapshot)
        let session = beginDraggingSession(with: [item], event: down, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownEvent = nil
        dragging = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = false
        mouseDownEvent = nil
    }

    private func renderSnapshot() -> NSImage {
        let rep = bitmapImageRepForCachingDisplay(in: bounds)
        if let rep {
            cacheDisplay(in: bounds, to: rep)
            let img = NSImage(size: bounds.size)
            img.addRepresentation(rep)
            return img
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

/// Non-activating floating panel so dragging Yapshot into System Settings never steals focus from Settings.
private final class FloatingGuidePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Floating drag-into-System-Settings guide for Screen Recording and Accessibility.
///
/// Opens the target System Settings pane with cold-launch retries, docks beside System Settings,
/// automatically hides during Touch ID or password sheets, and either auto-closes when Accessibility
/// is granted or offers a direct Relaunch button for Screen Recording.
final class PermissionDragHelper: NSObject, NSWindowDelegate {
    static let shared = PermissionDragHelper()

    private var panel: FloatingGuidePanel?
    private var kind: PermissionKind?
    private var phase: PermissionGuidePhase = .closed
    private var dismissed = false
    private var userMoved = false
    private var ignoreNextMove = false
    private var timer: Timer?
    private var retryWorkItems: [DispatchWorkItem] = []
    private var onGranted: (() -> Void)?

    private var titleLabel: NSTextField?
    private var bodyLabel: NSTextField?
    private var tileHolder: NSView?
    private var doneRow: NSView?
    private var relaunchButton: NSButton?

    private static let panelWidth: CGFloat = 268

    func begin(for kind: PermissionKind, onGranted: (() -> Void)? = nil) {
        stop()
        self.kind = kind
        self.onGranted = onGranted
        self.dismissed = false
        self.userMoved = false
        self.phase = .waiting

        openSettingsWithColdLaunchRetries(for: kind)
        buildPanel(for: kind)

        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.tick()
        }
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        for item in retryWorkItems { item.cancel() }
        retryWorkItems.removeAll()
        panel?.orderOut(nil)
        panel = nil
        kind = nil
        phase = .closed
        onGranted = nil
    }

    /// Cold-launching System Settings on macOS frequently drops deep-link anchors; re-open at +0.45s and +1.25s.
    private func openSettingsWithColdLaunchRetries(for kind: PermissionKind) {
        guard let url = URL(string: kind.settingsURLString) else { return }
        let alreadyOpen = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").isEmpty
        NSWorkspace.shared.open(url)
        let delays: [TimeInterval] = alreadyOpen ? [0.35] : [0.45, 1.25]
        for delay in delays {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.phase != .closed, !self.dismissed else { return }
                NSWorkspace.shared.open(url)
            }
            retryWorkItems.append(work)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func buildPanel(for kind: PermissionKind) {
        let ver = ProcessInfo.processInfo.operatingSystemVersion
        let protected = PermissionGuide.isProtectedMode(major: ver.majorVersion, minor: ver.minorVersion)
        let listName = PermissionGuide.listName(for: kind, major: ver.majorVersion, minor: ver.minorVersion)
        let dragURL = PermissionGuide.dragBundleURL(Bundle.main.bundleURL)

        let p = FloatingGuidePanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.delegate = self

        let root = NSVisualEffectView()
        root.material = .hudWindow
        root.state = .active
        root.blendingMode = .behindWindow
        root.wantsLayer = true
        root.layer?.cornerRadius = 14
        root.layer?.masksToBounds = true
        root.layer?.borderWidth = 1
        root.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor

        let title = NSTextField(labelWithString: kind == .screenRecording ? "Allow Screen Recording" : "Allow Accessibility")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel = title

        let close = NSButton(title: "", target: self, action: #selector(dismissClicked))
        close.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")
        close.isBordered = false
        close.contentTintColor = .secondaryLabelColor
        close.setContentHuggingPriority(.required, for: .horizontal)

        let header = NSStackView(views: [title, NSView(), close])
        header.orientation = .horizontal
        header.alignment = .centerY

        let instructions: String
        if protected {
            instructions = kind == .screenRecording
                ? "Click + under \(listName), choose Yapshot in Applications, switch it on, then click Relaunch."
                : "Click + under \(listName), choose Yapshot in Applications, then switch it on."
        } else if dragURL != nil {
            instructions = kind == .screenRecording
                ? "Drag Yapshot below into \(listName) (or switch it on), then click Relaunch."
                : "Drag Yapshot below into \(listName) (or switch it on). This guide closes by itself."
        } else {
            instructions = kind == .screenRecording
                ? "Turn Yapshot on in \(listName), then click Relaunch."
                : "Turn Yapshot on in \(listName). This guide closes by itself."
        }

        let body = NSTextField(wrappingLabelWithString: instructions)
        body.font = .systemFont(ofSize: 12)
        body.textColor = .secondaryLabelColor
        body.preferredMaxLayoutWidth = Self.panelWidth - 32
        bodyLabel = body

        var views: [NSView] = [header, body]

        if !protected, let dragURL {
            let tile = YapshotDragTileView(url: dragURL)
            tileHolder = tile
            views.append(tile)
        } else {
            tileHolder = nil
        }

        if kind.requiresRelaunch {
            let relaunch = NSButton(title: "Relaunch Yapshot", target: self, action: #selector(relaunchClicked))
            relaunch.bezelStyle = .rounded
            relaunch.bezelColor = .controlAccentColor
            relaunchButton = relaunch
            views.append(relaunch)
        } else {
            relaunchButton = nil
        }

        let check = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Allowed")!)
        check.contentTintColor = .systemGreen
        check.symbolConfiguration = .init(pointSize: 16, weight: .semibold)
        let doneText = NSTextField(labelWithString: "Yapshot is allowed.")
        doneText.font = .systemFont(ofSize: 12, weight: .semibold)
        let done = NSStackView(views: [check, doneText])
        done.orientation = .horizontal
        done.spacing = 6
        done.isHidden = true
        doneRow = done
        views.append(done)

        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: Self.panelWidth),
        ])
        for v in views where v !== done {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        }

        p.contentView = root
        root.layoutSubtreeIfNeeded()
        p.setContentSize(NSSize(width: Self.panelWidth, height: root.fittingSize.height))
        panel = p
    }

    private func tick() {
        guard let kind, let panel else { return }
        let granted: Bool = switch kind {
        case .screenRecording: ScreenRecording.isGranted
        case .accessibility: AXIsProcessTrusted()
        }

        let snap = readWindowSnapshot()
        let next = PermissionGuide.nextPhase(
            current: phase,
            granted: granted,
            hasSettings: snap.settingsFrame != nil,
            modalOpen: snap.modalOpen,
            dismissed: dismissed
        )

        if next == .closed {
            stop()
            return
        }

        if next == .done {
            if phase != .done {
                phase = .done
                tileHolder?.isHidden = true
                relaunchButton?.isHidden = true
                bodyLabel?.isHidden = true
                doneRow?.isHidden = false
                refitPanelHeight()
                if !panel.isVisible {
                    panel.orderFrontRegardless()
                }
                let callback = onGranted
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    self?.stop()
                    NSApp.activate(ignoringOtherApps: true)
                    callback?()
                }
            }
            return
        }

        phase = next
        if next == .waiting {
            if panel.isVisible {
                panel.orderOut(nil)
            }
            return
        }

        if !userMoved, let cgSettings = snap.settingsFrame {
            let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 900
            let settingsRect = PermissionGuide.appKitRect(fromCG: cgSettings, primaryHeight: primaryHeight)
            let screens = NSScreen.screens.map(\.visibleFrame)
            let ver = ProcessInfo.processInfo.operatingSystemVersion
            let protected = PermissionGuide.isProtectedMode(major: ver.majorVersion, minor: ver.minorVersion)
            let target = PermissionGuide.panelFrame(
                beside: settingsRect,
                screens: screens,
                size: panel.frame.size,
                protectedMode: protected
            )
            if abs(panel.frame.origin.x - target.origin.x) > 1 || abs(panel.frame.origin.y - target.origin.y) > 1 {
                ignoreNextMove = true
                panel.setFrameOrigin(target.origin)
            }
        }

        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    private func refitPanelHeight() {
        guard let panel, let root = panel.contentView else { return }
        root.layoutSubtreeIfNeeded()
        let h = root.fittingSize.height
        var frame = panel.frame
        frame.origin.y += frame.height - h
        frame.size.height = h
        ignoreNextMove = true
        panel.setFrame(frame, display: true)
    }

    private func readWindowSnapshot() -> WindowSnapshot {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return WindowSnapshot(settingsFrame: nil, modalOpen: false)
        }
        let entries: [WindowEntry] = list.compactMap { info in
            guard let owner = info[kCGWindowOwnerName as String] as? String,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict) else {
                return nil
            }
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1
            return WindowEntry(owner: owner, layer: layer, frame: rect, onScreen: true, alpha: alpha)
        }
        return PermissionGuide.analyzeWindows(entries)
    }

    func windowDidMove(_ notification: Notification) {
        if ignoreNextMove {
            ignoreNextMove = false
            return
        }
        userMoved = true
    }

    @objc private func dismissClicked() {
        dismissed = true
        stop()
    }

    @objc private func relaunchClicked() {
        stop()
        ScreenRecording.relaunch()
    }
}
