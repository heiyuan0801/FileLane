import AppKit
import Carbon.HIToolbox
import XCTest
import FileLaneCore
@testable import FileLane

final class IntegrationTests: XCTestCase {
    private func preferences() throws -> UserDefaults {
        let domain = "FileLaneIntegration." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        addTeardownBlock { UserDefaults(suiteName: domain)?.removePersistentDomain(forName: domain) }
        return defaults
    }

    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("FileLane \(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    @MainActor private func ready(_ pane: Pane) async throws {
        for _ in 0..<200 {
            if !pane.loading { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertFalse(pane.loading)
        XCTAssertNil(pane.error)
    }

    @MainActor func testServicesUseOnlyFinderFileURLsAndRejectPlainText() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let folder = try directory()
        let file = folder.appendingPathComponent("带 空格.md")
        try Data().write(to: file)
        var deliveries = [([URL], Bool)]()
        let services = FinderServices { deliveries.append(($0, $1)) }
        let selector = NSSelectorFromString("openFromFinder:userData:error:")
        XCTAssertTrue(services.responds(to: selector))
        var error: NSString?
        XCTAssertTrue(board.writeObjects([folder, file, folder] as [NSURL]))
        services.openFromFinder(board, userData: "open", error: &error)
        XCTAssertNil(error)
        XCTAssertEqual(deliveries.first?.0.map(\.path), [folder.path, file.path])
        XCTAssertEqual(deliveries.first?.1, false)
        board.clearContents()
        board.setPropertyList([file.path, "relative", file.path], forType: .init("NSFilenamesPboardType"))
        services.openFromFinder(board, userData: "reveal", error: &error)
        XCTAssertEqual(deliveries.last?.0.map(\.path), [file.path])
        XCTAssertEqual(deliveries.last?.1, true)
        board.clearContents()
        board.setString(folder.path, forType: .string)
        services.openFromFinder(board, userData: "open", error: &error)
        XCTAssertNotNil(error)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([try XCTUnwrap(NSURL(string: "https://example.org/"))]))
        XCTAssertTrue(FinderServices.urls(in: board).isEmpty)
        XCTAssertEqual(deliveries.count, 2)
    }

    @MainActor func testRevealGroupsByFolderRestoresSelectionsAndDoesNotOverwritePhotoMode() async throws {
        let defaults = try preferences(), root = try directory()
        let sub = root.appendingPathComponent("A", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
        let files = [root.appendingPathComponent("一.txt"), sub.appendingPathComponent("二.md"),
                     root.appendingPathComponent("三.pdf"), sub.appendingPathComponent(".hidden")]
        for file in files { try Data().write(to: file) }
        let model = Workspace(start: root, defaults: defaults)
        model.pane.setLayout(.photos)
        let original = model.tab
        model.receiveLocations(files)
        XCTAssertEqual(model.tabs.count, 2)
        XCTAssertTrue(model.tab === original)
        try await ready(model.pane)
        XCTAssertEqual(Set(model.pane.paths.map(\.path)), Set([files[0].path, files[2].path]))
        let other = model.tabs[1].active
        try await ready(other)
        XCTAssertEqual(Set(other.paths.map(\.path)), Set([files[1].path, files[3].path]))
        XCTAssertEqual(Pane(root, defaults: defaults).layout, .photos)
        XCTAssertFalse(defaults.bool(forKey: "hidden"))
        model.receiveLocations([files[1]])
        try await ready(other)
        XCTAssertEqual(model.tabs.count, 2)
        XCTAssertTrue(model.pane === other)
        XCTAssertEqual(model.pane.paths.map(\.path), [files[1].path])
    }

    @MainActor func testDesktopDefaultOffKeepsBrowserLayoutAndHiddenSettingsSeparate() async throws {
        let defaults = try preferences(), root = try directory()
        defaults.set(true, forKey: "hidden")
        let file = root.appendingPathComponent("说明.txt")
        try Data().write(to: file)
        try Data().write(to: root.appendingPathComponent(".other"))
        let main = Pane(root, defaults: defaults)
        main.setLayout(.photos)
        let desktop = DesktopController(defaults: defaults)
        XCTAssertFalse(desktop.enabled)
        XCTAssertNil(desktop.window)
        desktop.setRoot(root)
        desktop.showVolumes = false
        desktop.iconSize = 80
        desktop.pane.order(.size)
        let restored = DesktopController(defaults: defaults)
        XCTAssertEqual(restored.root, root.asFolder)
        XCTAssertFalse(restored.enabled)
        XCTAssertFalse(restored.showVolumes)
        XCTAssertEqual(restored.iconSize, 80)
        XCTAssertEqual(restored.pane.layout, .icons)
        XCTAssertEqual(restored.pane.sort, .size)
        restored.pane.appear()
        defer { restored.pane.disappear() }
        try await ready(restored.pane)
        XCTAssertEqual(restored.pane.items.map(\.name), ["说明.txt"])
        let item = try XCTUnwrap(restored.pane.items.first)
        restored.select(item, extending: false)
        XCTAssertEqual(restored.pane.paths.map(\.path), [file.path])
        restored.select(item, extending: true)
        XCTAssertTrue(restored.pane.selection.isEmpty)
        XCTAssertEqual(Pane(root, defaults: defaults).layout, .photos)
        XCTAssertTrue(main.hidden)
        XCTAssertEqual(main.sort, .name)
        restored.pane.resetOrder()
        XCTAssertNil(defaults.data(forKey: "desktop.order"))
        restored.setRoot(DesktopController.systemDesktop)
        XCTAssertNil(defaults.string(forKey: "desktop.path"))
        main.disappear()
    }

    @MainActor func testDesktopFolderMonitorAndSortingDoNotReuseStaleItems() async throws {
        let defaults = try preferences(), root = try directory()
        let desktop = DesktopController(defaults: defaults)
        desktop.setRoot(root)
        let pane = desktop.pane
        pane.appear()
        defer { pane.disappear() }
        try await ready(pane)
        let folder = root.appendingPathComponent("外部新建的文件夹", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for _ in 0..<120 where pane.items.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(pane.items.first?.url.path, folder.path)
        pane.selection = [try XCTUnwrap(pane.items.first?.url)]
        try FileManager.default.removeItem(at: folder)
        for _ in 0..<120 where !pane.items.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(pane.items.isEmpty)
        XCTAssertTrue(pane.selection.isEmpty)
    }

    @MainActor func testUpgradeKeepsLocalBindingsThatNowConflictWithNewGlobalDefaults() async throws {
        let defaults = try preferences()
        let previous = ["terminal": Shortcut.summon.standard, "newFile": KeyChord("p", [.option, .control])]
        defaults.set(try JSONEncoder().encode(previous), forKey: "keyboardOverrides.v1")
        let keys = KeyboardSettings(defaults: defaults)
        XCTAssertEqual(keys[.terminal], Shortcut.summon.standard)
        XCTAssertEqual(keys[.newFile], previous["newFile"])
        XCTAssertEqual(keys[.summon], .empty)
        XCTAssertNotNil(keys.set(KeyChord("k"), for: .summon))
        XCTAssertNotNil(keys.set(Shortcut.showDesktop.standard, for: .summon))
        XCTAssertNil(keys.set(.empty, for: .showDesktop))
        keys.reset()
        XCTAssertEqual(keys[.summon], Shortcut.summon.standard)
    }

    @MainActor func testFailedRegistrationCannotOverwriteExistingHotKey() async throws {
        let defaults = try preferences()
        let keys = KeyboardSettings(defaults: defaults)
        let chosen = KeyChord("k", [.command, .control, .option])
        XCTAssertNil(keys.set(chosen, for: .summon))
        keys.prepareGlobal = { _, _ in "occupied" }
        XCTAssertEqual(keys.set(Shortcut.summon.standard, for: .summon), "occupied")
        XCTAssertEqual(keys[.summon], chosen)
        XCTAssertEqual(KeyboardSettings(defaults: defaults)[.summon], chosen)
    }

    @MainActor func testServiceManifestIsScopedToFinderAndLocalized() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let services = try XCTUnwrap(plist["NSServices"] as? [[String: Any]])
        XCTAssertEqual(services.count, 2)
        XCTAssertEqual(Set(services.flatMap { $0["NSSendFileTypes"] as? [String] ?? [] }), ["public.data", "public.folder"])
        for entry in services {
            XCTAssertEqual(entry["NSMessage"] as? String, "openFromFinder")
            XCTAssertEqual((entry["NSRequiredContext"] as? [String: String])?["NSApplicationIdentifier"], "com.apple.finder")
            let title = try XCTUnwrap((entry["NSMenuItem"] as? [String: String])?["default"])
            for lang in ["zh-Hans", "zh-Hant", "ja", "en"] {
                let url = root.appendingPathComponent("Sources/FileLaneCore/Resources/\(lang).lproj/ServicesMenu.strings")
                let dictionary = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: String]
                XCTAssertFalse(try XCTUnwrap(dictionary?[title]).isEmpty)
            }
        }
    }

    /// Send a Carbon hot key notification only to this test process. This exercises
    /// the installed event handler without posting input to the user's keyboard.
    @MainActor private func dispatch(_ id: EventHotKeyID) throws -> OSStatus {
        var event: EventRef?
        XCTAssertEqual(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                                       GetCurrentEventTime(), 0, &event), noErr)
        let value = try XCTUnwrap(event)
        defer { ReleaseEvent(value) }
        var key = id
        XCTAssertEqual(SetEventParameter(value, EventParamName(kEventParamDirectObject),
                                         EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &key), noErr)
        return SendEventToEventTarget(value, GetApplicationEventTarget())
    }

    @MainActor func testHotKeyRegistrationReleaseAndStaleEvents() async throws {
        _ = NSApplication.shared
        let owner = HotKeyRegistry(), competing = HotKeyRegistry()
        defer { competing.stop(); owner.stop() }
        var actions: [Shortcut] = []
        owner.perform = { actions.append($0) }
        let flags: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        let first = KeyChord("7", flags), next = KeyChord("8", flags)
        XCTAssertEqual(first.globalModifiers, UInt32(cmdKey | optionKey | controlKey | shiftKey))
        XCTAssertTrue(owner.replace(.summon, with: first))
        let old = try XCTUnwrap(owner.identifier(.summon))
        XCTAssertFalse(competing.replace(.summon, with: first))
        XCTAssertEqual(try dispatch(old), noErr)
        XCTAssertEqual(actions, [.summon])
        XCTAssertTrue(owner.replace(.summon, with: next))
        XCTAssertTrue(competing.replace(.summon, with: first))
        XCTAssertFalse(owner.replace(.summon, with: first))
        XCTAssertEqual(owner.current(.summon), next)
        XCTAssertFalse(owner.handle(old))
        XCTAssertFalse(owner.handle(EventHotKeyID(signature: 0, id: 2)))
        owner.stop()
        XCTAssertTrue(competing.replace(.summon, with: next))
    }

    @MainActor func testCarbonHandlerReopensBrowserAndTogglesRealDesktopWindow() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["FILELANE_GUI_TESTS"] == "1",
                          "Optional interactive window test on macOS")
        _ = NSApplication.shared
        let root = try directory(), defaults = try preferences()
        let model = Workspace(start: root, defaults: defaults)
        let browser = BrowserWindow(model: model)
        defer {
            model.hotKeys.stop()
            model.desktop.stop()
            browser.close()
        }
        let flags: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        XCTAssertNil(model.keyboard.set(KeyChord("6", flags), for: .summon))
        XCTAssertNil(model.keyboard.set(KeyChord("5", flags), for: .showDesktop))
        model.desktop.setRoot(root)
        model.desktop.start(model)
        model.hotKeys.start(model)
        XCTAssertEqual(model.hotKeys.active, [.summon])
        let summon = try XCTUnwrap(model.hotKeys.registry.identifier(.summon))
        XCTAssertFalse(browser.isVisible)
        XCTAssertEqual(try dispatch(summon), noErr)
        XCTAssertTrue(browser.isVisible)
        browser.close()
        XCTAssertEqual(try dispatch(summon), noErr)
        XCTAssertTrue(browser.isVisible)
        model.desktop.setEnabled(true, show: false)
        XCTAssertEqual(model.hotKeys.active, [.summon, .showDesktop])
        let toggle = try XCTUnwrap(model.hotKeys.registry.identifier(.showDesktop))
        let desktop = try XCTUnwrap(model.desktop.window)
        XCTAssertTrue(desktop.isVisible)
        XCTAssertEqual(desktop.level, DesktopWindow.restingLevel)
        XCTAssertLessThan(desktop.level.rawValue, NSWindow.Level.normal.rawValue)
        XCTAssertEqual(try dispatch(toggle), noErr)
        XCTAssertTrue(model.desktop.inFront)
        XCTAssertEqual(desktop.level, .normal)
        XCTAssertEqual(try dispatch(toggle), noErr)
        XCTAssertFalse(model.desktop.inFront)
        XCTAssertEqual(desktop.level, DesktopWindow.restingLevel)
        model.desktop.setEnabled(false)
        XCTAssertFalse(desktop.isVisible)
        XCTAssertNil(model.desktop.window)
        XCTAssertEqual(model.hotKeys.active, [.summon])
        model.hotKeys.setEnabled(false)
        XCTAssertTrue(model.hotKeys.active.isEmpty)
        XCTAssertFalse(GlobalHotKeys(defaults: defaults).enabled)
    }
}
