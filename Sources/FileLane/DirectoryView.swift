import SwiftUI
import FileLaneCore

struct DirectoryView: View {
    let model: Workspace
    @Bindable var tab: BrowserTab
    @Bindable var pane: Pane
    @State private var observer = UUID()
    @State private var showLoadingHelp = false
    @State private var differences: [URL: Difference] = [:]
    var active: Bool { tab.active === pane }
    var other: Pane? { pane === tab.first ? tab.second : tab.first }
    var canCompare: Bool {
        guard let other else { return false }
        return !pane.loading && !other.loading && !pane.searching && !other.searching && pane.layout != .photos && other.layout != .photos
            && pane.error == nil && other.error == nil
    }

    private struct Comparison: Equatable {
        let enabled: Bool
        let first: Int
        let second: Int?
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                tools(width: geo.size.width)
                if pane.searching { scope }
                else if tab.comparing && canCompare { legend }
                Divider()
                ZStack {
                    if pane.layout == .details {
                        table(compact: geo.size.width < 575)
                    } else {
                        FileGrid(model: model, tab: tab, pane: pane, differences: differences)
                    }
                    if pane.items.isEmpty { placeholder }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                status
            }
            .background(Color.canvas)
            .overlay(alignment: .top) {
                if tab.second != nil && active {
                    Rectangle().fill(Color.ocean).frame(height: 2)
                }
            }
        }
        .onAppear {
            pane.appear(observer: observer)
            if active { DispatchQueue.main.async { pane.focusToken += 1 } }
        }
        .onDisappear { pane.disappear(observer: observer) }
        .onChange(of: pane.available) { model.navigation.volumes.sync(pane) }
        .onChange(of: pane.layout) { if active { DispatchQueue.main.async { pane.focusToken += 1 } } }
        .task(id: Comparison(enabled: tab.comparing && canCompare, first: pane.version, second: other?.version)) {
            differences = [:]
            guard tab.comparing, canCompare, let other else { return }
            let items = pane.items, peers = other.items
            let changes = await Task.detached { Catalog.compare(items, with: peers) }.value
            if !Task.isCancelled { differences = changes }
        }
    }

    private func activate() {
        tab.focus(pane)
        pane.focusToken += 1
    }

    private func tools(width: CGFloat) -> some View {
        HStack(spacing: 4) {
            Button { activate() } label: {
                HStack(spacing: 8) {
                    if width >= 368 {
                        Image(systemName: pane.searching ? "magnifyingglass" : "folder.fill")
                            .font(.system(size: 19)).foregroundStyle(Color.ocean.gradient)
                    }
                    Text(pane.globalSearch ? tr("这台 Mac") : pane.directory.title).font(.system(size: width < 400 ? 14 : 17, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    if width > 605 {
                        Text("\(pane.items.count)").foregroundStyle(.secondary).font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 7).padding(.vertical, 3).background(.primary.opacity(0.06), in: Capsule())
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(pane.directory.path)
            if pane.loading { ProgressView().controlSize(.small) }
            if tab.second != nil {
                IconButton("arrow.left.arrow.right", tr("比较两栏的同层元数据"), active: tab.comparing && canCompare) {
                    activate()
                    tab.comparing.toggle()
                }.disabled(!canCompare)
            }
            if width >= 362 && !pane.globalSearch {
                IconButton("folder.badge.plus", model.keyboard.hint(.newFolder)) { activate(); model.create(folder: true) }
            }
            if width > 555 {
                HStack(spacing: 1) {
                    ForEach(Layout.allCases, id: \.self) { layout in
                        IconButton(layout.symbol, model.keyboard.hint(layout.shortcut), active: pane.layout == layout) {
                            activate()
                            pane.setLayout(layout)
                        }
                    }
                }.padding(2).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            } else {
                Menu {
                    ForEach(Layout.allCases, id: \.self) { layout in
                        Button { activate(); pane.setLayout(layout) } label: { Label(layout.title, systemImage: layout.symbol) }
                    }
                } label: { Image(systemName: pane.layout.symbol).frame(width: 27, height: 29) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(tr("切换视图"))
            }
            SortControl(listing: pane, compact: width < 515, activate: activate)
            actions
        }
        .padding(.leading, width > 490 ? 18 : 12).padding(.trailing, 12)
        .frame(height: 54)
        .background(active ? Color.canvas : Color.cloud.opacity(0.6))
    }

    private var actions: some View {
        Menu {
            if !pane.globalSearch {
                Button(tr("新建文件夹…")) { activate(); model.create(folder: true) }
                Button(tr("新建文件…")) { activate(); model.create(folder: false) }
                Button(tr("在新标签页中打开")) { model.newTab(pane.directory) }
                FolderCommands(model: model, directory: pane.directory)
                Divider()
            }
            if !pane.selection.isEmpty {
                if pane.selection.count == 1, let archive = pane.selected.first, archive.isArchive {
                    Button(tr("浏览压缩包")) { activate(); model.browseArchive(archive.url) }
                    Button(tr("解压到…")) { activate(); model.chooseExtraction(archive.url) }
                }
                Button(tr("压缩为 ZIP")) { activate(); model.compress(pane.paths) }
                Button(tr("压缩到…")) { activate(); model.chooseCompression(pane.paths) }
                Divider()
            }
            Button(pane.hidden ? tr("不显示隐藏文件") : tr("显示隐藏文件")) { model.toggleHidden() }
            if !pane.globalSearch { Button(tr("粘贴")) { activate(); model.paste() } }
            if let other {
                Divider()
                Button(tab.comparing ? tr("结束比较") : tr("按名称和元数据比较")) { tab.comparing.toggle() }.disabled(!canCompare)
                Button(tr("复制所选项到另一栏")) { model.transfer(pane.paths, to: other, move: false) }.disabled(pane.selection.isEmpty)
                Button(tr("移动所选项到另一栏")) { model.transfer(pane.paths, to: other, move: true) }.disabled(pane.selection.isEmpty)
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 15, weight: .medium)).frame(width: 29, height: 29)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(tr("更多操作"))
    }

    private var scope: some View {
        HStack {
            Spacer(minLength: 0)
            Picker(tr("范围"), selection: $pane.scope) {
                Text(tr("当前目录")).tag(SearchScope.folder)
                Text(tr("含子目录")).tag(SearchScope.descendants)
                Text(tr("这台 Mac")).tag(SearchScope.mac)
            }.labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
                .help(tr("这台 Mac 使用 Spotlight，仅包含已编入系统索引的位置。"))
            Spacer(minLength: 0)
            IconButton("xmark", tr("结束搜索")) { pane.query = "" }
        }.padding(.horizontal, 14).padding(.bottom, 8)
    }

    private var legend: some View {
        HStack(spacing: 6) {
            Image(systemName: "plus.circle.fill").foregroundStyle(.blue)
            Text(tr("仅此栏"))
            Image(systemName: "arrow.left.arrow.right.circle.fill").foregroundStyle(.orange)
            Text(tr("属性不同"))
            Spacer(minLength: 0)
            Text(tr("仅同层")).foregroundStyle(.secondary)
        }
        .font(.caption).padding(.horizontal, 14).padding(.bottom, 10)
        .help(tr("按名称、种类、大小与修改时间比较。不会核对文件内容或深入同名文件夹。"))
    }

    private func table(compact: Bool) -> some View {
        FileTable(items: pane.items, selection: $pane.selection, sort: pane.sort, ascending: pane.ascending,
                  differences: differences, compact: compact, showParent: pane.scope != .folder && pane.searching,
                  focusToken: pane.focusToken, onFocus: { tab.focus(pane) },
                  onOpen: { tab.focus(pane); model.open($0) }, onSort: pane.order,
                  onQuickLook: { model.window?.quickLook() }, onRename: { model.rename(in: pane) }, menu: model.contextualMenu,
                  onDropFiles: { model.transfer($0, to: pane, move: $1) })
    }

    @ViewBuilder private var placeholder: some View {
        if pane.loading {
            VStack(spacing: 12) {
                ProgressView().allowsHitTesting(false)
                if showLoadingHelp {
                    Text(pane.searching ? tr("仍在搜索…") : tr("仍在读取文件夹…")).font(.headline)
                    if !pane.searching {
                        Text(tr("请检查磁盘连接和 macOS 文件访问提示。"))
                            .foregroundStyle(.secondary).font(.callout).multilineTextAlignment(.center)
                    }
                    Button(pane.searching ? tr("停止搜索") : (pane.backStack.isEmpty ? tr("前往个人目录") : tr("返回上一位置"))) {
                        activate()
                        if pane.searching { pane.query = "" }
                        else if pane.backStack.isEmpty { pane.go(FileManager.default.homeDirectoryForCurrentUser) }
                        else { pane.back() }
                    }
                }
            }
            .task(id: pane.version) {
                showLoadingHelp = false
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                showLoadingHelp = true
            }
        } else if let error = pane.error {
            VStack(spacing: 10) {
                Image(systemName: "folder.badge.questionmark").font(.largeTitle).foregroundStyle(.secondary)
                Text(pane.globalSearch ? tr("Spotlight 搜索失败") : tr("无法读取文件夹")).font(.headline)
                Text(error).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack {
                    if !pane.globalSearch { Button(tr("重新选择…")) { activate(); model.chooseFolder() } }
                    Button(tr("重试")) { pane.load() }
                }
            }.padding()
        } else {
            VStack(spacing: 10) {
                Image(systemName: pane.searching ? "magnifyingglass" : pane.layout.symbol)
                    .font(.system(size: 32, weight: .light)).foregroundStyle(.tertiary)
                Text(pane.searching ? tr("没有匹配的项目") : (pane.layout == .photos ? tr("当前目录没有图片") : tr("文件夹为空")))
                    .font(.headline).foregroundStyle(.secondary)
                if pane.layout == .photos {
                    Button(tr("查看全部文件")) { pane.setLayout(.details) }
                } else if pane.searching {
                    Button(tr("清除搜索")) { pane.query = "" }
                } else {
                    Text(model.keyboard.hint(.newFolder, tr("拖入文件或新建文件夹"))).font(.callout).foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                }
            }
            .allowsHitTesting(pane.searching || pane.layout == .photos)
        }
    }

    private var status: some View {
        HStack(spacing: 8) {
            Text(itemCount(pane.items.count))
            if !pane.selection.isEmpty { Text(tr("已选 %@ 项", pane.selection.count)).foregroundStyle(Color.ocean) }
            Spacer(minLength: 0)
            if pane.globalSearch {
                Text(pane.resultsLimited ? tr("结果已截断，请缩小范围") : "Spotlight")
                    .foregroundStyle(pane.resultsLimited ? Color.orange : .secondary)
                    .help(tr("仅检索系统索引，最多检查 2,000 个候选项"))
            } else if let available = model.navigation.volumes.reading(for: pane)?.free ?? pane.available {
                Text(tr("%@ 可用", fileBytes(available)))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            IconButton(pane.hidden ? "eye" : "eye.slash", model.keyboard.hint(.hidden), active: pane.hidden) { model.toggleHidden() }
        }
        .font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.leading, 16).padding(.trailing, 8)
        .frame(height: 34).background(Color.cloud.opacity(0.38))
    }
}
