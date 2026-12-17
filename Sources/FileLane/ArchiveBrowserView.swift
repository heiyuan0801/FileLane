import SwiftUI
import FileLaneCore

struct ArchiveBrowserView: View {
    @Bindable var browser: ArchiveBrowser
    @FocusState private var searching: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            navigation
            Divider()
            table
            Divider()
            footer
        }
        .background(Color.cloud)
        .tint(.ocean)
        .overlay(alignment: .bottom) {
            if browser.job.running { ArchiveProgressView(job: browser.job) }
            else if browser.workspace.archiveJob.running { ArchiveProgressView(job: browser.workspace.archiveJob) }
        }
        .onAppear {
            // A language change rebuilds the table while the archive stays open.
            if browser.index != nil { DispatchQueue.main.async { browser.focusToken += 1 } }
        }
        .onChange(of: browser.searchToken) { searching = true }
    }

    private var toolbar: some View {
        HStack(spacing: 11) {
            Image(systemName: "doc.zipper").font(.system(size: 26, weight: .medium)).foregroundStyle(Color.ocean)
            VStack(alignment: .leading, spacing: 3) {
                Text(browser.url.lastPathComponent).lineLimit(1).truncationMode(.middle).font(.headline)
                HStack(spacing: 5) {
                    if let index = browser.index {
                        if index.encrypted { Image(systemName: "lock.fill").help(tr("加密压缩包")) }
                        Text(tr("共 %@", itemCount(index.members.count)))
                        if !browser.showHidden, index.hiddenCount > 0 {
                            Text(tr("含 %@ 个隐藏项", index.hiddenCount))
                        }
                        Text("·")
                        if index.sizeKnown {
                            Text(tr("解压后 %@", fileBytes(index.totalBytes)))
                        } else {
                            Text(tr("解压后大小未知"))
                        }
                    } else { Text(tr("压缩包")) }
                }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            HStack(spacing: 8) {
                IconButton("eye", tr("快速查看（空格）"), action: browser.quickLook).disabled(!browser.canPreview)
                Button(tr("提取所选…")) { browser.extract(selectedOnly: true) }.disabled(browser.selection.isEmpty)
                Menu {
                    Button(tr("解压到同名文件夹")) { browser.extract(choose: false, layout: .folder) }
                    Button(tr("解压到此处")) { browser.extract(choose: false) }
                    Button(tr("解压到…")) { browser.extract() }
                } label: {
                    Label(tr("解压全部…"), systemImage: "arrow.down.to.line")
                } primaryAction: {
                    browser.extract()
                }
                .fixedSize()
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
            .disabled(browser.index == nil || browser.job.running || browser.workspace.archiveJob.running)
        }.padding(.horizontal, 19).padding(.vertical, 12)
    }

    private var navigation: some View {
        HStack(spacing: 4) {
            IconButton("chevron.left", tr("后退"), action: browser.back).disabled(browser.history.isEmpty)
            IconButton("chevron.right", tr("前进"), action: browser.forward).disabled(browser.future.isEmpty)
            IconButton("arrow.up", tr("上级文件夹"), action: browser.up).disabled(browser.folder.isEmpty)
            breadcrumbs
            Spacer(minLength: 6)
            SortControl(listing: browser, compact: true).disabled(browser.index == nil)
            IconButton("eye.slash", browser.workspace.keyboard.hint(.hidden, browser.showHidden ? tr("不显示隐藏文件") : tr("显示隐藏文件")),
                       active: browser.showHidden, action: browser.toggleHidden).disabled(browser.index == nil)
            IconButton("arrow.clockwise", tr("重新读取压缩包"), action: browser.reload).disabled(browser.job.running)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(tr("搜索包内文件"), text: $browser.query)
                    .textFieldStyle(.plain).focused($searching).onSubmit { browser.focusToken += 1 }
                    .onExitCommand { browser.query = ""; browser.focusToken += 1 }
                    .help(tr("搜索当前目录和子目录，也可以输入 ext:pdf 等筛选条件"))
                if !browser.query.isEmpty {
                    Button { browser.query = ""; browser.focusToken += 1 } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).accessibilityLabel(tr("清空搜索"))
                }
            }.padding(.horizontal, 9).frame(width: 183, height: 28)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(searching ? Color.ocean : .clear, lineWidth: 1.4))
            .disabled(browser.index == nil)
        }.padding(.vertical, 7).padding(.horizontal, 12).background(Color.canvas)
    }

    private var breadcrumbs: some View {
        var parts = [ArchiveMember]()
        var next = browser.index?.member(at: browser.folder)
        while let member = next {
            parts.append(member)
            next = browser.index?.member(at: member.parent)
        }
        return HStack(spacing: 6) {
            Button { browser.go("") } label: {
                Label(tr("根目录"), systemImage: "archivebox").foregroundStyle(browser.folder.isEmpty ? Color.ink : Color.secondary)
            }.fixedSize()
            if parts.count > 3 {
                Menu {
                    ForEach(parts.dropFirst(2).reversed()) { member in
                        Button(member.name) { browser.go(member.path) }
                    }
                } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize()
            }
            ForEach(parts.prefix(parts.count > 3 ? 2 : 3).reversed()) { member in
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                Button(member.name) { browser.go(member.path) }.help(member.path)
                    .foregroundStyle(member.path == browser.folder ? Color.ink : Color.secondary)
            }
        }.font(.callout.weight(.medium)).buttonStyle(.plain).lineLimit(1).truncationMode(.middle)
    }

    private var table: some View {
        FileTable(items: browser.items, selection: $browser.selection, sort: browser.sort, ascending: browser.ascending,
                  differences: [:], compact: false, showParent: browser.searching, focusToken: browser.focusToken,
                  onFocus: {}, onOpen: browser.openRow, onSort: browser.order, onQuickLook: browser.quickLook,
                  onRename: browser.openSelection, menu: browser.menu, onDropFiles: { _, _ in }, readOnly: true)
            .overlay {
                if let error = browser.error {
                    VStack(spacing: 11) {
                        Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                        Text(error).font(.callout).lineLimit(5).multilineTextAlignment(.center).frame(maxWidth: 435)
                        Button(tr("重新读取"), action: browser.reload)
                    }.padding(26)
                } else if browser.loading {
                    ProgressView().controlSize(.small)
                } else if browser.index != nil && browser.items.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: browser.searching ? "magnifyingglass" : "archivebox").font(.largeTitle)
                        Text(browser.searching ? tr("没有匹配的文件") : tr("这里是空的"))
                        if !browser.showHidden, (browser.index?.hiddenCount ?? 0) > 0 {
                            Button(tr("显示隐藏文件"), action: browser.toggleHidden).buttonStyle(.link)
                        }
                    }.foregroundStyle(.secondary)
                }
            }
    }

    private var footer: some View {
        HStack(spacing: 9) {
            Text(itemCount(browser.items.count))
            if !browser.selection.isEmpty { Text(tr("已选择 %@ 项", browser.selection.count)) }
            Spacer()
            if let first = browser.written.first {
                Text(tr("已写入 %@", first.deletingLastPathComponent().path)).lineLimit(1).truncationMode(.middle)
                Button(tr("显示结果"), action: browser.showResults).buttonStyle(.link)
            } else {
                Label(tr("只读浏览"), systemImage: "lock")
                Text("·")
                Text(tr("空格快速查看"))
            }
        }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 18).frame(height: 35)
    }
}
