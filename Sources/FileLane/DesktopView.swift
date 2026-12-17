import SwiftUI
import FileLaneCore

struct DesktopView: View {
    let model: Workspace
    let insets: DesktopInsets
    private var desktop: DesktopController { model.desktop }
    private var pane: Pane { desktop.pane }

    var body: some View {
        ZStack {
            Landscape().ignoresSafeArea()
            VStack(spacing: 16) {
                toolbar
                if let error = pane.error {
                    ContentUnavailableView {
                        Label(tr("无法读取桌面文件夹"), systemImage: "folder.badge.questionmark")
                    } description: { Text(error) } actions: {
                        Button(tr("选择文件夹…")) { desktop.chooseRoot() }
                        Button(tr("刷新")) { pane.load() }
                    }
                } else {
                    grid.id(pane.id)
                }
                if desktop.showVolumes, !model.navigation.volumes.items.isEmpty { drives }
            }
            .overlay(alignment: .bottom) {
                if let status = model.busy ?? model.message {
                    HStack {
                        if model.busy != nil { ProgressView().controlSize(.small) }
                        Text(status).lineLimit(2).truncationMode(.middle)
                    }.padding(12).glassTile().padding(.bottom, 78).allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 26).padding(.vertical, 20).padding(insets.padding)
        }
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { $0.isFileURL && $0.deletingLastPathComponent().path != pane.directory.path }
            guard !files.isEmpty, pane.error == nil, model.busy == nil else { return false }
            model.transfer(files, to: pane, move: false)
            return true
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("FileLane 桌面")).font(.system(size: 15, weight: .semibold))
                    HStack(spacing: 5) {
                        Text(desktop.root.title).lineLimit(1).truncationMode(.middle)
                        Text("·")
                        Text(itemCount(pane.items.count)).fixedSize()
                    }.font(.callout).foregroundStyle(.white.opacity(0.78))
                }.help(desktop.root.path)
                if pane.loading { ProgressView().controlSize(.small) }
            }.padding(.leading, 10).padding(.trailing, 18).frame(height: 54).glassTile()
            Spacer(minLength: 0)
            if desktop.inFront {
                Button { desktop.dismissFront() } label: {
                    HStack(spacing: 8) {
                        Text(tr("收起桌面"))
                        Text("esc").font(.system(size: 11, weight: .medium, design: .rounded))
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                    }.padding(.horizontal, 14).frame(height: 42).glassTile()
                }.buttonStyle(.plain)
            }
            HStack(spacing: 4) {
                control("macwindow", tr("在 FileLane 中打开")) { desktop.openFolder(desktop.root) }
                control("arrow.clockwise", tr("刷新")) { pane.load(); model.refreshVolumes() }
                control("slider.horizontal.3", tr("桌面与系统")) { model.showSettings(.integration) }
                Divider().frame(height: 18).padding(.horizontal, 4)
                control("power", tr("退出桌面模式")) { desktop.setEnabled(false) }
            }.padding(5).glassTile()
        }
    }

    private func control(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium))
                .frame(width: 33, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    private var grid: some View {
        let iconSize = CGFloat(desktop.iconSize)
        return GeometryReader { geometry in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: iconSize + 52), spacing: 10)], spacing: 12) {
                    ForEach(pane.items) { item in
                        tile(item, size: iconSize)
                    }
                }
                .padding(5)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
                .background {
                    GridInput(click: { _ in pane.selection = [] }, open: { pane.selection = [] },
                              menu: { context(nil) }, drag: { [] })
                }
            }.overlay {
                if !pane.loading && pane.items.isEmpty {
                    Label(tr("文件夹为空"), systemImage: "folder").font(.title3)
                        .padding().glassTile().allowsHitTesting(false)
                }
            }
        }
    }

    private func tile(_ item: FileItem, size: CGFloat) -> some View {
        let chosen = pane.selection.contains(item.url)
        return VStack(spacing: 7) {
            Thumbnail(url: item.url, modified: item.modified, folder: item.isDirectory, size: size)
                .frame(height: size).shadow(color: .black.opacity(0.24), radius: 5, y: 3)
            Text(item.name).font(.system(size: 13, weight: .medium))
                .lineLimit(2, reservesSpace: true).truncationMode(.middle).multilineTextAlignment(.center)
                .shadow(color: .black.opacity(0.9), radius: 2, y: 1)
        }
        .padding(8).frame(maxWidth: .infinity)
        .background(.white.opacity(chosen ? 0.19 : 0), in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(chosen ? 0.42 : 0)) }
        .overlay {
            GridInput(click: { desktop.select(item, extending: $0.contains(.command)) },
                      open: { desktop.open(item) }, menu: { context(item) },
                      drag: {
                          if !chosen { pane.selection = [item.url] }
                          return pane.paths
                      })
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(item.name).accessibilityAddTraits(.isButton)
        .accessibilityAction { desktop.open(item) }.help(item.url.path)
    }

    private func context(_ item: FileItem?) -> NSMenu {
        let menu = NSMenu()
        if let item {
            if !pane.selection.contains(item.url) { pane.selection = [item.url] }
            let urls = pane.paths
            let selected = pane.selected
            if selected.count > 1, selected.allSatisfy(\.isDirectory) {
                menu.add(tr("在 FileLane 中打开"), icon: "macwindow") {
                    model.bringForward()
                    model.receive(selected.map { .folder($0.url.asFolder) })
                }
            } else if selected.count == 1 {
                menu.add(item.isDirectory ? tr("在 FileLane 中打开") : tr("打开"), icon: "arrow.up.forward.app") {
                    desktop.open(item)
                }
                model.addOpenWithMenu(to: menu, file: item.url)
            }
            menu.add(tr("快速查看"), icon: "eye") { desktop.window?.presentPreview(urls) }
            menu.add(tr("在 FileLane 中定位"), icon: "scope") { model.bringForward(); model.receiveLocations(urls) }
            menu.addItem(.separator())
            menu.add(tr("重命名…"), icon: "pencil") { desktop.edit(.rename) }
            model.command(menu, .copy, icon: "doc.on.doc") { desktop.edit(.copy) }
            model.command(menu, .cut, icon: "scissors") { desktop.edit(.cut) }
            menu.add(tr("复制路径"), icon: "link") { model.copyText(urls.map(\.path), confirmation: tr("已复制路径")) }
        } else {
            pane.selection = []
            menu.add(tr("在 FileLane 中打开"), icon: "macwindow") { desktop.openFolder(desktop.root) }
            model.command(menu, .newFolder, icon: "folder.badge.plus") { desktop.edit(.newFolder) }
            model.command(menu, .newFile, icon: "doc.badge.plus") { desktop.edit(.newFile) }
            model.command(menu, .paste, icon: "doc.on.clipboard") { desktop.edit(.paste) }
            menu.addItem(.separator())
            menu.add(tr("刷新"), icon: "arrow.clockwise") { pane.load(); model.refreshVolumes() }
            model.addSorting(to: menu, fixed: pane)
        }
        if let folder = pane.terminalDirectory {
            menu.add(tr("在终端中打开"), icon: "terminal") { model.openTerminal(at: folder) }
        }
        if item != nil {
            model.command(menu, .trash, icon: "trash") { desktop.edit(.trash) }
        }
        menu.addItem(.separator())
        menu.add(tr("桌面与系统…"), icon: "slider.horizontal.3") { model.showSettings(.integration) }
        menu.add(tr("退出桌面模式"), icon: "power") { desktop.setEnabled(false) }
        return menu
    }

    private var drives: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(model.navigation.volumes.items) { volume in
                    Button { desktop.openFolder(volume.url) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: volume.symbol).font(.system(size: 22)).foregroundStyle(.mint)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(volume.title).font(.headline).lineLimit(1).truncationMode(.middle)
                                Text(volume.availableText).font(.caption).foregroundStyle(.white.opacity(0.75))
                                if let fraction = volume.usedFraction {
                                    ProgressView(value: fraction).tint(fraction > 0.93 ? .orange : .mint)
                                        .frame(width: 128).controlSize(.mini)
                                }
                            }.frame(width: 140, alignment: .leading)
                        }.padding(.horizontal, 16).frame(height: 66).glassTile()
                    }.buttonStyle(.plain).help(volume.capacityText)
                }
            }
        }.fixedSize(horizontal: false, vertical: true)
    }
}

private extension View {
    func glassTile() -> some View {
        background(.black.opacity(0.23), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(.white.opacity(0.17)) }
    }
}

/// Vector wallpaper, redrawn only when the frame changes.
private struct Landscape: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.055, green: 0.12, blue: 0.25),
                                Color(red: 0.10, green: 0.34, blue: 0.49),
                                Color(red: 0.38, green: 0.69, blue: 0.71)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
        .overlay {
            Canvas { context, size in
                let w = size.width, h = size.height
                let light = CGPoint(x: w * 0.74, y: h * 0.68)
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
                    Gradient(colors: [.mint.opacity(0.58), .clear]), center: light,
                    startRadius: 0, endRadius: h * 0.73))
                for index in 0..<5 {
                    let i = CGFloat(index)
                    var wave = Path()
                    wave.move(to: CGPoint(x: 0, y: h * (0.41 + i * 0.115)))
                    wave.addCurve(to: CGPoint(x: w, y: h * (0.66 + 0.078 * i)),
                                  control1: CGPoint(x: w * (0.28 + 0.05 * i), y: h * (0.37 + i * 0.23)),
                                  control2: CGPoint(x: w * (0.60 + 0.02 * i), y: h * (1.16 - 0.18 * i)))
                    wave.addLine(to: CGPoint(x: w, y: h))
                    wave.addLine(to: CGPoint(x: 0, y: h))
                    wave.closeSubpath()
                    context.fill(wave, with: .linearGradient(
                        Gradient(colors: [Color(red: 0.02, green: 0.09, blue: 0.22).opacity(0.65),
                                          Color(red: 0.08, green: 0.37, blue: 0.45).opacity(0.20 + i * 0.06),
                                          Color(red: 0.02, green: 0.13, blue: 0.24).opacity(0.63)]),
                        startPoint: .zero, endPoint: CGPoint(x: w, y: h)))
                    context.stroke(wave, with: .color(.white.opacity(0.12)), lineWidth: 0.7)
                }
            }
        }.allowsHitTesting(false)
    }
}
