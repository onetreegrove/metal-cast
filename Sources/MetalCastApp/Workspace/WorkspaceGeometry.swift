import Foundation

/// Sizes are in window points. Only the video scales, never the title, toolbar or inspector.
struct WorkspaceGeometry {
    static let titleHeight: CGFloat = 38
    static let inset: CGFloat = 12
    static let divider: CGFloat = 1
    static let inspectorMinimumHeight: CGFloat = 560

    let aspect: CGFloat
    let rightWidth: CGFloat
    let bottomHeight: CGFloat
    let collapsed: Bool
    let available: CGSize
    var borderless = false

    var dividerWidth: CGFloat { borderless ? 0 : Self.divider }
    var titleBarHeight: CGFloat { borderless ? 0 : Self.titleHeight }
    private var padding: CGFloat { borderless ? 0 : 2 * Self.inset }

    private var horizontal: CGFloat { rightWidth + dividerWidth + padding }
    private var vertical: CGFloat { titleBarHeight + bottomHeight + padding }
    private var landscape: Bool { aspect > 1 }

    var minimum: CGSize {
        if borderless {
            // Constrain the short edge without introducing letterboxing on narrow displays.
            let width = min(available.width, available.height * aspect, 128 * max(1, aspect))
            return CGSize(width: width.rounded(), height: (width / aspect).rounded())
        }
        let width = min(available.width, max(320, 272 + Self.divider + rightWidth))
        // Keep the management pane usable even if a wide game is limited by screen width.
        let height = max(collapsed ? 240 : Self.inspectorMinimumHeight, ceil((width - horizontal) / aspect) + vertical)
        return CGSize(width: width, height: min(available.height, height))
    }

    func videoLength(in size: CGSize) -> CGFloat {
        landscape ? size.width - horizontal : size.height - vertical
    }

    func length(forVideoWidth width: CGFloat) -> CGFloat {
        landscape ? width : width / aspect
    }

    func defaultLength(_ proposed: CGFloat) -> CGFloat {
        // Toggling the inspector should not change the preferred video size.
        let landscapeHeight = Self.inspectorMinimumHeight - Self.titleHeight - 2 * Self.inset
        return landscape ? max(proposed, landscapeHeight * aspect) : proposed
    }

    func fitted(length: CGFloat) -> CGSize {
        let lower = minimum
        let maxWidth = max(1, available.width - horizontal)
        let maxHeight = max(1, available.height - vertical)
        let desiredWidth = landscape ? max(lower.width - horizontal, length) : max(lower.height - vertical, length) * aspect
        let width = min(maxWidth, maxHeight * aspect, desiredWidth)
        // A width-limited landscape window may need extra vertical space for the inspector.
        return CGSize(width: max(lower.width, width.rounded() + horizontal),
                      height: max(lower.height, (width / aspect).rounded() + vertical))
    }

    func resized(from current: CGSize, to proposed: CGSize) -> CGSize {
        guard proposed != current else { return current }
        let dw = abs(proposed.width - current.width)
        let dh = abs(proposed.height - current.height)
        let scaleFromWidth = dw > dh * aspect
        let width = scaleFromWidth ? proposed.width - horizontal : (proposed.height - vertical) * aspect
        return fitted(length: length(forVideoWidth: width))
    }
}
