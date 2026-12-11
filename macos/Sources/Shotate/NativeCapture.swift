import AppKit
import ScreenCaptureKit
import ShotateCore

/// Yapshot's own capture. On recent macOS the screencapture tool takes 0.4 to 3 s to write even a small
/// region, while ScreenCaptureKit returns a screen in milliseconds. Area and window capture freeze
/// every screen when the shortcut is pressed, so letting go of the mouse only crops.
@available(macOS 14.0, *)
enum NativeCapture {
    enum Result {
        case image(CGImage, dpi: CGFloat)
        case cancelled
        /// ScreenCaptureKit failed before the user picked anything; the caller can fall back.
        case failed
    }

    /// Calls back on main, once. A pre-picker watchdog prevents ScreenCaptureKit stalls from leaving
    /// capture locked up.
    static func run(_ mode: CaptureMode, completion: @escaping (Result) -> Void) {
        var finished = false
        let deliver: @MainActor (Result) -> Void = { result in
            guard !finished else { return }
            finished = true
            completion(result)
        }
        var pickerShown = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
            MainActor.assumeIsolated {
                guard !finished, !pickerShown else { return }
                NSLog("Yapshot: ScreenCaptureKit timed out before the picker opened")
                deliver(.failed)
            }
        }
        Task { @MainActor in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard !finished else { return }
                if mode == .screen {
                    // screencapture -m: the main display.
                    guard let screen = NSScreen.screens.first, let display = display(for: screen, in: content) else {
                        return deliver(.failed)
                    }
                    let image = try await capture(display, in: content)
                    return deliver(.image(image, dpi: 72 * screen.backingScaleFactor))
                }
                guard let (choice, shots, windows) = try await pick(content, windowMode: mode == .window, onShown: {
                    pickerShown = true
                }) else {
                    return deliver(.failed)
                }
                switch choice {
                case nil:
                    deliver(.cancelled)
                case let .area(screen, rect)?:
                    guard let (s, image) = shots.first(where: { $0.0 === screen }) else { return deliver(.cancelled) }
                    let scale = s.backingScaleFactor
                    let pixels = CaptureGeometry.pixelRect(of: rect, screenFrame: s.frame, scale: scale)
                    guard let crop = image.cropping(to: pixels) else { return deliver(.cancelled) }
                    deliver(.image(crop, dpi: 72 * scale))
                case let .window(id)?:
                    guard let w = windows.first(where: { $0.id == id }) else { return deliver(.cancelled) }
                    Task { @MainActor in
                        do {
                            let (image, scale) = try await capture(w.window)
                            deliver(.image(image, dpi: 72 * scale))
                        } catch {
                            NSLog("Yapshot: window capture: %@", error.localizedDescription)
                            deliver(.cancelled)
                        }
                    }
                }
            } catch {
                NSLog("Yapshot: ScreenCaptureKit: %@", error.localizedDescription)
                deliver(.failed)
            }
        }
    }

    enum Pick {
        case chosen(RecordTarget)
        case cancelled
        case failed
    }

    /// For recording: the same picker, but it answers with what to record instead of an image. A
    /// picked window gives the part of its frame on the screen that shows most of it, or with `app`
    /// (click a window; Space doesn't switch to dragging) that window's app. Calls back on main.
    static func pickToRecord(app: Bool, completion: @escaping (Pick) -> Void) {
        var finished = false
        let deliver: @MainActor (Pick) -> Void = { result in
            guard !finished else { return }
            finished = true
            completion(result)
        }
        var pickerShown = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
            MainActor.assumeIsolated {
                guard !finished, !pickerShown else { return }
                NSLog("Yapshot: ScreenCaptureKit timed out before the record picker opened")
                deliver(.failed)
            }
        }
        Task { @MainActor in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard !finished else { return }
                guard let (choice, shots, windows) = try await pick(content, windowMode: app, toggles: !app, onShown: {
                    pickerShown = true
                }) else {
                    return deliver(.failed)
                }
                switch choice {
                case nil:
                    deliver(.cancelled)
                case let .area(screen, rect)?:
                    deliver(.chosen(.area(rect, screen)))
                case let .window(id)?:
                    guard let w = windows.first(where: { $0.id == id }),
                          let screen = shots.map(\.0).max(by: { area(w.frame.intersection($0.frame)) < area(w.frame.intersection($1.frame)) })
                    else { return deliver(.cancelled) }
                    if app {
                        guard let pid = w.window.owningApplication?.processID else { return deliver(.cancelled) }
                        return deliver(.chosen(.app(pid, screen)))
                    }
                    let rect = w.frame.intersection(screen.frame)
                    deliver(rect.width >= 2 && rect.height >= 2 ? .chosen(.area(rect, screen)) : .cancelled)
                }
            } catch {
                NSLog("Yapshot: ScreenCaptureKit: %@", error.localizedDescription)
                deliver(.failed)
            }
        }
    }

    private static func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }

    /// Freezes every screen and shows the picker over them until something is chosen or it is
    /// cancelled. Nil when ScreenCaptureKit returned no screens.
    @MainActor
    private static func pick(_ content: SCShareableContent, windowMode: Bool, toggles: Bool = true,
                             onShown: () -> Void = {}) async throws
        -> (choice: Picker.Choice?, shots: [(NSScreen, CGImage)], windows: [PickableWindow])? {
        let frozen = try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
            for (i, screen) in NSScreen.screens.enumerated() {
                guard let display = display(for: screen, in: content) else { continue }
                group.addTask { (i, try await capture(display, in: content)) }
            }
            var images: [Int: CGImage] = [:]
            for try await (i, image) in group { images[i] = image }
            return images
        }
        let shots = NSScreen.screens.enumerated().compactMap { i, s in frozen[i].map { (s, $0) } }
        guard !shots.isEmpty else { return nil }
        let windows = pickableWindows(content)
        onShown()
        let choice = await withCheckedContinuation { (done: CheckedContinuation<Picker.Choice?, Never>) in
            Picker.show(shots: shots, windows: windows.map { ($0.id, $0.frame) }, windowMode: windowMode, toggles: toggles) {
                done.resume(returning: $0)
            }
        }
        return (choice, shots, windows)
    }

    static func display(for screen: NSScreen, in content: SCShareableContent) -> SCDisplay? {
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        return content.displays.first { $0.displayID == id }
    }

    /// The whole display at full resolution, without the cursor, and without the bar and outline of
    /// a recording in progress.
    static func capture(_ display: SCDisplay, in content: SCShareableContent) async throws -> CGImage {
        let overlay = await MainActor.run { Recording.overlayWindowIDs }
        let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { overlay.contains($0.windowID) })
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration(for: filter))
    }

    /// One window on its own, without its shadow (screencapture -W -o), and its pixels per point.
    static func capture(_ window: SCWindow) async throws -> (CGImage, CGFloat) {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = configuration(for: filter)
        config.ignoreShadowsSingleWindow = true
        return (try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
                CGFloat(filter.pointPixelScale))
    }

    private static func configuration(for filter: SCContentFilter) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int((filter.contentRect.width * scale).rounded())
        config.height = Int((filter.contentRect.height * scale).rounded())
        config.showsCursor = false
        config.captureResolution = .best
        return config
    }

    struct PickableWindow {
        let id: CGWindowID
        /// In AppKit global coordinates (bottom-left origin).
        let frame: CGRect
        let window: SCWindow
    }

    /// Windows screencapture -W could pick (app windows, panels, the Dock, the menu bar), frontmost
    /// first: ScreenCaptureKit doesn't promise an order; the window server list does. Full-screen
    /// windows above the normal level are skipped, since they are overlays that would hide every
    /// window under them.
    private static func pickableWindows(_ content: SCShareableContent) -> [PickableWindow] {
        let byID = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[CFString: Any]] ?? []
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        // Screens in window-server coordinates (top-left origin), to spot full-screen overlays.
        let screens = NSScreen.screens.map { CGRect(x: $0.frame.minX, y: top - $0.frame.maxY,
                                                     width: $0.frame.width, height: $0.frame.height) }
        return info.compactMap { w in
            guard let layer = w[kCGWindowLayer] as? Int, layer >= 0, layer < Int(CGWindowLevelForKey(.screenSaverWindow)),
                  (w[kCGWindowAlpha] as? Double ?? 1) > 0,
                  let id = w[kCGWindowNumber] as? CGWindowID, let sc = byID[id],
                  let dict = w[kCGWindowBounds] as? NSDictionary, let r = CGRect(dictionaryRepresentation: dict),
                  r.width >= 8, r.height >= 8 else { return nil }
            if layer != 0, screens.contains(where: { r.contains($0) }) { return nil }
            return PickableWindow(id: id, frame: CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height),
                                  window: sc)
        }
    }
}

/// The window server's switch that lets a background app set the cursor. Private, but unchanged
/// since Mac OS X 10.5; without it the crosshair waits for the first mouse move. Looked up at run
/// time, so a macOS without it only loses the early crosshair.
enum BackgroundCursor {
    private typealias DefaultConnection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    /// On while the picker is up, so the crosshair shows at once; off again after, so Yapshot
    /// never sets the cursor over the app you're using.
    static func set(_ on: Bool) {
        guard let conn = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_CGSDefaultConnection"),
              let prop = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSSetConnectionProperty") else { return }
        let cid = unsafeBitCast(conn, to: DefaultConnection.self)()
        let err = unsafeBitCast(prop, to: SetProperty.self)(cid, cid, "SetsCursorInBackground" as CFString,
                                                           on ? kCFBooleanTrue : kCFBooleanFalse)
        if err != 0 { NSLog("Yapshot: SetsCursorInBackground %d failed: %d", on ? 1 : 0, err) }
    }
}

/// The full-screen chooser over the frozen screens: drag out an area, or (in window mode, or after
/// Space) click a window. Esc, a right-click, or pressing a capture/record
/// shortcut again always dismisses it.
final class Picker {
    enum Choice {
        /// In AppKit global coordinates, within `screen`.
        case area(screen: NSScreen, rect: CGRect)
        case window(CGWindowID)
    }

    /// Exercise the real picker without displaying it, capturing the desktop or claiming shortcuts.
    static func checkTopEdge(image: CGImage) -> Bool {
        guard let screen = NSScreen.main else { return false }
        let picker = Picker(windows: [], windowMode: false) { _ in }
        let window = PickerWindow(screen: screen, image: image, picker: picker)
        defer { window.close() }
        guard let content = window.contentView else { return false }
        let visible = screen.visibleFrame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        let point = CGPoint(x: visible.midX, y: visible.maxY - 30)
        // The old instruction bar intercepted clicks here, blocking selection at the top center.
        return content.hitTest(point) === window.overlay
    }

    static var current: Picker?

    private var overlays: [PickerWindow] = []
    /// The frozen screens; a chosen area names one of these.
    private var screens: [NSScreen] = []
    let windows: [(id: CGWindowID, frame: CGRect)]
    var windowMode: Bool
    /// Space switches between dragging an area and clicking a window.
    var toggles = true
    private var session: OverlaySession<Choice>?
    private var escapeToken = 0
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Drag start and current point, in global coordinates, and the screen it started on.
    var dragStart: CGPoint?
    var dragPoint: CGPoint?
    var dragScreen: NSScreen?
    var hovered: CGWindowID?

    /// Cancels an active fullscreen picker if one is on screen. Returns true if one was dismissed.
    @discardableResult
    static func cancelCurrent(reason: OverlaySession<Choice>.DismissReason = .hotkey) -> Bool {
        guard let existing = current else { return false }
        existing.cancel(reason: reason)
        return true
    }

    static func show(shots: [(NSScreen, CGImage)], windows: [(CGWindowID, CGRect)], windowMode: Bool, toggles: Bool = true,
                     done: @escaping (Choice?) -> Void) {
        // Never leak a previous fullscreen overlay if a second picker is requested.
        current?.cancel(reason: .replaced)
        let p = Picker(windows: windows.map { (id: $0.0, frame: $0.1) }, windowMode: windowMode, done: done)
        p.toggles = toggles
        current = p
        p.screens = shots.map(\.0)
        p.overlays = shots.map { PickerWindow(screen: $0.0, image: $0.1, picker: p) }
        p.installDismissGuards()
        p.session?.begin()
        // The overlays take keys without activating Yapshot, so the app being captured keeps its
        // active look and its focus comes back on Esc.
        let mouse = NSEvent.mouseLocation
        for w in p.overlays { w.orderFrontRegardless() }
        (p.overlays.first { $0.frame.contains(mouse) } ?? p.overlays[0]).makeKey()
        p.hover(at: mouse)
        p.refresh()
        // Yapshot stays in the background while you pick, and macOS ignores a background app's
        // cursor until the mouse moves, so the pointer stayed an arrow and nothing said to drag.
        // The window server lets an app opt in to setting it from the background.
        BackgroundCursor.set(true)
        NSCursor.crosshair.set()
        // The window server puts back its own cursor when the overlay arrives under the pointer;
        // set it again once the overlay is there.
        for delay in [0.05, 0.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if Picker.current === p { NSCursor.crosshair.set() }
            }
        }
    }

    private init(windows: [(id: CGWindowID, frame: CGRect)], windowMode: Bool, done: @escaping (Choice?) -> Void) {
        self.windows = windows
        self.windowMode = windowMode
        self.session = OverlaySession<Choice>(
            claimEscape: { [weak self] on in
                guard let self else { return }
                if on {
                    self.escapeToken = Hotkeys.claimEscape { [weak self] in self?.cancel(reason: .escape) }
                } else {
                    Hotkeys.releaseEscape(self.escapeToken)
                    self.escapeToken = 0
                }
            },
            tearDown: { [weak self] in self?.tearDown() },
            completion: done
        )
    }

    private func installDismissGuards() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, Self.isCancelKey(e) else { return e }
            self.cancel(reason: .escape)
            return nil
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard Self.isCancelKey(e) else { return }
            DispatchQueue.main.async { self?.cancel(reason: .escape) }
        }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.activeSpaceDidChangeNotification] {
            let obs = ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.cancel(reason: .systemEvent)
            }
            observers.append((ws, obs))
        }
        let screenObs = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.cancel(reason: .systemEvent)
        }
        observers.append((NotificationCenter.default, screenObs))
    }

    static func isCancelKey(_ e: NSEvent) -> Bool {
        e.keyCode == 53 || (e.modifierFlags.contains(.command) && e.charactersIgnoringModifiers == ".")
    }

    /// The dragged rectangle, kept on the screen where the drag started and snapped to its pixels.
    var selection: CGRect? {
        guard let a = dragStart, let b = dragPoint, let s = dragScreen else { return nil }
        let scale = s.backingScaleFactor
        func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        let r = CGRect(x: snap(min(a.x, b.x)), y: snap(min(a.y, b.y)),
                       width: snap(abs(a.x - b.x)), height: snap(abs(a.y - b.y))).intersection(s.frame)
        return r.isNull ? nil : r
    }

    var hoveredFrame: CGRect? { windows.first { $0.id == hovered }?.frame }

    func hover(at p: CGPoint) {
        let id = windows.first { $0.frame.contains(p) }?.id
        if id != hovered { hovered = id; refresh() }
    }

    func mouseDown(at p: CGPoint) {
        guard !windowMode else { return }
        dragScreen = screens.first { NSMouseInRect(p, $0.frame, false) } ?? screens.first
        dragStart = p
        dragPoint = p
        refresh()
    }

    func mouseDragged(to p: CGPoint) {
        guard dragStart != nil else { return }
        dragPoint = p
        refresh()
    }

    func mouseUp(at p: CGPoint) {
        if windowMode {
            hover(at: p)
            if let id = hovered { finish(.window(id)) }
            return
        }
        guard dragStart != nil else { return }
        dragPoint = p
        // A click without a drag picks nothing, like screencapture; start over.
        if let r = selection, let s = dragScreen, r.width >= 2, r.height >= 2 {
            finish(.area(screen: s, rect: r))
        } else {
            dragStart = nil
            dragPoint = nil
            refresh()
        }
    }

    func toggleMode() {
        guard toggles, dragStart == nil else { return }
        windowMode.toggle()
        hover(at: NSEvent.mouseLocation)
        refresh()
    }

    func cancel(reason: OverlaySession<Choice>.DismissReason = .escape) {
        _ = session?.dismiss(reason)
    }

    func refresh() {
        for w in overlays { w.overlay.update() }
    }

    private func finish(_ choice: Choice) {
        _ = session?.complete(choice)
    }

    private func tearDown() {
        if Picker.current === self { Picker.current = nil }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
        if let m = globalKeyMonitor { NSEvent.removeMonitor(m); globalKeyMonitor = nil }
        for (center, obs) in observers { center.removeObserver(obs) }
        observers.removeAll()
        let windowsToClose = overlays
        overlays = []
        for w in windowsToClose {
            w.orderOut(nil)
            w.close()
        }
        BackgroundCursor.set(false)
        NSCursor.arrow.set()
    }
}

private final class PickerWindow: NSPanel {
    let overlay: PickerView
    private weak var picker: Picker?

    init(screen: NSScreen, image: CGImage, picker: Picker) {
        self.picker = picker
        overlay = PickerView(screen: screen, image: image, picker: picker)
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                   defer: false)
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        setFrame(screen.frame, display: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        animationBehavior = .none
        hasShadow = false
        isOpaque = true
        backgroundColor = .black
        // Leave the entire image available for selection, including the top edge.
        contentView = overlay
        initialFirstResponder = overlay
        makeFirstResponder(overlay)
    }

    override var canBecomeKey: Bool { true }

    override func becomeKey() {
        super.becomeKey()
        makeFirstResponder(overlay)
    }

    override func sendEvent(_ e: NSEvent) {
        if e.type == .keyDown, Picker.isCancelKey(e) {
            picker?.cancel(reason: .escape)
            return
        }
        super.sendEvent(e)
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if Picker.isCancelKey(e) {
            picker?.cancel(reason: .escape)
            return true
        }
        return super.performKeyEquivalent(with: e)
    }

    override func cancelOperation(_ sender: Any?) {
        picker?.cancel(reason: .escape)
    }
}

/// One screen's frozen image with the selection drawn over it. Layers do the drawing, so moving the
/// mouse only changes a few paths.
private final class PickerView: NSView {
    private unowned let picker: Picker
    private let screen: NSScreen
    private let dim = CAShapeLayer()
    private let outline = CAShapeLayer()
    /// The selection's pixel size, in a dark pill under it.
    private let badge = CALayer()
    private let label = CATextLayer()
    private let labelFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

    init(screen: NSScreen, image: CGImage, picker: Picker) {
        self.picker = picker
        self.screen = screen
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
        wantsLayer = true
        let root = CALayer()
        root.contents = image
        root.contentsGravity = .resize
        root.magnificationFilter = .nearest
        root.minificationFilter = .nearest
        layer = root
        dim.fillRule = .evenOdd
        dim.fillColor = NSColor(white: 0, alpha: 0.3).cgColor
        outline.fillColor = nil
        outline.strokeColor = NSColor.white.cgColor
        outline.lineWidth = 1
        outline.shadowOpacity = 0.6
        outline.shadowRadius = 1
        outline.shadowOffset = .zero
        label.fontSize = labelFont.pointSize
        label.font = labelFont
        label.foregroundColor = NSColor.white.cgColor
        label.alignmentMode = .center
        label.contentsScale = screen.backingScaleFactor
        badge.backgroundColor = NSColor(white: 0, alpha: 0.65).cgColor
        badge.cornerRadius = 5
        badge.addSublayer(label)
        for l in [dim, outline, badge] as [CALayer] { root.addSublayer(l) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    /// The event's location in global coordinates.
    private func global(_ e: NSEvent) -> CGPoint {
        window.map { $0.convertPoint(toScreen: e.locationInWindow) } ?? NSEvent.mouseLocation
    }

    override func mouseMoved(with e: NSEvent) {
        NSCursor.crosshair.set()
        if picker.windowMode { picker.hover(at: global(e)) }
    }
    override func mouseDown(with e: NSEvent) { picker.mouseDown(at: global(e)) }
    override func mouseDragged(with e: NSEvent) { picker.mouseDragged(to: global(e)) }
    override func mouseUp(with e: NSEvent) { picker.mouseUp(at: global(e)) }
    override func rightMouseDown(with e: NSEvent) { picker.cancel(reason: .rightClick) }

    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 53: picker.cancel(reason: .escape)     // Esc
        case 49: picker.toggleMode()                // Space
        default: break
        }
    }

    /// `r` (global) in this view's coordinates.
    private func local(_ r: CGRect) -> CGRect { r.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY) }

    func update() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let hole: CGRect? = picker.windowMode ? picker.hoveredFrame : picker.selection
        let mine = hole.map(local)?.intersection(bounds)
        let shown = mine.map { !$0.isNull && !$0.isEmpty } ?? false
        // Dim everything but the hole while there is one; in window mode dim the other windows.
        if picker.windowMode || picker.selection != nil {
            let path = CGMutablePath()
            path.addRect(bounds)
            if let mine, shown { path.addRect(mine) }
            dim.path = path
        } else {
            dim.path = nil
        }
        outline.path = shown ? CGPath(rect: mine!.insetBy(dx: -0.5, dy: -0.5), transform: nil) : nil
        if !picker.windowMode, shown, let sel = picker.selection {
            let s = screen.backingScaleFactor
            let text = "\(Int((sel.width * s).rounded())) × \(Int((sel.height * s).rounded()))"
            label.string = text
            // As wide as the text, with the text centered top to bottom (a text layer draws from its top).
            let line = ceil(labelFont.ascender - labelFont.descender + labelFont.leading)
            let textWidth = ceil((text as NSString).size(withAttributes: [.font: labelFont]).width)
            let size = CGSize(width: textWidth + 14, height: line + 6)
            var origin = CGPoint(x: mine!.maxX - size.width, y: mine!.minY - size.height - 6)
            if origin.y < 4 { origin.y = mine!.minY + 6 }
            origin.x = max(4, origin.x)
            badge.frame = CGRect(origin: origin, size: size)
            label.frame = CGRect(x: 0, y: 3, width: size.width, height: line)
            badge.isHidden = false
        } else {
            badge.isHidden = true
        }
    }
}

extension Picker {
    /// For `--render-ui`: the overlay over `image` on `screen`, drawn to an image without showing a
    /// window. With `window` it highlights that window (global frame); otherwise it shows an area
    /// dragged from `a` to `b` (global points).
    static func snapshot(screen: NSScreen, image: CGImage, from a: CGPoint, to b: CGPoint, window: CGRect? = nil) -> CGImage? {
        let p = Picker(windows: window.map { [(id: CGWindowID(1), frame: $0)] } ?? [], windowMode: window != nil) { _ in }
        p.screens = [screen]
        if let window {
            p.hover(at: CGPoint(x: window.midX, y: window.midY))
        } else {
            p.dragScreen = screen
            p.dragStart = a
            p.dragPoint = b
        }
        let view = PickerView(screen: screen, image: image, picker: p)
        view.update()
        let scale = screen.backingScaleFactor, size = screen.frame.size
        guard let layer = view.layer,
              let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        layer.render(in: ctx)
        return ctx.makeImage()
    }
}
