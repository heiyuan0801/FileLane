import AppKit
import SwiftUI
import FileLaneCore

struct FileOrder: Equatable, Codable, Sendable {
    var key: SortKey = .name
    var ascending = true
    var foldersFirst = true

    static func load(from defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: "defaultOrder"),
              let saved = try? JSONDecoder().decode(Self.self, from: data) else { return FileOrder() }
        return saved
    }

    func save(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: "defaultOrder")
    }

    func sorted(_ items: [FileItem]) async throws -> [FileItem] {
        let sort = Task.detached(priority: .userInitiated) {
            var rows = items
            try Catalog.sortItems(&rows, by: key, ascending: ascending, foldersFirst: foldersFirst)
            return rows
        }
        return try await withTaskCancellationHandler {
            try await sort.value
        } onCancel: { sort.cancel() }
    }
}

@MainActor
protocol SortableListing: AnyObject {
    var ordering: FileOrder { get }
    var availableKeys: [SortKey] { get }
    func applyOrder(_ value: FileOrder)
}

extension SortableListing {
    var sort: SortKey { ordering.key }
    var ascending: Bool { ordering.ascending }
    var foldersFirst: Bool { ordering.foldersFirst }
    var availableKeys: [SortKey] { SortKey.allCases }

    func order(_ key: SortKey) {
        guard availableKeys.contains(key) else { return }
        applyOrder(FileOrder(key: key, ascending: sort == key ? !ascending : key.defaultAscending,
                             foldersFirst: foldersFirst))
    }

    func setAscending(_ value: Bool) {
        if ascending != value { order(sort) }
    }

    func toggleFoldersFirst() {
        var value = ordering
        value.foldersFirst.toggle()
        applyOrder(value)
    }

    // The user can change sort order even while Spotlight or a disk is busy.
    // Use the existing scan and always publish it in the last requested order.
    func reconcile(_ rows: [FileItem], sortedBy original: FileOrder?) async throws -> [FileItem] {
        var current = original
        var result = rows
        while current != ordering {
            let wanted = ordering
            result = try await wanted.sorted(result)
            current = wanted
        }
        try Task.checkCancellation()
        return result
    }
}

extension SortKey {
    var title: String {
        switch self {
        case .name: return tr("名称")
        case .modified: return tr("修改日期")
        case .created: return tr("创建日期")
        case .accessed: return tr("最近访问")
        case .size: return tr("大小")
        case .kind: return tr("种类")
        case .fileExtension: return tr("扩展名")
        }
    }

    func detail(for item: FileItem) -> String? {
        switch self {
        case .name: return nil
        case .kind: return item.kind
        case .size: return item.size.map(fileBytes) ?? "—"
        case .fileExtension: return item.fileExtension.isEmpty ? "—" : item.fileExtension.uppercased()
        case .modified, .created, .accessed:
            return item.date(for: self)?.formatted(Date.FormatStyle(date: .numeric, time: .shortened)
                .locale(AppLanguage.active.locale)) ?? "—"
        }
    }

    func direction(_ ascending: Bool) -> String {
        if isDate { return ascending ? tr("最早在前") : tr("最新在前") }
        if self == .size { return ascending ? tr("从小到大") : tr("从大到小") }
        return ascending ? tr("升序") : tr("降序")
    }
}

struct SortControl: View {
    let listing: any SortableListing
    let compact: Bool
    var activate: () -> Void = {}

    var body: some View {
        let key = listing.sort
        let ascending = listing.ascending
        Menu {
            ForEach(listing.availableKeys, id: \.self) { field in
                Toggle(field.title, isOn: Binding(get: { key == field }, set: { _ in
                    activate()
                    listing.order(field)
                }))
            }
            Divider()
            Picker(tr("顺序"), selection: Binding(get: { listing.ascending }, set: {
                activate()
                listing.setAscending($0)
            })) {
                Text(key.direction(true)).tag(true)
                Text(key.direction(false)).tag(false)
            }.pickerStyle(.inline).labelsHidden()
            Divider()
            Toggle(tr("文件夹置顶"), isOn: Binding(get: { listing.foldersFirst }, set: { enabled in
                activate()
                if enabled != listing.foldersFirst { listing.toggleFoldersFirst() }
            }))
            if let pane = listing as? Pane, !pane.usesDefaultOrder {
                Divider()
                Button(tr("使用默认排序")) { activate(); pane.resetOrder() }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: compact ? "arrow.up.arrow.down" : (ascending ? "arrow.up" : "arrow.down"))
                    .font(.system(size: compact ? 14 : 11, weight: .semibold))
                if !compact {
                    Text(key.title).font(.callout.weight(.medium))
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).opacity(0.7)
                }
            }
            .foregroundStyle(compact ? Color.ink.opacity(0.8) : Color.ocean)
            .padding(.horizontal, compact ? 0 : 10)
            .frame(minWidth: 28, minHeight: 29)
            .background(Color.ocean.opacity(compact ? 0 : 0.08), in: RoundedRectangle(cornerRadius: 8))
        }
        .fixedSize()
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .accessibilityLabel(tr("排序方式"))
        .help([tr("排序方式"), key.title, key.direction(ascending)].joined(separator: " · "))
    }
}
