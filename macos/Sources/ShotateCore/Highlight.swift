import CoreGraphics
import Foundation

/// A drag produces an ordinary filled rectangle. Keep the pointer's starting point
/// separate from its corners so a shaky hand never shifts the center of the line.
public struct Highlight {
    private let seed: Mark
    private let pixelsPerPoint: CGFloat
    private let density: CGFloat
    private let bounds: CGRect

    public init(start: CGPoint, color: RGBA, size: StrokeSize, dpi: CGFloat, pixelsPerPoint: CGFloat, bounds: CGRect) {
        seed = Mark(tool: .highlight, color: color, size: size, start: start, end: start)
        self.pixelsPerPoint = pixelsPerPoint
        self.bounds = bounds
        // Ink follows the image's resolution. The movement threshold follows the editor zoom.
        density = min(2, max(1, dpi / 72))
    }

    private static func thickness(_ size: StrokeSize) -> CGFloat {
        switch size {
        case .thin: 12
        case .medium: 20
        case .thick: 28
        }
    }

    public func drag(to p: CGPoint, shift: Bool) -> (mark: Mark, axis: Axis)? {
        let a = seed.start
        let dx = abs(p.x - a.x), dy = abs(p.y - a.y)
        guard (shift ? dx : hypot(dx, dy)) > 3 * pixelsPerPoint else { return nil }
        var m = seed
        let jitter = 4 * pixelsPerPoint
        let horizontal = shift || (dx > dy && dy <= jitter)
        guard horizontal || (dy > dx && dx <= jitter) else {
            m.end = p
            return (m, Axis(m))
        }
        m.end = horizontal ? CGPoint(x: p.x, y: a.y) : CGPoint(x: a.x, y: p.y)
        let center = horizontal ? a.y : a.x
        let axis = Axis(horizontal: horizontal, center: center, length: horizontal ? dx : dy,
                        span: Self.thickness(m.size) * density, size: m.size)
        // All four edges count as inside. A deliberate drag past the edge can still extend the canvas.
        func inside(_ point: CGPoint) -> Bool {
            (bounds.minX...bounds.maxX).contains(point.x) && (bounds.minY...bounds.maxY).contains(point.y)
        }
        let limit = inside(a) && inside(p) ? bounds : .infinite
        return (axis.placed(m, within: limit), axis)
    }

    /// A short sweep can be wider than it is long. Remember its direction through
    /// size changes. For a hand-drawn area, keep the longer side (width on a tie).
    public struct Axis {
        private let horizontal: Bool
        private let center, length, span: CGFloat
        private let size: StrokeSize

        fileprivate init(horizontal: Bool, center: CGFloat, length: CGFloat, span: CGFloat, size: StrokeSize) {
            self.horizontal = horizontal
            self.center = center
            self.length = length
            self.span = span
            self.size = size
        }

        public init(_ mark: Mark) {
            let r = mark.rect
            let wide = r.width >= r.height
            self.init(horizontal: wide, center: wide ? r.midY : r.midX, length: max(r.width, r.height),
                      span: min(r.width, r.height), size: mark.size)
        }

        public func moved(to mark: Mark) -> Axis {
            Axis(horizontal: horizontal, center: horizontal ? mark.rect.midY : mark.rect.midX,
                 length: horizontal ? mark.rect.width : mark.rect.height, span: span, size: size)
        }

        /// Slide the band inward before reducing its thickness. A tiny image can be thinner than the pen.
        fileprivate func placed(_ mark: Mark, within bounds: CGRect) -> Mark {
            let thickness = span * Highlight.thickness(mark.size) / Highlight.thickness(size)
            let lower = horizontal ? bounds.minY : bounds.minX
            let upper = horizontal ? bounds.maxY : bounds.maxX
            let span = min(thickness, upper - lower)
            let start = min(max(center - span / 2, lower), upper - span)
            let end = max(min(center + span / 2, upper), lower + span)
            let key: WritableKeyPath<CGPoint, CGFloat> = horizontal ? \.y : \.x
            let forward = mark.start[keyPath: key] <= mark.end[keyPath: key]
            var m = mark
            m.start[keyPath: key] = forward ? start : end
            m.end[keyPath: key] = forward ? end : start
            return m
        }

        public func resized(_ mark: Mark, to size: StrokeSize, within bounds: CGRect) -> Mark {
            guard mark.size != size else { return mark }
            let limit = bounds.contains(mark.rect) ? bounds : .infinite
            var m = mark
            m.size = size
            let axis = (horizontal ? mark.rect.width : mark.rect.height) == length ? self : Axis(mark)
            return axis.placed(m, within: limit)
        }
    }

    /// A moved or reshaped highlight gets a new anchor. Two different anchors can
    /// produce the same clamped rectangle, so geometry alone cannot undo a move.
    public struct Anchors {
        public var active: [UUID: Axis] = [:]
        private var changes: [Int: (id: UUID, axis: Axis)] = [:]
        private var step = 0, revision = 0

        public init() {}

        public mutating func changed(_ doc: Document, moved mark: Mark? = nil, reshaped: Bool = false) {
            guard revision != doc.revision else { return }
            revision = doc.revision
            step += 1
            changes[step] = nil // A new edit replaces the redo branch.
            changes[step - 200] = nil // Document keeps 200 checkpoints.
            guard let mark, let previous = active[mark.id] else { return }
            changes[step] = (mark.id, previous)
            active[mark.id] = reshaped ? Axis(mark) : previous.moved(to: mark)
        }

        public mutating func restore(_ doc: Document, undo: Bool) {
            guard revision != doc.revision else { return }
            revision = doc.revision
            let index = undo ? step : step + 1
            if let edit = changes[index], let current = active[edit.id] {
                changes[index] = (edit.id, current)
                active[edit.id] = edit.axis
            }
            step += undo ? -1 : 1
        }
    }
}
