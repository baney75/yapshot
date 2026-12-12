import CoreGraphics

/// A drag produces an ordinary filled rectangle. Keep the pointer's starting point
/// separate from its corners so a shaky hand never shifts the center of the line.
public struct Highlight {
    private let start: Mark
    private let pixelsPerPoint: CGFloat
    private let halfWidth: CGFloat

    public init(start: CGPoint, color: RGBA, size: StrokeSize, dpi: CGFloat, pixelsPerPoint: CGFloat) {
        self.start = Mark(tool: .highlight, color: color, size: size, start: start, end: start)
        self.pixelsPerPoint = pixelsPerPoint
        // Ink follows the image's resolution. The movement threshold follows the editor zoom.
        halfWidth = Self.thickness(size) * min(2, max(1, dpi / 72)) / 2
    }

    private static func thickness(_ size: StrokeSize) -> CGFloat {
        switch size {
        case .thin: 12
        case .medium: 20
        case .thick: 28
        }
    }

    public func drag(to p: CGPoint, shift: Bool) -> (mark: Mark, axis: Axis)? {
        let a = start.start
        let dx = abs(p.x - a.x), dy = abs(p.y - a.y)
        guard (shift ? dx : hypot(dx, dy)) > 3 * pixelsPerPoint else { return nil }
        var m = start
        let jitter = 4 * pixelsPerPoint
        if shift || (dx > dy && dy <= jitter) {
            m.start.y -= halfWidth
            m.end = CGPoint(x: p.x, y: a.y + halfWidth)
            return (m, .horizontal)
        }
        if dy > dx && dx <= jitter {
            m.start.x -= halfWidth
            m.end = CGPoint(x: a.x + halfWidth, y: p.y)
            return (m, .vertical)
        }
        m.end = p
        return (m, Axis(rect: m.rect))
    }

    /// A short sweep can be wider than it is long. Remember its direction through
    /// size changes. For a hand-drawn area, keep the longer side (width on a tie).
    public enum Axis {
        case horizontal, vertical

        public init(rect: CGRect) { self = rect.width >= rect.height ? .horizontal : .vertical }

        public func resized(_ mark: Mark, to size: StrokeSize) -> Mark {
            guard mark.size != size else { return mark }
            let scale = Highlight.thickness(size) / Highlight.thickness(mark.size)
            var m = mark
            m.size = size
            if self == .horizontal {
                let delta = (mark.end.y - mark.start.y) * (scale - 1) / 2
                m.start.y -= delta
                m.end.y += delta
            } else {
                let delta = (mark.end.x - mark.start.x) * (scale - 1) / 2
                m.start.x -= delta
                m.end.x += delta
            }
            return m
        }
    }
}
