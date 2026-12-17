import SwiftUI
import FileLaneCore

extension Color {
    static let ink = Color(nsColor: .labelColor)
    static let canvas = Color(nsColor: .textBackgroundColor)
    static let line = Color(nsColor: .separatorColor).opacity(0.62)
    static let cloud = Color(nsColor: .windowBackgroundColor)
    static let ocean = Color(nsColor: NSColor(name: "FileLaneAccent") { appearance in
        if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
            return NSColor(srgbRed: 0.38, green: 0.68, blue: 1, alpha: 1)
        }
        return NSColor(srgbRed: 0.10, green: 0.40, blue: 0.88, alpha: 1)
    })
}

struct IconButton: View {
    let symbol: String
    let hint: String
    var active = false
    var action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled
    init(_ symbol: String, _ hint: String, active: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.hint = hint
        self.active = active
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? Color.ocean : Color.ink.opacity(enabled ? 0.77 : 0.26))
                .frame(width: 30, height: 29).contentShape(Rectangle())
                .background(active ? Color.ocean.opacity(0.12) : Color.primary.opacity(hover && enabled ? 0.065 : 0),
                            in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain).onHover { hover = $0 }.help(hint).accessibilityLabel(hint)
    }
}

struct Explorer: View {
    @Bindable var model: Workspace
    @State private var draggingInspector: CGFloat?
    @State private var draggingSidebar: CGFloat?
    @State private var overSidebarDivider = false
    @State private var overDivider = false
    var body: some View {
        GeometryReader { geo in
            let split = model.tab.second != nil
            let width = SidebarSizing.width(draggingSidebar ?? model.navigation.width, window: geo.size.width, split: split)
            let room = geo.size.width - (model.sidebar ? width : 0)
            let showPreview = model.inspector && room >= InspectorSizing.requiredRoom(split: split)
            let inspectorWidth = InspectorSizing.width(preference: draggingInspector ?? model.inspectorWidth,
                                                       room: room, split: split)
            HStack(spacing: 0) {
                if model.sidebar {
                    Sidebar(model: model).frame(width: width)
                        .overlay(alignment: .trailing) {
                            Rectangle()
                                .fill(overSidebarDivider || draggingSidebar != nil ? Color.ocean.opacity(0.65) : Color.line)
                                .frame(width: overSidebarDivider || draggingSidebar != nil ? 2 : 1)
                                .overlay {
                                    PaneDivider(side: .sidebar, width: width) { requested, final in
                                        let adjusted = requested.map {
                                            SidebarSizing.width($0, window: geo.size.width, split: split)
                                        }
                                        if final { model.navigation.width = adjusted }
                                        draggingSidebar = final ? nil : adjusted
                                    }.frame(width: 9).onHover { overSidebarDivider = $0 }
                                }
                        }
                        .onDisappear { draggingSidebar = nil; overSidebarDivider = false }
                }
                VStack(spacing: 0) {
                    NavigationBar(model: model, width: room, preview: showPreview)
                    Divider()
                    HStack(spacing: 0) {
                        ForEach(model.tab.panes) { pane in
                            if pane === model.tab.second { Divider() }
                            DirectoryView(model: model, tab: model.tab, pane: pane)
                                .frame(maxWidth: .infinity)
                        }
                        if showPreview {
                            Inspector(model: model, pane: model.pane, width: inspectorWidth)
                                .frame(width: inspectorWidth)
                                .overlay(alignment: .leading) {
                                    Rectangle()
                                        .fill(overDivider || draggingInspector != nil ? Color.ocean.opacity(0.65) : Color.line)
                                        .frame(width: overDivider || draggingInspector != nil ? 2 : 1)
                                        .overlay {
                                            PaneDivider(side: .inspector, width: inspectorWidth) { requested, final in
                                                let width = requested.map {
                                                    InspectorSizing.width(preference: $0, room: room, split: split)
                                                }
                                                if final { model.inspectorWidth = width }
                                                draggingInspector = final ? nil : width
                                            }
                                            .frame(width: 9).onHover { overDivider = $0 }
                                        }
                                }
                                .onDisappear { draggingInspector = nil; overDivider = false }
                        }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if model.archiveJob.running {
                    ArchiveProgressView(job: model.archiveJob)
                } else if let text = model.busy ?? model.message {
                    HStack(spacing: 8) {
                        if model.busy != nil { ProgressView().controlSize(.small) }
                        Text(text).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        if model.busy == nil && !model.recentOutput.isEmpty {
                            Button(tr("显示结果")) { model.revealArchiveOutput(model.recentOutput) }.buttonStyle(.link)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule()).shadow(color: .black.opacity(0.14), radius: 8, y: 2)
                    .padding(.bottom, 44).allowsHitTesting(!model.recentOutput.isEmpty)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(Color.canvas).ignoresSafeArea().tint(.ocean)
    }
}

private struct NavigationBar: View {
    let model: Workspace
    let width: CGFloat
    let preview: Bool
    @State private var address = ""
    @State private var editing = false
    @FocusState private var locationFocused: Bool
    @FocusState private var searching: Bool
    private var pane: Pane { model.pane }
    var body: some View {
        HStack(spacing: 6) {
            if !model.sidebar {
                IconButton("sidebar.left", tr("显示侧边栏")) { model.sidebar = true }
                    .padding(.leading, 72)
            }
            HStack(spacing: 0) {
                IconButton("chevron.left", tr("后退  ⌘[")) { pane.back() }.disabled(pane.backStack.isEmpty)
                IconButton("chevron.right", tr("前进  ⌘]")) { pane.forward() }.disabled(pane.forwardStack.isEmpty)
                IconButton("arrow.up", tr("上级文件夹  ⌘↑")) { pane.up() }.disabled(pane.directory.path == "/")
            }
            HStack(spacing: 5) {
                if editing {
                    TextField(tr("输入路径"), text: $address)
                        .textFieldStyle(.plain).focused($locationFocused)
                        .onSubmit { editing = false; model.visit(address) }
                        .onExitCommand { editing = false; pane.focusToken += 1 }
                        .onChange(of: locationFocused) { if !locationFocused { editing = false } }
                } else {
                    Breadcrumbs(model: model, url: pane.directory)
                }
                Spacer(minLength: 0)
                IconButton("arrow.clockwise", model.keyboard.hint(.refresh)) { pane.load() }
            }
            .padding(.leading, 10).padding(.trailing, 2).frame(maxWidth: .infinity).frame(height: 32)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle()).onTapGesture { editPath() }
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(locationFocused ? Color.ocean : Color.clear, lineWidth: 1.5))
            searchBox
            IconButton("rectangle.split.2x1", model.keyboard.hint(.split), active: model.tab.second != nil) { model.tab.split(model.defaults) }
            IconButton("sidebar.right", model.keyboard.hint(.inspector), active: preview) {
                model.toggleInspector()
            }
        }
        .padding(.horizontal, 14).padding(.top, 7).frame(height: 61)
        .background(Color.canvas).background(WindowDrag())
        .onChange(of: model.locationToken) { editPath() }
        .onChange(of: model.searchToken) { searching = true }
        .onChange(of: pane.id) { editing = false }
        .onChange(of: pane.directory) { editing = false }
    }

    private var searchBox: some View {
        @Bindable var p = pane
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(tr("搜索"), text: $p.query).textFieldStyle(.plain).focused($searching)
                .onExitCommand { pane.query = ""; searching = false; pane.focusToken += 1 }
                .onSubmit { pane.focusToken += 1 }
            if !pane.query.isEmpty {
                Button { pane.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).accessibilityLabel(tr("清空搜索"))
            } else if !searching && width > 740 {
                Text("⌘F").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10).frame(width: width > 940 ? 204 : (width > 740 ? 158 : 115), height: 32)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(searching ? Color.ocean : Color.clear, lineWidth: 1.5))
        .help(tr("按名称搜索，可组合 ext:png,jpg、size:>1MB、type:folder"))
    }

    private func editPath() {
        address = pane.directory.path
        editing = true
        DispatchQueue.main.async { locationFocused = true }
    }
}

private struct Breadcrumbs: View {
    let model: Workspace
    let url: URL
    var components: [URL] {
        var components = [url]
        var parent = url
        while parent.path != "/" && parent.path != NSHomeDirectory() {
            parent = parent.deletingLastPathComponent()
            components.insert(parent, at: 0)
        }
        return components
    }

    var body: some View {
        let parts = components
        ViewThatFits(in: .horizontal) {
            row(parts, count: 5).fixedSize()
            row(parts, count: 3).fixedSize()
            row(parts, count: 2).fixedSize()
            row(parts, count: 1)
        }
    }
    func row(_ parts: [URL], count: Int) -> some View {
        HStack(spacing: 7) {
            Menu {
                ForEach(parts.reversed(), id: \.self) { folder in
                    Button(folder.title) { model.pane.go(folder) }
                }
                Divider()
                FolderCommands(model: model, directory: url)
                Button(tr("输入路径…")) { model.locationToken += 1 }
            } label: {
                Image(systemName: parts.count > count ? "ellipsis.circle" : "folder.fill").foregroundStyle(.blue)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(url.path)
            ForEach(parts.suffix(count), id: \.self) { folder in
                Button(folder.title) {
                    if folder == url { model.locationToken += 1 } else { model.pane.go(folder) }
                }
                .buttonStyle(.plain).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(folder == url ? .primary : .secondary)
                .fontWeight(folder == url ? .medium : .regular).help(folder.path)
                .contextMenu {
                    Button(tr("在新标签页中打开")) { model.newTab(folder) }
                    FolderCommands(model: model, directory: folder)
                }
                if folder != url {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                }
            }
        }
    }
}

struct WindowDrag: NSViewRepresentable {
    final class Handle: NSView {
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.zoom(nil) }
            else { window?.performDrag(with: event) }
        }
    }
    func makeNSView(context: Context) -> NSView { Handle() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
