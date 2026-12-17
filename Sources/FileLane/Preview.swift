import SwiftUI
import QuickLookThumbnailing
import UniformTypeIdentifiers
import FileLaneCore

struct Thumbnail: View {
    let url: URL
    let modified: Date?
    var folder = false
    var size: CGFloat
    @State private var image: NSImage?
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 80 * 1024 * 1024
        return cache
    }()
    var body: some View {
        let key = "\(url.path)|\(modified?.timeIntervalSince1970 ?? 0)|\(size)"
        Image(nsImage: image ?? NSWorkspace.shared.icon(for: folder ? .folder : .data))
            .resizable().scaledToFit().frame(maxWidth: size, maxHeight: size)
            .task(id: key) {
                if let found = Self.cache.object(forKey: key as NSString) { image = found; return }
                image = NSWorkspace.shared.icon(forFile: url.path)
                guard !folder else { return }
                let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size),
                                                          scale: 2, representationTypes: .thumbnail)
                let generator = QLThumbnailGenerator.shared
                let thumbnail = await withTaskCancellationHandler {
                    try? await generator.generateBestRepresentation(for: request)
                } onCancel: { generator.cancel(request) }
                guard !Task.isCancelled, let thumbnail else { return }
                let actual = thumbnail.nsImage
                Self.cache.setObject(actual, forKey: key as NSString, cost: Int(size * size * 16))
                image = actual
            }
    }
}

struct FileGrid: View {
    let model: Workspace
    let tab: BrowserTab
    @Bindable var pane: Pane
    let differences: [URL: Difference]
    @FocusState private var focus: Bool
    @State private var anchor: URL?
    @State private var cursor: URL?
    var photos: Bool { pane.layout == .photos }

    var body: some View {
        GeometryReader { viewport in
            grid(in: viewport.size)
        }
    }

    private func grid(in viewport: CGSize) -> some View {
        let columns = max(1, Int((viewport.width - 16) / (photos ? 174 : 115)))
        return ScrollViewReader { reader in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: photos ? 164 : 105), spacing: 10)], spacing: 12) {
                    ForEach(pane.items) { item in
                        cell(item).id(item.url)
                    }
                }
                .padding(13)
                .frame(maxWidth: .infinity, minHeight: viewport.height, alignment: .top)
                // Keep the click surface behind the cells, inside the scroll view.
                .background {
                    GridInput(click: { _ in clearSelection() }, open: clearSelection, menu: {
                        clearSelection()
                        return model.contextualMenu()
                    }, drag: { [] })
                }
            }
            .onChange(of: pane.selection) {
                if pane.selection.count == 1, let url = pane.selection.first { reader.scrollTo(url) }
            }
            .onChange(of: cursor) {
                if let cursor, pane.selection.count > 1 { reader.scrollTo(cursor) }
            }
            .onChange(of: pane.version) {
                if pane.selection.count == 1, let url = pane.selection.first { reader.scrollTo(url) }
            }
        }
        .focusable().focused($focus).focusEffectDisabled()
        .onChange(of: pane.focusToken) { if pane === tab.active { focus = true } }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            guard !pane.items.isEmpty, tab.active === pane else { return .ignored }
            let delta: Int
            switch press.key {
            case .leftArrow: delta = -1
            case .rightArrow: delta = 1
            case .upArrow: delta = -columns
            default: delta = columns
            }
            let current = cursor.flatMap { pane.selection.contains($0) ? $0 : nil }
            let index = pane.items.firstIndex { item in
                current.map { item.url == $0 } ?? pane.selection.contains(item.url)
            }
            let target = max(0, min(pane.items.count - 1, index.map { $0 + delta } ?? 0))
            let extend = press.modifiers.contains(.shift)
            if extend, anchor == nil, let index { anchor = pane.items[index].url }
            select(pane.items[target], modifiers: extend ? .shift : [])
            return .handled
        }
        .onKeyPress(.space) { model.window?.quickLook(); return .handled }
        .onKeyPress(.return) { model.rename(); return .handled }
        .background(Color.canvas)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { $0.isFileURL && $0.deletingLastPathComponent().path != pane.directory.path }
            guard !files.isEmpty else { return false }
            tab.focus(pane)
            model.transfer(files, to: pane, move: NSEvent.modifierFlags.contains(.command))
            return true
        }
    }

    private func clearSelection() {
        tab.focus(pane)
        focus = true
        anchor = nil
        cursor = nil
        pane.selection = []
    }

    private func select(_ item: FileItem, modifiers: NSEvent.ModifierFlags) {
        tab.focus(pane)
        focus = true
        cursor = item.url
        if modifiers.contains(.command) {
            if !pane.selection.insert(item.url).inserted { pane.selection.remove(item.url) }
        } else if modifiers.contains(.shift), let anchor,
                  let start = pane.items.firstIndex(where: { $0.url == anchor }),
                  let end = pane.items.firstIndex(of: item) {
            pane.selection = Set(pane.items[min(start, end)...max(start, end)].map(\.url))
            return
        } else {
            pane.selection = [item.url]
        }
        anchor = item.url
    }

    private func cell(_ item: FileItem) -> some View {
        let picked = pane.selection.contains(item.url)
        let size: CGFloat = photos ? 150 : 68
        return VStack(spacing: 7) {
            Thumbnail(url: item.url, modified: item.modified, folder: item.isDirectory, size: size)
                .frame(height: size)
            VStack(spacing: 3) {
                Text(item.name).font(.system(size: 12)).lineLimit(pane.sort == .name ? 2 : 1, reservesSpace: true)
                    .truncationMode(.middle).multilineTextAlignment(.center)
                if let subtitle = pane.sort.detail(for: item) {
                    Text(subtitle).font(.system(size: 11)).monospacedDigit().lineLimit(1)
                        .minimumScaleFactor(0.84).foregroundStyle(.secondary)
                        .help(pane.sort.title + " · " + subtitle)
                }
            }
        }
        .padding(8).frame(maxWidth: .infinity)
        .background(picked ? Color.ocean.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .topTrailing) {
            if differences[item.url] == .onlyHere { Image(systemName: "plus.circle.fill").foregroundStyle(.blue) }
            if differences[item.url] == .different { Image(systemName: "arrow.left.arrow.right.circle.fill").foregroundStyle(.orange) }
        }
        .contentShape(Rectangle()).help(item.url.path)
        .overlay {
            GridInput(click: { select(item, modifiers: $0) },
                      open: { tab.focus(pane); model.open(item) },
                      menu: { target(item); return model.contextualMenu() },
                      drag: { target(item); return pane.paths })
        }
    }

    private func target(_ item: FileItem) {
        tab.focus(pane)
        focus = true
        if !pane.selection.contains(item.url) { pane.selection = [item.url] }
    }
}

/// A single native dragging session carries every selected URL to Finder or the other pane.
struct GridInput: NSViewRepresentable {
    let click: (NSEvent.ModifierFlags) -> Void
    let open: () -> Void
    let menu: () -> NSMenu
    let drag: () -> [URL]
    func makeNSView(context: Context) -> Cell { Cell() }
    func updateNSView(_ view: Cell, context: Context) { view.handler = self }

    final class Cell: NSView, NSDraggingSource {
        var handler: GridInput?
        private var origin: NSPoint?
        private var modifiers: NSEvent.ModifierFlags = []
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            window is DesktopWindow || super.acceptsFirstMouse(for: event)
        }
        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control), let menu = menu(for: event) {
                origin = nil
                NSMenu.popUpContextMenu(menu, with: event, for: self)
                return
            }
            if event.clickCount == 2 { origin = nil; handler?.open() }
            else { origin = event.locationInWindow; modifiers = event.modifierFlags }
        }
        override func mouseUp(with event: NSEvent) {
            if origin != nil { handler?.click(modifiers) }
            origin = nil
        }
        override func menu(for event: NSEvent) -> NSMenu? { handler?.menu() }
        override func mouseDragged(with event: NSEvent) {
            guard let start = origin, let handler,
                  hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4 else { return }
            origin = nil
            let items = handler.drag().map { url in
                let entry = NSDraggingItem(pasteboardWriter: url as NSURL)
                let center = convert(event.locationInWindow, from: nil)
                entry.setDraggingFrame(NSRect(x: center.x - 16, y: center.y - 16, width: 32, height: 32),
                                       contents: NSWorkspace.shared.icon(forFile: url.path))
                return entry
            }
            if !items.isEmpty { beginDraggingSession(with: items, event: event, source: self).draggingFormation = .pile }
        }
        func draggingSession(_ session: NSDraggingSession,
                             sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? [.copy, .move, .generic] : .copy
        }
    }
}
