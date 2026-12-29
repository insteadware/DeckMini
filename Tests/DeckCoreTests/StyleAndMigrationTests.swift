import XCTest
@testable import DeckCore

final class MigrationV1Tests: XCTestCase {
    private func v1Doc(page1: [Any], page2: [Any], extraFolders: [[String: Any]] = []) -> (Data, String) {
        let root = UUID().uuidString
        let doc: [String: Any] = [
            "version": 1, "rootFolderID": root, "brightness": 50,
            "folders": [["id": root, "name": "Home", "pages": [["slots": page1], ["slots": page2]]]] + extraFolders,
        ]
        return (try! JSONSerialization.data(withJSONObject: doc), root)
    }

    let e: [String: Any] = ["type": "empty"]
    func url(_ s: String) -> [String: Any] { ["type": "open_url", "url": s] }

    func testPage1KeepsPhysicalKeysAndSmallPage2FillsCorners() throws {
        let (data, _) = v1Doc(page1: [url("https://a.com"), e, e, url("https://d.com")],
                               page2: [e, url("https://x.com"), NSNull(), url("https://y.com")])
        let (cfg, from) = try ConfigStore.decode(data)
        XCTAssertEqual(from, 1)
        XCTAssertEqual(cfg.version, DeckConfig.currentVersion)
        let home = try XCTUnwrap(cfg.root)
        XCTAssertEqual(home.pages.count, 1)
        let actions = home.pages[0].slots.map(\.action)
        XCTAssertEqual(actions[1], .openURL(URL(string: "https://a.com")!)) // old slot 0 = key 1
        XCTAssertEqual(actions[5], .openURL(URL(string: "https://d.com")!)) // old slot 3 = key 5
        XCTAssertEqual(actions[0], .openURL(URL(string: "https://x.com")!))
        XCTAssertEqual(actions[3], .openURL(URL(string: "https://y.com")!))
        XCTAssertEqual(cfg.folders.count, 1)
    }

    func testLargePage2MovesIntoMoreFolder() throws {
        let child = UUID().uuidString
        let childFolder: [String: Any] = ["id": child, "name": "Sub", "pages": [["slots": [e, e, e, e]], ["slots": [e, e, e, e]]]]
        let (data, _) = v1Doc(page1: [e, e, e, e],
                               page2: [url("https://1.com"), ["type": "open_folder", "folder": child], url("https://3.com"), e],
                               extraFolders: [childFolder])
        let (cfg, _) = try ConfigStore.decode(data)
        let home = try XCTUnwrap(cfg.root)
        guard case .openFolder(let moreID) = home.pages[0].slots[0].action, let more = cfg.folder(moreID) else {
            return XCTFail("key 0 should open a More folder")
        }
        XCTAssertEqual(more.name, "More")
        XCTAssertEqual(more.pages[0].slots.map(\.action.typeName), ["open_url", "open_folder", "open_url", "empty"])
        XCTAssertEqual(cfg.parent(of: UUID(uuidString: child)!)?.id, moreID, "subfolder now lives under More")
        XCTAssertTrue(ConfigValidator.isValid(cfg))
    }
}

final class StyleTests: XCTestCase {
    func testStyleRoundTripsAndEmptyStyleIsOmitted() throws {
        var (cfg, home, _, _) = makeSampleConfig()
        let style = KeyStyle(title: "YouTube", icon: .image(id: UUID().uuidString.lowercased() + ".png"),
                             background: KeyColor(r: 200, g: 0, b: 0))
        try cfg.setStyle(style, folder: home, page: .first, slot: 2)
        let data = try ConfigStore.encode(cfg)
        XCTAssertEqual(try ConfigStore.decode(data).0, cfg)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(json.components(separatedBy: "\"style\"").count - 1, 1, "only the styled key writes a style object")
    }

    func testStyleKeptWhenEditingSameActionTypeResetOtherwise() throws {
        var (cfg, home, _, _) = makeSampleConfig()
        let style = KeyStyle(title: "Docs")
        try cfg.setStyle(style, folder: home, page: .first, slot: 2)
        try cfg.setAction(.openURL(URL(string: "https://other.com")!), folder: home, page: .first, slot: 2)
        XCTAssertEqual(cfg.root?.slot(page: .first, slot: 2).style, style)
        try cfg.setAction(.toggleMicrophoneMute, folder: home, page: .first, slot: 2)
        XCTAssertEqual(cfg.root?.slot(page: .first, slot: 2).style, .automatic)
    }

    func testStyleMovesWithSlot() throws {
        var (cfg, home, _, _) = makeSampleConfig()
        try cfg.setStyle(KeyStyle(title: "Mail"), folder: home, page: .first, slot: 2)
        try cfg.moveSlot(from: SlotAddress(folder: home, page: .first, slot: 2), to: SlotAddress(folder: home, page: .first, slot: 4))
        XCTAssertEqual(cfg.root?.slot(page: .first, slot: 4).style.title, "Mail")
    }

    func testCannotStyleEmptySlot() {
        var (cfg, home, _, _) = makeSampleConfig()
        XCTAssertThrowsError(try cfg.setStyle(KeyStyle(title: "x"), folder: home, page: .first, slot: 0)) {
            XCTAssertEqual($0 as? ConfigEditError, .slotEmpty)
        }
    }

    func testStyleValidation() {
        func code(_ s: KeyStyle) -> String? { if case .failure(let e) = StylePolicy.validate(s) { return e.code }; return nil }
        XCTAssertNil(code(KeyStyle(title: "", icon: KeyIcon.none)))
        XCTAssertNil(code(KeyStyle(icon: .symbol("play.rectangle.fill"))))
        XCTAssertNil(code(KeyStyle(pressedIcon: .symbol("mic.slash.fill"))))
        XCTAssertEqual(code(KeyStyle(title: String(repeating: "a", count: 25))), "E_STYLE_TITLE_LONG")
        XCTAssertEqual(code(KeyStyle(title: "a\u{0007}b")), "E_STYLE_TITLE")
        XCTAssertEqual(code(KeyStyle(icon: .symbol("../../etc"))), "E_STYLE_SYMBOL")
        XCTAssertEqual(code(KeyStyle(icon: .image(id: "../secret.png"))), "E_STYLE_IMAGE_ID")
        XCTAssertEqual(code(KeyStyle(icon: .appIcon(AppRef(bundleIdentifier: nil, path: "/bin/sh")))), "E_APP_NOT_BUNDLE")
        XCTAssertEqual(code(KeyStyle(pressedIcon: .symbol("../../etc"))), "E_STYLE_SYMBOL")
        XCTAssertEqual(code(KeyStyle(pressedIcon: .image(id: "../secret.png"))), "E_STYLE_IMAGE_ID")
        XCTAssertEqual(code(KeyStyle(pressedIcon: .appIcon(AppRef(bundleIdentifier: nil, path: "/bin/sh")))), "E_APP_NOT_BUNDLE")
    }

    func testPressedIconRoundTripsAndCountsAsReferencedImage() throws {
        var (cfg, home, _, _) = makeSampleConfig()
        let normal = UUID().uuidString.lowercased() + ".png"
        let pressed = UUID().uuidString.lowercased() + ".png"
        let style = KeyStyle(icon: .image(id: normal), pressedIcon: .image(id: pressed))
        try cfg.setStyle(style, folder: home, page: .first, slot: 2)
        let data = try ConfigStore.encode(cfg)
        let decoded = try ConfigStore.decode(data).0
        XCTAssertEqual(decoded.root?.slot(page: .first, slot: 2).style, style)
        XCTAssertEqual(decoded.referencedImageIDs, [normal, pressed])
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"pressedIcon\""))
    }

    func testVersion3DocumentWithoutPressedIconMigrates() throws {
        var (cfg, home, _, _) = makeSampleConfig()
        try cfg.setStyle(KeyStyle(title: "Mute", icon: .symbol("mic.fill")), folder: home, page: .first, slot: 2)
        cfg.version = 3
        let data = try ConfigStore.encode(cfg)
        let (decoded, from) = try ConfigStore.decode(data)
        XCTAssertEqual(from, 3)
        XCTAssertEqual(decoded.version, DeckConfig.currentVersion)
        let style = try XCTUnwrap(decoded.root?.slot(page: .first, slot: 2).style)
        XCTAssertEqual(style.title, "Mute")
        XCTAssertEqual(style.icon, .symbol("mic.fill"))
        XCTAssertNil(style.pressedIcon)
    }

    func testURLBrowserValidated() {
        let ok = Action.openURL(URL(string: "https://youtube.com")!, browser: AppRef(bundleIdentifier: "com.google.Chrome", path: nil))
        XCTAssertNoThrow(try ActionValidator.validate(ok, in: nil).get())
        let bad = Action.openURL(URL(string: "https://youtube.com")!, browser: AppRef(bundleIdentifier: nil, path: "/usr/bin/curl"))
        XCTAssertThrowsError(try ActionValidator.validate(bad, in: nil).get())
    }

    func testHomeSlotRangeIsSix() {
        var cfg = DeckConfig.makeDefault()
        XCTAssertNoThrow(try cfg.setAction(.toggleMicrophoneMute, folder: cfg.rootFolderID, page: .first, slot: 5))
        XCTAssertThrowsError(try cfg.setAction(.toggleMicrophoneMute, folder: cfg.rootFolderID, page: .second, slot: 0))
        let sub = try! cfg.createSubfolder(named: "S", in: cfg.rootFolderID, page: .first, slot: 0)
        XCTAssertThrowsError(try cfg.setAction(.toggleMicrophoneMute, folder: sub, page: .first, slot: 4))
        XCTAssertNoThrow(try cfg.setAction(.toggleMicrophoneMute, folder: sub, page: .second, slot: 3))
    }
}

final class IconStoreTests: XCTestCase {
    func testIDValidation() {
        XCTAssertTrue(IconStore.isValidID(UUID().uuidString.lowercased() + ".png"))
        XCTAssertFalse(IconStore.isValidID(UUID().uuidString + ".png"), "uppercase rejected")
        XCTAssertFalse(IconStore.isValidID("../../x.png"))
        XCTAssertFalse(IconStore.isValidID("icon.png"))
        XCTAssertNil(IconStore(directory: URL(fileURLWithPath: "/tmp")).url(for: "/etc/passwd"))
    }

    func testStoreAndGarbageCollect() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deckmini-icons-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = IconStore(directory: dir)
        let png = fakePNG(tail: [1, 2, 3])
        let keep = try store.store(png: png)
        let drop = try store.store(png: png)
        XCTAssertThrowsError(try store.store(png: Data("not a png".utf8)))
        try Data("user file".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        XCTAssertEqual(store.removeUnreferenced(keeping: [keep]), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.url(for: keep)!.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url(for: drop)!.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("notes.txt").path), "never touches other files")
    }
}

final class StyleToggleAndMoveTests: XCTestCase {
    func testHidingLabelKeepsCustomText() throws {
        var (cfg, home, _, _) = makeSampleConfig()
        var style = KeyStyle(title: "YouTube")
        try cfg.setStyle(style, folder: home, page: .first, slot: 2)
        style.labelHidden = true
        try cfg.setStyle(style, folder: home, page: .first, slot: 2)
        let hidden = try XCTUnwrap(cfg.root?.slot(page: .first, slot: 2).style)
        XCTAssertEqual(hidden.effectiveTitle, "", "nothing is drawn while hidden")
        XCTAssertEqual(hidden.title, "YouTube", "text is kept")
        style.labelHidden = nil
        try cfg.setStyle(style, folder: home, page: .first, slot: 2)
        XCTAssertEqual(cfg.root?.slot(page: .first, slot: 2).style.effectiveTitle, "YouTube")
        // Survives a save/load round trip too.
        try cfg.setStyle(hidden, folder: home, page: .first, slot: 2)
        XCTAssertEqual(try ConfigStore.decode(ConfigStore.encode(cfg)).0.root?.slot(page: .first, slot: 2).style.title, "YouTube")
    }

    func testDisablingColourKeepsIt() throws {
        var (cfg, home, _, _) = makeSampleConfig()
        let red = KeyColor(r: 200, g: 0, b: 0)
        try cfg.setStyle(KeyStyle(background: red, backgroundDisabled: true), folder: home, page: .first, slot: 2)
        let s = try XCTUnwrap(cfg.root?.slot(page: .first, slot: 2).style)
        XCTAssertNil(s.activeBackground)
        XCTAssertEqual(s.background, red)
        XCTAssertFalse(s.isDefault, "a remembered colour is still stored")
    }

    func testMoveBetweenPagesOfAFolder() throws {
        var (cfg, _, projects, _) = makeSampleConfig()
        try cfg.setAction(.toggleMicrophoneMute, folder: projects, page: .first, slot: 0)
        try cfg.setStyle(KeyStyle(title: "Mute"), folder: projects, page: .first, slot: 0)
        try cfg.moveSlot(from: SlotAddress(folder: projects, page: .first, slot: 0),
                         to: SlotAddress(folder: projects, page: .second, slot: 1))
        XCTAssertEqual(cfg.folder(projects)?.slot(page: .second, slot: 1), Slot(.toggleMicrophoneMute, style: KeyStyle(title: "Mute")))
        XCTAssertTrue(cfg.folder(projects)!.slot(page: .first, slot: 0).isEmpty)
    }

    func testMoveFromFolderToHome() throws {
        var (cfg, home, projects, _) = makeSampleConfig()
        try cfg.setAction(.toggleMicrophoneMute, folder: projects, page: .first, slot: 0)
        try cfg.moveSlot(from: SlotAddress(folder: projects, page: .first, slot: 0),
                         to: SlotAddress(folder: home, page: .first, slot: 0))
        XCTAssertEqual(cfg.root?.action(page: .first, slot: 0), .toggleMicrophoneMute)
    }

    func testMoveFolderIntoSiblingFolderIsAllowedButNotIntoItself() throws {
        var cfg = DeckConfig.makeDefault()
        let home = cfg.rootFolderID
        let a = try cfg.createSubfolder(named: "A", in: home, page: .first, slot: 0)
        let b = try cfg.createSubfolder(named: "B", in: home, page: .first, slot: 1)
        // B into A: A becomes a depth-2 parent and B is a leaf. Fine.
        try cfg.moveSlot(from: SlotAddress(folder: home, page: .first, slot: 1),
                         to: SlotAddress(folder: a, page: .first, slot: 0))
        XCTAssertEqual(cfg.parent(of: b)?.id, a)
        XCTAssertEqual(cfg.depth(of: b), 2)
        // A into B (its own descendant): rejected.
        XCTAssertThrowsError(try cfg.moveSlot(from: SlotAddress(folder: home, page: .first, slot: 0),
                                              to: SlotAddress(folder: b, page: .first, slot: 0)))
    }
}
