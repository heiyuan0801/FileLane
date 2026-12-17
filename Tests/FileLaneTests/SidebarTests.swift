import AppKit
import XCTest
import FileLaneCore
@testable import FileLane

final class SidebarTests: XCTestCase {
    private let paths = ["一", "二", "三", "四"].map { URL(fileURLWithPath: "/test/" + $0, isDirectory: true) }

    private func preferences() throws -> UserDefaults {
        let key = "FileLaneSidebar.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        addTeardownBlock { UserDefaults(suiteName: key)?.removePersistentDomain(forName: key) }
        return defaults
    }

    func testEveryDragDirectionAndAdjacentSwap() throws {
        for from in paths.indices {
            for to in paths.indices {
                let movement = FavoritePosition.reorder(paths[from], over: paths[to], in: paths)
                if from == to {
                    XCTAssertNil(movement)
                } else {
                    var expected = paths
                    expected.insert(expected.remove(at: from), at: to)
                    XCTAssertEqual(try XCTUnwrap(movement).inserting([paths[from]], into: paths), expected)
                }
            }
        }
        XCTAssertNil(FavoritePosition.reorder(paths[1], over: paths[0], in: [paths[0]]))
        XCTAssertEqual(FavoritePosition.before(paths[0]).inserting([paths[0]], into: paths), paths)
    }

    @MainActor func testMouseReorderUsesOnlyTheTargetRowAndNeverNavigatesOnDrop() async throws {
        _ = NSApplication.shared
        let defaults = try preferences()
        let model = Workspace(start: paths[0], defaults: defaults)
        model.insertFavorites(paths, at: .end)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 160),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var rows: [FavoriteRowSurface] = []
        for (i, folder) in paths.enumerated() {
            let view = FavoriteRowSurface(frame: NSRect(x: 0, y: 120 - i * 30, width: 220, height: 30))
            view.model = model
            view.folder = folder
            view.clipsToBounds = false
            window.contentView?.addSubview(view)
            model.navigation.favoriteRows.add(view)
            rows.append(view)
        }
        func event(_ type: NSEvent.EventType, _ y: Int) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: 95, y: y), modifierFlags: [],
                                             timestamp: 0, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 0.5))
        }
        let source = rows[3]
        source.mouseDown(with: try event(.leftMouseDown, 45))
        source.mouseDragged(with: try event(.leftMouseDragged, 75))
        source.mouseUp(with: try event(.leftMouseUp, 157))
        XCTAssertEqual(model.favorites, paths)
        source.mouseDown(with: try event(.leftMouseDown, 45))
        source.mouseDragged(with: try event(.leftMouseDragged, 130))
        source.mouseUp(with: try event(.leftMouseUp, 133))
        XCTAssertEqual(model.favorites, [paths[3], paths[0], paths[1], paths[2]])
        XCTAssertEqual(model.pane.directory, paths[0])
        XCTAssertEqual(Workspace(start: paths[2], defaults: defaults).favorites, model.favorites)
    }

    @MainActor func testDroppingFoldersIgnoresRegularFilesDeduplicatesAndKeepsOriginals() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true).asFolder
        let first = root.appendingPathComponent("100% #2.zip", isDirectory: true)
        let second = root.appendingPathComponent("another", isDirectory: true)
        let regular = root.appendingPathComponent("notes.md")
        try manager.createDirectory(at: first, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: second, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: regular)
        let model = Workspace(start: root, defaults: try preferences())
        model.navigation.toggle(.favorites)
        await model.addDroppedFavorites([regular, second, first, first], at: .end)
        XCTAssertEqual(model.favorites, [second, first])
        XCTAssertFalse(model.navigation.collapsed.contains(.favorites))
        model.moveFavorite(first, by: -1)
        XCTAssertEqual(model.favorites, [first, second])
        model.moveFavorite(first, by: -1)
        XCTAssertEqual(model.favorites, [first, second])
        model.toggleFavorite(first)
        XCTAssertEqual(model.favorites, [second])
        XCTAssertEqual(Set(try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).map(\.lastPathComponent)),
                       Set([first, second, regular].map(\.lastPathComponent)))
        XCTAssertEqual(try String(contentsOf: regular, encoding: .utf8), "keep")
    }

    @MainActor func testGroupAndWidthPreferencesSurviveRelaunchAndAdaptToWindow() async throws {
        let prefs = try preferences()
        prefs.set([paths[0].path, paths[0].path, "relative", paths[1].path], forKey: "favorites")
        let model = Workspace(start: paths[0], defaults: prefs)
        XCTAssertEqual(model.favorites, Array(paths.prefix(2)))
        model.navigation.toggle(.places)
        model.navigation.width = 387
        let restored = Workspace(start: paths[0], defaults: prefs)
        XCTAssertEqual(restored.navigation.collapsed, [.places])
        XCTAssertEqual(restored.navigation.width, 387)
        XCTAssertEqual(SidebarSizing.width(restored.navigation.width, window: 820, split: true), SidebarSizing.minimum)
        XCTAssertEqual(SidebarSizing.width(restored.navigation.width, window: 1250, split: true), 387)
        XCTAssertEqual(SidebarSizing.width(600, window: 1600, split: false), SidebarSizing.maximum)
        restored.navigation.width = nil
        restored.navigation.show(.places)
        let reset = Workspace(start: paths[0], defaults: prefs)
        XCTAssertTrue(reset.navigation.collapsed.isEmpty)
        XCTAssertNil(reset.navigation.width)
    }

    func testSpaceMeterHandlesMissingZeroAndOverreportedSpace() {
        var disk = MountedVolume(url: paths[0])
        XCTAssertNil(disk.usedFraction)
        disk.free = 0
        disk.capacity = 0
        XCTAssertNil(disk.usedFraction)
        disk.capacity = 500
        XCTAssertEqual(disk.usedFraction, 1)
        disk.free = 125
        XCTAssertEqual(disk.usedFraction, 0.75)
        disk.free = 700
        XCTAssertEqual(disk.usedFraction, 0)
        disk.free = -1
        XCTAssertNil(disk.usedFraction)
        let system = MountedVolume.read(URL(fileURLWithPath: "/", isDirectory: true))
        XCTAssertGreaterThan(system.capacity ?? 0, 0)
        XCTAssertNotNil(system.usedFraction)
        XCTAssertTrue(MountedVolume.mountedURLs().contains(system.url))
    }

    @MainActor func testSlowRemovedVolumeCannotBlockOrOverwriteNewReadings() async throws {
        let slow = paths[1]
        let gate = DispatchSemaphore(value: 0)
        let completed = expectation(description: "slow volume returned")
        let began = expectation(description: "slow volume started")
        let list = VolumeList { url in
            if url == slow {
                began.fulfill()
                _ = gate.wait(timeout: .now() + 3)
                completed.fulfill()
            }
            return MountedVolume(url: url, free: 13, capacity: 100, checked: true)
        }
        list.update([slow, paths[0]])
        await fulfillment(of: [began], timeout: 2)
        let end = ContinuousClock.now + .seconds(2)
        while list.items.last?.checked != true && ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(list.items.last?.checked == true)
        XCTAssertFalse(list.items.first?.checked == true)
        list.update([paths[0]])
        gate.signal()
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertEqual(list.items.map(\.url), [paths[0]])
        XCTAssertEqual(list.items.first?.usedFraction, 0.87)
    }

    @MainActor func testPaneReadingsUpdateOnlyTheCorrespondingVolume() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pane = Pane(root, defaults: try preferences())
        pane.appear()
        defer { pane.disappear() }
        let deadline = ContinuousClock.now + .seconds(3)
        while pane.loading && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let mount = try XCTUnwrap(pane.volumeURL)
        let free = try XCTUnwrap(pane.available)
        let capacity = try XCTUnwrap(pane.capacity)
        let list = VolumeList { MountedVolume(url: $0, free: 11, capacity: 42, checked: true) }
        list.update([paths[0], mount])
        while list.items.contains(where: { !$0.checked }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(list.reading(for: pane)?.free, 11)
        list.sync(pane)
        XCTAssertEqual(list.reading(for: pane)?.free, free)
        XCTAssertEqual(list.reading(for: pane)?.capacity, capacity)
        XCTAssertEqual(list.items.first?.free, 11)
        list.update([paths[0]])
        list.sync(pane)
        XCTAssertNil(list.reading(for: pane))
    }
}
