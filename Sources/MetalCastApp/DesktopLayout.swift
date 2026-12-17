import Foundation
import MetalCastCore

enum DesktopWindowShape: String, CaseIterable {
    case automatic, portrait, landscape, free

    var title: String {
        switch self {
        case .automatic: return "跟随应用"
        case .portrait: return "竖屏"
        case .landscape: return "横屏"
        case .free: return "自由缩放"
        }
    }
}

struct DesktopPaneSizing {
    var shape: DesktopWindowShape
    let launch: DesktopOrientation?
    var requested: DesktopOrientation?
    var rotatedFrame: DesktopOrientation?
    private let fallback: DesktopOrientation
    private let ratio: CGFloat

    init(display: AppDisplaySettings, launch: DesktopOrientation?, shape: DesktopWindowShape) {
        self.shape = shape
        self.launch = launch
        let size = display.oriented
        let short = min(size.width, size.height)
        let aspect = CGFloat(max(size.width, size.height)) / CGFloat(max(1, short))
        ratio = short > 0 && (1.2...2.5).contains(aspect) ? aspect : 16 / 9
        fallback = size.width > size.height || display.direction == .landscape ? .landscape : .portrait
    }

    /// Width / height of the Android content, never including the Mac title bar.
    var aspect: CGFloat? {
        switch shape {
        case .free: return nil
        case .portrait: return 1 / ratio
        case .landscape: return ratio
        case .automatic:
            return (requested ?? rotatedFrame ?? launch ?? fallback) == .portrait ? 1 / ratio : ratio
        }
    }
}

/// The preferred rectangle stays in desktop points. Fitting a smaller Mac
/// window is temporary and must never replace the user's saved rectangle.
struct DesktopWindowPlacement: Codable, Equatable {
    var frame: CGRect
    var snappedRight: Bool?
    var maximized = false

    var isValid: Bool {
        frame.origin.x.isFinite && frame.origin.y.isFinite &&
            frame.width.isFinite && frame.height.isFinite &&
            frame.width > DesktopGeometry.border && frame.height > DesktopGeometry.header
    }

    func displayedFrame(aspect: CGFloat?, in area: CGRect) -> CGRect {
        if maximized { return DesktopGeometry.contained(aspect, in: area) }
        if let snappedRight {
            let half = DesktopGeometry.tile(snappedRight ? 1 : 0, count: 2, in: area)
            return DesktopGeometry.contained(aspect, in: half)
        }
        // A tile may be smaller than the minimum for a manual resize.
        // Preserve exact, already-rounded geometry as long as it still fits.
        if area.contains(frame) {
            guard let aspect else { return frame }
            let error = abs(frame.width - DesktopGeometry.border - (frame.height - DesktopGeometry.header) * aspect)
            if error <= max(1, aspect) / 2 { return frame }
        }
        return DesktopGeometry.positioned(frame, aspect: aspect, in: area)
    }
}

/// Geometry in the Mac canvas is independent of both backing scale and Android density.
enum DesktopGeometry {
    static let gap: CGFloat = 6
    static let title: CGFloat = 30

    static func fit(_ proposed: CGRect, in area: CGRect) -> CGRect {
        let w = min(area.width, max(210, proposed.width))
        let h = min(area.height, max(142, proposed.height))
        let x = max(area.minX, min(proposed.minX, area.maxX - w))
        let y = max(area.minY, min(proposed.minY, area.maxY - h))
        return CGRect(x: x, y: y, width: w, height: h).integral
    }

    static func tile(_ index: Int, count: Int, in area: CGRect) -> CGRect {
        guard count > 0, index >= 0, index < count else { return .zero }
        let cols = Int(ceil(sqrt(Double(count))))
        let rows = (count + cols - 1) / cols
        let row = index / cols, column = index % cols
        let inRow = min(cols, count - row * cols)
        let w = floor((area.width + gap) / CGFloat(inRow))
        let h = floor((area.height + gap) / CGFloat(rows))
        return fit(CGRect(x: area.minX + CGFloat(column) * w, y: area.minY + CGFloat(row) * h,
                          width: w - gap, height: h - gap), in: area)
    }

    static let border: CGFloat = 2
    static var header: CGFloat { title + border }

    /// Fit the actual video surface, then put the title and border back. Fitting
    /// the outer window instead would distort the ratio most in small tiles.
    static func contained(_ aspect: CGFloat?, in slot: CGRect) -> CGRect {
        guard let aspect, slot.width > border, slot.height > header else { return slot }
        let height = min(slot.height - header, (slot.width - border) / aspect)
        let w = min(slot.width, (height * aspect).rounded() + border)
        let h = min(slot.height, height.rounded() + header)
        return CGRect(x: floor(slot.midX - w / 2), y: floor(slot.midY - h / 2), width: w, height: h)
    }

    /// Cascade only a new, unremembered window. Keep existing panes untouched.
    static func initialFrame(aspect: CGFloat?, in area: CGRect, occupied: [CGRect]) -> CGRect {
        let slot = area.insetBy(dx: floor(area.width * 0.08), dy: floor(area.height * 0.05))
        let centered = contained(aspect, in: slot)
        for index in (0...occupied.count).reversed() {
            let offset = CGFloat((index + 1) / 2) * (index.isMultiple(of: 2) ? -24 : 24)
            let frame = positioned(centered.offsetBy(dx: offset, dy: offset), aspect: aspect, in: area)
            if !occupied.contains(where: { abs($0.minX - frame.minX) < 12 && abs($0.minY - frame.minY) < 12 }) {
                return frame
            }
        }
        return centered
    }

    static func positioned(_ frame: CGRect, aspect: CGFloat?, in area: CGRect) -> CGRect {
        guard let aspect else { return fit(frame, in: area) }
        let size = contained(aspect, in: CGRect(origin: .zero, size: CGSize(
            width: min(area.width, frame.width), height: min(area.height, frame.height)))).size
        let x = max(area.minX, min(frame.minX, area.maxX - size.width))
        let y = max(area.minY, min(frame.minY, area.maxY - size.height))
        return CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: size)
    }

    /// A manually positioned window keeps its center and long edge when an
    /// activity switches between a phone layout and landscape content.
    static func reoriented(_ frame: CGRect, aspect: CGFloat?, in area: CGRect) -> CGRect {
        guard let aspect else { return fit(frame, in: area) }
        let length = max(frame.width - border, frame.height - header)
        let size = contained(aspect, in: CGRect(x: 0, y: 0, width: min(area.width, length + border),
                                               height: min(area.height, length + header))).size
        let rect = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                          width: size.width, height: size.height)
        return positioned(rect, aspect: aspect, in: area)
    }

    static func resized(_ frame: CGRect, delta: CGSize, aspect: CGFloat?, in area: CGRect) -> CGRect {
        let w = area.maxX - frame.minX, h = area.maxY - frame.minY
        guard let aspect else {
            return CGRect(origin: frame.origin, size: CGSize(width: min(w, max(210, frame.width + delta.width)),
                                                           height: min(h, max(142, frame.height + delta.height))))
        }
        let height = abs(delta.width) > abs(delta.height)
            ? (frame.width - border + delta.width) / aspect
            : frame.height - header + delta.height
        let contentHeight = min(h - header, (w - border) / aspect, max(110, 150 / aspect, height))
        return CGRect(x: frame.minX, y: frame.minY,
                      width: (contentHeight * aspect).rounded() + border,
                      height: contentHeight.rounded() + header)
    }

    /// Try row counts using the panes' natural widths. A phone and a landscape
    /// app can share a row without each being forced into half the screen.
    static func arrange(_ aspects: [CGFloat?], in area: CGRect) -> [CGRect] {
        guard !aspects.isEmpty else { return [] }
        var best = [CGRect]()
        var bestScore: CGFloat = -1
        for columns in 1...aspects.count {
            let rows = (aspects.count + columns - 1) / columns
            let rowHeight = floor((area.height + gap) / CGFloat(rows)) - gap
            guard rowHeight > header else { continue }
            var frames = [CGRect]()
            var score: CGFloat = 0
            for row in 0..<rows {
                let first = row * columns
                let group = aspects[first..<min(aspects.count, first + columns)]
                let count = CGFloat(group.count)
                let width = area.width - (count - 1) * gap - count * border
                let freeWidth = width / count
                let freeCount = CGFloat(group.filter { $0 == nil }.count)
                let total = group.compactMap { $0 }.reduce(0, +)
                let height = total > 0 ? min(rowHeight - header, (width - freeWidth * freeCount) / total) : rowHeight - header
                guard height >= 1, width >= count else { break }
                let free = (width - total * height) / max(1, freeCount)
                let widths = group.map { floor($0.map { $0 * height } ?? free) + border }
                let used = widths.reduce(0, +) + (count - 1) * gap
                var x = floor(area.midX - used / 2)
                let y = area.minY + CGFloat(row) * (rowHeight + gap)
                for (aspect, w) in zip(group, widths) {
                    let rect = contained(aspect, in: CGRect(x: x, y: y, width: w, height: rowHeight))
                    frames.append(rect)
                    score += sqrt((rect.width - border) * (rect.height - header))
                    x += w + gap
                }
            }
            if frames.count == aspects.count && score > bestScore {
                best = frames
                bestScore = score
            }
        }
        return best
    }
}
