import AppKit
import AVFoundation

/// Keep framing separate from taking a photo or starting a recording.
@MainActor
final class PhonePreview: NSPanel, NSWindowDelegate {
    private let picture = NSView(frame: NSRect(x: 0, y: 62, width: 640, height: 360))
    private let status = NSTextField(labelWithString: "Connecting to iPhone…")
    private let action = NSButton()
    private let cancel = NSButton()
    private weak var capture: PhoneCapture?

    init(_ capture: PhoneCapture) {
        self.capture = capture
        super.init(contentRect: NSRect(x: 0, y: 0, width: 640, height: 422),
                   styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        title = capture.video ? "iPhone Video" : "iPhone Photo"
        delegate = self
        picture.wantsLayer = true
        picture.layer?.backgroundColor = NSColor.black.cgColor
        contentView?.addSubview(picture)
        status.frame = NSRect(x: 18, y: 21, width: 345, height: 20)
        status.textColor = .secondaryLabelColor
        contentView?.addSubview(status)
        for button in [action, cancel] {
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.target = self
            contentView?.addSubview(button)
        }
        cancel.frame = NSRect(x: 382, y: 12, width: 105, height: 38)
        cancel.title = "Cancel"
        cancel.keyEquivalent = "\u{1b}"
        cancel.action = #selector(cancelPreview)
        action.frame = NSRect(x: 487, y: 12, width: 139, height: 38)
        action.title = capture.video ? "Record" : "Take Photo"
        action.image = NSImage(systemSymbolName: capture.video ? "record.circle" : "camera.fill", accessibilityDescription: nil)
        action.imagePosition = .imageLeading
        action.bezelColor = capture.video ? .systemRed : .controlAccentColor
        action.action = #selector(confirm)
        action.isEnabled = false
        center()
    }

    func show(_ layer: AVCaptureVideoPreviewLayer) {
        layer.videoGravity = .resizeAspect
        layer.frame = picture.bounds
        picture.layer?.addSublayer(layer)
    }

    func ready() {
        status.stringValue = capture?.video == true ? "Silent video · Saves and copies when stopped" : "Photo copies to the clipboard"
        action.isEnabled = true
    }

    func busy(_ message: String) {
        status.stringValue = message
        action.isEnabled = false
        cancel.isHidden = true
    }

    func recording() {
        status.stringValue = "Recording · No audio"
        status.textColor = .systemRed
        action.title = "Stop"
        action.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: nil)
        action.action = #selector(cancelPreview)
        action.isEnabled = true
    }

    @objc private func confirm() { capture?.confirm() }
    @objc private func cancelPreview() { capture?.stop() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { capture?.stop(); return false }
}
