import AppKit
import SwiftUI

/// An invitation only. The agent never gets a button for the shutter or recorder.
struct MediaRequest {
    enum Kind: String { case photo, video, audio }
    let kind: Kind
    let message: String

    init?(_ name: String, message: String) {
        guard let kind = Kind(rawValue: name), message.utf8.count <= 500,
              message.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil else { return nil }
        self.kind = kind
        self.message = message
    }

    var title: String {
        switch kind {
        case .photo: "iPhone photo"
        case .video: "Silent iPhone video"
        case .audio: "Voice note"
        }
    }

    var instructions: String {
        switch kind {
        case .photo: "Frame your shot in the preview. Click Take Photo to copy it."
        case .video: "Click Record in the preview, then Stop to save and copy the video."
        case .audio: "Click Record in Voice Notes, then Stop. Choose Copy Audio to put it on the clipboard."
        }
    }
}

@MainActor final class MediaRequestPanel: NSPanel, NSWindowDelegate {
    private var accept: (() -> Void)?
    private let isAllowed: () -> Bool

    init(request: MediaRequest, isAllowed: @escaping () -> Bool, accept: @escaping () -> Void) {
        self.isAllowed = isAllowed
        self.accept = accept
        super.init(contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Request from a local agent"
        delegate = self
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        let view = NSHostingView(rootView: VStack(alignment: .leading, spacing: 14) {
            Label(request.title, systemImage: request.kind == .audio ? "mic" : "iphone").font(.title2.bold())
            if !request.message.isEmpty {
                Text(verbatim: request.message).lineLimit(6).padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
            Text(request.instructions)
            Text(request.kind == .audio
                ? "Local agents can list saved Voice Notes through MCP even when clipboard sharing is off."
                : "Agents can read saved copies if clipboard history sharing is on.")
                .foregroundStyle(.secondary).font(.callout)
            HStack {
                Spacer()
                Button("Dismiss") { [weak self] in self?.close() }.keyboardShortcut(.cancelAction)
                Button(request.kind == .audio ? "Open Voice Notes" : "Open Preview") { [weak self] in
                    self?.acceptRequest()
                }.buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(width: 410).fixedSize(horizontal: false, vertical: true))
        contentView = view
        setContentSize(view.fittingSize)
        center()
    }

    func acceptRequest() {
        let action = accept
        close()
        guard let action else { return }
        if isAllowed() { action() }
        else { NSSound.beep() }
    }

    func windowWillClose(_ notification: Notification) { accept = nil }
}
