import Foundation
import CoreGraphics

/// A single unsaved capture. Only the explicit confirmation can cross the output boundary.
public final class RedactionReview {
    public enum Result {
        case blocked, copied, saved(URL, Data)

        public func retryCopy(_ copy: (Data, URL) -> Bool) -> Bool {
            guard case let .saved(url, png) = self else { return false }
            return copy(png, url)
        }
    }

    /// Carbon hotkeys consume the key before the editor gets it.
    public static func allowsGlobal(_ key: Shortcut, reviewing: Bool) -> Bool {
        !reviewing || key.key != "return" || key.modifiers != [.cmd]
    }

    public private(set) var closed = false

    public init() {}

    public func discard() { closed = true }

    public func canConfirm(_ doc: Document) -> Bool {
        guard !closed else { return false }
        let source = doc.bounds.intersection(doc.effectiveCrop ?? doc.bounds)
        return doc.marks.contains { $0.tool == .redact && !$0.rect.intersection(source).isEmpty }
    }

    public func confirm(_ doc: Document, pending: Bool, destination: @autoclosure () -> URL,
                        write: (Data, URL, Data.WritingOptions) throws -> Void,
                        copy: (Data, URL) -> Bool) throws -> Result {
        guard !pending, canConfirm(doc) else { return .blocked }
        guard let image = Renderer.flatten(doc), let png = Renderer.pngData(image, dpi: doc.dpi) else {
            throw CocoaError(.fileWriteUnknown)
        }
        closed = true
        let url = destination()
        do {
            try write(png, url, .withoutOverwriting)
        } catch {
            closed = false
            throw error
        }
        return copy(png, url) ? .copied : .saved(url, png)
    }
}
