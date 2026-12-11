import AppKit

/// Shown only for the current approval. Dropping an app doesn't mean the switch is on.
final class PermissionDragIcon: NSObject {
    private var panel: NSPanel?
    private var onCancel: (() -> Void)?

    func show(beside screen: NSScreen?, onCancel: @escaping () -> Void) {
        dismiss()
        let url = Bundle.main.bundleURL
        guard url.pathExtension == "app" else { return }
        let settings = Self.settingsFrame()
        let display = settings.flatMap { frame in
            NSScreen.screens.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }
        }
        guard let bounds = (display ?? screen ?? NSScreen.main)?.visibleFrame.insetBy(dx: 12, dy: 12) else { return }
        let size = CGSize(width: 108, height: 106)
        let x = settings.map { $0.maxX + 10 + size.width <= bounds.maxX ? $0.maxX + 10 : $0.minX - size.width - 10 }
        let y = (settings?.midY ?? bounds.midY) - size.height / 2
        let origin = CGPoint(x: max(bounds.minX, min(x ?? bounds.maxX, bounds.maxX - size.width)),
                             y: max(bounds.minY, min(y, bounds.maxY - size.height)))
        let panel = NSPanel(contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        panel.isMovableByWindowBackground = true
        let card = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        card.material = .popover
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = 16
        card.layer?.masksToBounds = true
        panel.contentView = card

        let icon = DragSource(frame: CGRect(x: 24, y: 25, width: 60, height: 60))
        icon.image = NSWorkspace.shared.icon(forFile: url.path)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.toolTip = "Drag Yapshot into the permission list in System Settings"
        icon.setAccessibilityLabel("Drag Yapshot into System Settings")
        card.addSubview(icon)
        let label = NSTextField(labelWithString: "Drag Yapshot")
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.alignment = .center
        label.frame = CGRect(x: 2, y: 9, width: 104, height: 16)
        card.addSubview(label)
        let cancel = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Back to setup")!,
                              target: self, action: #selector(cancelClicked))
        cancel.isBordered = false
        cancel.contentTintColor = .secondaryLabelColor
        cancel.frame = CGRect(x: 80, y: 79, width: 24, height: 24)
        cancel.toolTip = "Back to setup"
        card.addSubview(cancel)
        self.onCancel = onCancel
        self.panel = panel
        panel.orderFrontRegardless()
    }

    func dismiss() {
        panel?.orderOut(nil)
        panel = nil
        onCancel = nil
    }

    @objc private func cancelClicked() {
        let callback = onCancel
        dismiss()
        callback?()
    }

    private static func settingsFrame() -> CGRect? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
            .first?.processIdentifier, let top = NSScreen.screens.first?.frame.maxY,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[CFString: Any]] else { return nil }
        for w in windows where w[kCGWindowOwnerPID] as? pid_t == pid && w[kCGWindowLayer] as? Int == 0 {
            guard let dict = w[kCGWindowBounds] as? NSDictionary, let r = CGRect(dictionaryRepresentation: dict),
                  r.width > 400, r.height > 300 else { continue }
            return CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height)
        }
        return nil
    }

    private final class DragSource: NSImageView, NSDraggingSource {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) {
            let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
            item.setDraggingFrame(bounds, contents: image)
            beginDraggingSession(with: [item], event: event, source: self)
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? .copy : []
        }
    }
}
