import AppKit
import ShotateCore

// `Yapshot --cli <command>`: the `yapshot` command line (AgentCLI). It never starts a second app.
let args = CommandLine.arguments
if args.count > 1, args[1] == "--cli" { AgentCLI.run(Array(args.dropFirst(2))) }

// `Yapshot --selftest in.png out.png` draws one of every mark and writes the result (used by CI).
if let i = args.firstIndex(of: "--selftest"), i + 2 < args.count {
    guard let image = Renderer.loadImage(at: URL(fileURLWithPath: args[i + 1])) else { exit(2) }
    NSApplication.shared.setActivationPolicy(.prohibited)
    guard Picker.checkTopEdge(image: image) else {
        FileHandle.standardError.write(Data("Picker top edge unavailable for selection\n".utf8))
        exit(4)
    }
    let doc = Document(image: image)
    let w = CGFloat(image.width), h = CGFloat(image.height)
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: w * x, y: h * y) }
    doc.add(Mark(tool: .redact, color: RGBA.palette[0], start: p(0.05, 0.75), end: p(0.35, 0.9)))
    let box = Mark(tool: .box, color: RGBA.palette[1], start: p(0.5, 0.5), end: p(0.9, 0.85))
    doc.add(box)
    doc.add(Mark(tool: .ellipse, color: RGBA.palette[4], start: p(0.55, 0.1), end: p(0.75, 0.35)))
    doc.add(Mark(tool: .highlight, color: RGBA.palette[1], start: p(0.05, 0.05), end: p(0.45, 0.15)))
    let pointer = Mark(tool: .arrow, color: RGBA.palette[0], start: p(0.30, 0.52), end: p(0.18, 0.235), bend: w * 0.04)
    doc.add(pointer)
    doc.add(Mark(tool: .text, color: RGBA.palette[2], start: p(0.08, 0.64), end: .zero, text: "Click Deploy"))
    // A label the curved arrow starts from, as double-clicking its tail makes.
    let anchor = pointer.calloutAnchor(end: 0)
    let callout = Renderer.pinned(Mark(tool: .text, color: RGBA.palette[0], size: .thin, start: .zero, end: .zero, text: "Start"),
                                  at: pointer.start, anchor: anchor, imageWidth: image.width)
    doc.addCallout(callout, arrow: pointer.id, end: 0, anchor: anchor)
    // An arrow attached to the box, from a label that wraps at its width.
    doc.add(Mark(tool: .arrow, color: RGBA.palette[4], start: p(0.44, 0.3), end: p(0.5, 0.6),
                 endBinding: Binding(id: box.id, anchor: CGPoint(x: 0, y: 0.3))))
    doc.add(Mark(tool: .text, color: RGBA.palette[4], size: .thin, start: p(0.3, 0.3), end: .zero,
                 text: "Release notes go here", textWidth: w * 0.14))
    doc.add(Mark(tool: .step, color: RGBA.palette[3], start: p(0.85, 0.2), end: .zero))
    doc.add(Mark(tool: .step, color: RGBA.palette[3], start: p(0.85, 0.45), end: .zero))
    // A curved arrow between the steps, labeled in its middle.
    doc.add(Mark(tool: .arrow, color: RGBA.palette[3], size: .thin, start: p(0.88, 0.41), end: p(0.88, 0.25), text: "then",
                 bend: w * 0.05))
    // A pen underline drawn with a tablet under the callout: light at the ends, pressed in the middle.
    let ink = (0...60).map { p(0.80 + CGFloat($0) * 0.003, 0.6 - 0.008 * sin(CGFloat($0) / 9)) }
    doc.add(Mark.stroke(ink, pressures: (0...60).map { sin(CGFloat($0) / 60 * .pi) }, color: RGBA.palette[0], size: .medium))
    // A callout past the right edge shows the canvas growing in the screenshot's border color.
    doc.add(Mark(tool: .text, color: RGBA.palette[4], start: p(0.93, 0.68), end: .zero, text: "Room to explain"))
    guard let out = Renderer.flatten(doc), let data = Renderer.pngData(out) else { exit(3) }
    try? data.write(to: URL(fileURLWithPath: args[i + 2]))
    exit(0)
}

// `Yapshot --render-ui <folder>` saves a picture of each window (see UISnapshots).
if let i = args.firstIndex(of: "--render-ui"), i + 1 < args.count { MainActor.assumeIsolated { UISnapshots.run(args, at: i) } }

// `open -n Yapshot.app --args --record-selftest out.mp4 [pid]` records for two seconds with the
// recorder the record shortcuts use, and exits 0 once the video is written: an area near the main
// screen's top-left, or with a pid that app, saved as a folder `out/` holding out.mp4, stills,
// system.log, app-logs/ and debug.md. It needs Screen Recording, so it
// runs as the app, not from a terminal.
if let i = args.firstIndex(of: "--record-selftest"), i + 1 < args.count {
    guard let screen = NSScreen.screens.first else { exit(2) }
    NSApplication.shared.setActivationPolicy(.accessory)
    let f = screen.frame
    let target: RecordTarget = i + 2 < args.count ? pid_t(args[i + 2]).map { .app($0, screen) } ?? .screen(screen)
        : .area(CGRect(x: f.minX + 100, y: f.maxY - 300, width: 301, height: 201), screen)
    let started = Recording.start(target, to: URL(fileURLWithPath: args[i + 1])) { _, error in
        if let error { NSLog("Yapshot: record selftest: %@", error.localizedDescription) }
        exit(error == nil ? 0 : 1)
    }
    guard started else { exit(2) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { Recording.stop() }
    NSApplication.shared.run()
}

// A relaunch starts this copy while the old one is still quitting: wait for it (up to 10 s), so the
// global shortcuts and the menu bar icon are free.
let waitPid = args.firstIndex(of: "--wait-for").flatMap { $0 + 1 < args.count ? pid_t(args[$0 + 1]) : nil }
if let pid = waitPid {
    for _ in 0..<100 where kill(pid, 0) == 0 { usleep(100_000) }
}

// A previous installation may still own the shortcuts after the bundle ID changes.
// Keep its CLI helpers alive and let the GUI finish saving before taking over.
let currentID = Bundle.main.bundleIdentifier ?? "com.baney.yapshot"
let instances = [currentID, Settings.legacyBundleID].flatMap {
    NSRunningApplication.runningApplications(withBundleIdentifier: $0)
}
for other in instances where other.processIdentifier != getpid() && other.processIdentifier != waitPid && !other.isTerminated {
    if other.bundleIdentifier == Settings.legacyBundleID {
        guard other.activationPolicy != .prohibited else { continue }
        other.terminate()
        for _ in 0..<50 where !other.isTerminated { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        if !other.isTerminated { exit(1) }
    } else {
        other.activate()
        exit(0)
    }
}

let app = NSApplication.shared
// Top-level code runs on the main thread; AppDelegate is main-actor isolated.
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
