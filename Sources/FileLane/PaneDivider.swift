import AppKit
import SwiftUI
import FileLaneCore

enum InspectorSizing {
    static let minimum: CGFloat = 266
    static let maximum: CGFloat = 460

    static func requiredRoom(split: Bool) -> CGFloat {
        split ? 910 : 600
    }

    static func width(preference: CGFloat?, room: CGFloat, split: Bool) -> CGFloat {
        let adaptive = min(318, max(minimum, (room * 0.285).rounded()))
        let limit = min(maximum, room - (requiredRoom(split: split) - minimum))
        let requested = preference.flatMap { $0.isFinite ? $0 : nil } ?? adaptive
        return max(minimum, min(requested, limit))
    }
}

/// AppKit reports pointer movement in window coordinates even while resizing
/// moves the divider itself. Only persist the final user-selected width.
struct PaneDivider: NSViewRepresentable {
    enum Side { case sidebar, inspector }
    let side: Side
    let width: CGFloat
    let adjust: (CGFloat?, Bool) -> Void

    func makeNSView(context: Context) -> Handle { Handle() }

    func updateNSView(_ view: Handle, context: Context) {
        view.toolTip = side == .sidebar ? tr("拖动调整侧边栏宽度，双击恢复自动宽度")
                                       : tr("拖动调整预览栏宽度，双击恢复自动宽度")
        view.current = width
        view.direction = side == .sidebar ? 1 : -1
        view.adjust = adjust
    }

    final class Handle: NSView {
        var current: CGFloat = 0
        var direction: CGFloat = 1
        var adjust: ((CGFloat?, Bool) -> Void)?
        private var origin: (x: CGFloat, width: CGFloat)?

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                origin = nil
                adjust?(nil, true)
            } else {
                origin = (event.locationInWindow.x, current)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let origin else { return }
            adjust?((origin.width + (event.locationInWindow.x - origin.x) * direction).rounded(), false)
        }

        override func mouseUp(with event: NSEvent) {
            guard let origin else { return }
            self.origin = nil
            guard origin.x != event.locationInWindow.x else { adjust?(nil, false); return }
            adjust?((origin.width + (event.locationInWindow.x - origin.x) * direction).rounded(), true)
        }
    }
}
