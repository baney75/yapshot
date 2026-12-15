import CoreGraphics
import Foundation

/// A freehand marker, or a straight band or filled area with a modifier held.
public struct Highlight {
    private let seed: Mark
    private let pixelsPerPoint: CGFloat
    private let density: CGFloat
    private let bounds: CGRect

    public init(start: CGPoint, color: RGBA, size: StrokeSize, dpi: CGFloat, pixelsPerPoint: CGFloat, bounds: CGRect) {
        let start = Self.aligned(start, in: bounds)
        seed = Mark(tool: .highlight, color: color, size: size, start: start, end: start)
        self.pixelsPerPoint = pixelsPerPoint
        self.bounds = bounds
        // Ink follows the image's resolution. The movement threshold follows the editor zoom.
        density = min(2, max(1, dpi / 72))
    }

    public struct Brush: Equatable, Sendable {
        var clip: CGRect
        let density: CGFloat
        func width(_ size: StrokeSize) -> CGFloat { density * Highlight.thickness(size) }
    }

    public func trace(to point: CGPoint, draft: inout Mark?) {
        if draft == nil {
            guard hypot(point.x - seed.start.x, point.y - seed.start.y) > 3 * pixelsPerPoint else { return }
            draft = seed
            draft?.brush = Brush(clip: bounds, density: density)
            draft?.points = [seed.start]
        }
        guard draft?.end != point else { return }
        draft?.points.append(point)
        draft?.end = point
    }

    private static func thickness(_ size: StrokeSize) -> CGFloat {
        switch size {
        case .thin: 12
        case .medium: 20
        case .thick: 28
        }
    }

    // A view coordinate on the edge can land a few floating-point steps outside after zoom.
    private static func aligned(_ p: CGPoint, in bounds: CGRect) -> CGPoint {
        func snap(_ value: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
            let tolerance = 4 * max(abs(lo), abs(hi), 1).ulp
            if abs(value - lo) <= tolerance { return lo }
            if abs(value - hi) <= tolerance { return hi }
            return value
        }
        return CGPoint(x: snap(p.x, bounds.minX, bounds.maxX), y: snap(p.y, bounds.minY, bounds.maxY))
    }

    /// Use the pointer positions before the image transform when the editor supplies them.
    public func drag(to point: CGPoint, shift: Bool,
                     viewPoints: (start: CGPoint, end: CGPoint)? = nil) -> (mark: Mark, axis: Axis)? {
        let p = Self.aligned(point, in: bounds)
        let a = seed.start
        let (start, end) = viewPoints ?? (a, p)
        let threshold: CGFloat = viewPoints == nil ? 3 * pixelsPerPoint : 3
        let x = end.x - start.x, y = shift ? 0 : end.y - start.y
        // Subtraction at a nonzero origin can put an exact three-point drag just over the limit.
        let xError = x == 0 ? 0 : max(start.x.ulp, end.x.ulp)
        let yError = y == 0 ? 0 : max(start.y.ulp, end.y.ulp)
        guard hypot(x, y) - threshold > xError + yError + 2 * threshold.ulp else { return nil }
        let dx = abs(p.x - a.x), dy = abs(p.y - a.y)
        var m = seed
        let jitter = 4 * pixelsPerPoint
        let horizontal = shift || (dx > dy && dy <= jitter)
        m.end = p
        guard horizontal || (dy > dx && dx <= jitter) else { return (m, Axis(m)) }
        let axis = Axis(horizontal: horizontal, center: horizontal ? a.y : a.x, original: m.rect,
                        span: Self.thickness(m.size) * density, size: m.size)
        m.end = horizontal ? CGPoint(x: p.x, y: a.y) : CGPoint(x: a.x, y: p.y)
        return (axis.placed(m, within: bounds), axis)
    }

    /// A short sweep can be wider than it is long. Remember its direction through
    /// size changes. For a hand-drawn area, keep the longer side (width on a tie).
    public struct Axis {
        private let horizontal: Bool
        private let center, span: CGFloat
        private let original: CGRect
        private let size: StrokeSize

        fileprivate init(horizontal: Bool, center: CGFloat, original: CGRect, span: CGFloat, size: StrokeSize) {
            self.horizontal = horizontal
            self.center = center
            self.original = original
            self.span = span
            self.size = size
        }

        public init(_ mark: Mark) {
            let r = mark.rect
            let wide = r.width >= r.height
            self.init(horizontal: wide, center: wide ? r.midY : r.midX, original: r,
                      span: min(r.width, r.height), size: mark.size)
        }

        public func moved(to mark: Mark) -> Axis {
            Axis(horizontal: horizontal, center: horizontal ? mark.rect.midY : mark.rect.midX,
                 original: mark.rect, span: span, size: size)
        }

        /// Slide the band inward before reducing its thickness. A tiny image can be thinner than the pen.
        fileprivate func placed(_ mark: Mark, within image: CGRect) -> Mark {
            // Keep outside ink outside even if a thinner preset temporarily fits.
            let bounds = image.contains(original) ? image : .infinite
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
            var m = mark
            m.size = size
            let sameLength = horizontal ? mark.rect.width == original.width : mark.rect.height == original.height
            return (sameLength ? self : Axis(mark)).placed(m, within: bounds)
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
