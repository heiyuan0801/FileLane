import AppKit
import SwiftUI
import FileLaneCore

struct FavoriteDropZone: ViewModifier {
    let model: Workspace
    var folder: URL?

    func body(content: Content) -> some View {
        content.overlay { FavoriteSurface(model: model, folder: folder) }
    }
}

private struct FavoriteSurface: NSViewRepresentable {
    let model: Workspace
    let folder: URL?

    func makeNSView(context: Context) -> FavoriteRowSurface {
        let view = FavoriteRowSurface()
        view.registerForDraggedTypes([.fileURL])
        view.setAccessibilityElement(false)
        model.navigation.favoriteRows.add(view)
        return view
    }

    func updateNSView(_ view: FavoriteRowSurface, context: Context) {
        view.model = model
        view.folder = folder
    }
}

/// Direct manipulation within one sidebar, like dragging the divider. Only
/// change the saved order on mouse-up in a valid row. No file drag session
/// or pasteboard write is involved, so a drag cannot move the actual folder.
final class FavoriteRowSurface: NSView {
    weak var model: Workspace?
    var folder: URL?
    private var origin: NSPoint?
    private weak var destination: FavoriteRowSurface?
    private var reordering = false {
        didSet { needsDisplay = true }
    }
    private var marker: FavoritePosition? {
        didSet { if marker != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        // Preserve SwiftUI disclosure buttons, headings and contextual menus.
        if let event = NSApp.currentEvent {
            switch event.type {
            case .rightMouseDown, .rightMouseUp, .scrollWheel: return nil
            case .leftMouseDown, .leftMouseUp:
                guard folder != nil, !event.modifierFlags.contains(.control),
                      convert(point, from: superview).x >= 22 else { return nil }
            default: break
            }
        }
        return hit
    }

    override func resetCursorRects() {
        if folder != nil {
            addCursorRect(NSRect(x: max(0, bounds.width - 31), y: 0, width: 31, height: bounds.height), cursor: .openHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        finish()
        origin = event.locationInWindow
    }

    override func mouseUp(with event: NSEvent) {
        guard origin != nil, let folder, let model else { finish(); return }
        let point = event.locationInWindow
        let reordered = reordering
        let placement = reordered ? target(at: point)?.reorderPosition(from: folder) : nil
        finish()
        if let placement, model.favorites.contains(folder) {
            model.insertFavorites([folder], at: placement)
        } else if !reordered, bounds.contains(convert(point, from: nil)) {
            model.pane.go(folder)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin, let folder else { return }
        let point = event.locationInWindow
        if !reordering {
            guard hypot(point.x - origin.x, point.y - origin.y) >= 3 else { return }
            reordering = true
        }
        autoscroll(with: event)
        let next = target(at: point)
        if next !== destination { destination?.marker = nil; destination = next }
        next?.marker = next?.reorderPosition(from: folder)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { finish() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func finish() {
        origin = nil
        reordering = false
        destination?.marker = nil
        destination = nil
    }

    private func target(at point: NSPoint) -> FavoriteRowSurface? {
        guard let window, let model else { return nil }
        return model.navigation.favoriteRows.allObjects.first { other in
            // SwiftUI hosting views may draw outside their bounds, so a
            // visibleRect alone can cover several neighboring rows.
            other !== self && other.window === window && other.folder != nil && !other.isHiddenOrHasHiddenAncestor
                && other.bounds.intersection(other.visibleRect).contains(other.convert(point, from: nil))
        }
    }

    private func position(_ point: NSPoint) -> FavoritePosition {
        guard let folder else { return .end }
        return convert(point, from: nil).y < bounds.midY ? .before(folder) : .after(folder)
    }

    private func reorderPosition(from source: URL) -> FavoritePosition? {
        guard let folder, let model else { return nil }
        return FavoritePosition.reorder(source, over: folder, in: model.favorites)
    }

    // External drops add references. No copies, moves or default-handler changes.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingPasteboard.availableType(from: [.fileURL]) != nil else { return [] }
        marker = position(sender.draggingLocation)
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { marker = nil }
    override func draggingEnded(_ sender: NSDraggingInfo) { marker = nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { marker = nil }
        guard let model else { return false }
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
              !urls.isEmpty else { return false }
        let placement = position(sender.draggingLocation)
        Task { await model.addDroppedFavorites(urls, at: placement) }
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        if reordering || marker == .end {
            NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }
        if let marker, let folder {
            NSColor.controlAccentColor.setFill()
            let y = marker == .before(folder) ? bounds.minY : bounds.maxY - 2
            NSRect(x: 3, y: y, width: bounds.width - 6, height: 2).fill()
        }
    }
}
