import XCTest
@testable import DeckCore

/// Home (6 keys): key1 → Projects, key2 → URL, key5 → mic.
/// Projects (nested): page 2 slot 2 (key 4) → Deep.
func makeSampleConfig() -> (DeckConfig, home: UUID, projects: UUID, deep: UUID) {
    var cfg = DeckConfig.makeDefault()
    let home = cfg.rootFolderID
    let projects = try! cfg.createSubfolder(named: "Projects", in: home, page: .first, slot: 1)
    let deep = try! cfg.createSubfolder(named: "Deep", in: projects, page: .second, slot: 2)
    try! cfg.setAction(.openURL(URL(string: "https://example.com")!), folder: home, page: .first, slot: 2)
    try! cfg.setAction(.toggleMicrophoneMute, folder: home, page: .first, slot: 5)
    return (cfg, home, projects, deep)
}

final class NavigationTests: XCTestCase {
    func testNestedKeyRoles() {
        let l = FolderLayout.nested
        XCTAssertEqual(l.role(ofKey: 0), .back)
        XCTAssertEqual(l.role(ofKey: 3), .pageToggle)
        XCTAssertEqual(l.role(ofKey: 1), .slot(0))
        XCTAssertEqual(l.role(ofKey: 2), .slot(1))
        XCTAssertEqual(l.role(ofKey: 4), .slot(2))
        XCTAssertEqual(l.role(ofKey: 5), .slot(3))
        XCTAssertNil(l.role(ofKey: 6))
        XCTAssertNil(l.role(ofKey: -1))
        XCTAssertEqual(l.capacity, 8)
    }

    func testHomeKeyRolesHaveNoNavigation() {
        let l = FolderLayout.home
        for k in 0..<6 { XCTAssertEqual(l.role(ofKey: k), .slot(k)) }
        XCTAssertEqual(l.pageCount, 1)
        XCTAssertEqual(l.capacity, 6)
        XCTAssertEqual(DeckConfig.makeDefault().root?.pages.count, 1)
        XCTAssertEqual(DeckConfig.makeDefault().root?.pages[0].slots.count, 6)
    }

    func testHomeShowsSixSlotsAndNoNavigationKeys() {
        let (cfg, home, _, _) = makeSampleConfig()
        let nav = DeckNavigator(config: cfg)
        XCTAssertEqual(nav.currentFolderID, home)
        XCTAssertTrue(nav.isAtRoot)
        let faces = nav.keyFaces()
        for (k, face) in faces.enumerated() {
            guard case .slot(_, let slot) = face else { return XCTFail("key \(k) should be a slot at Home") }
            XCTAssertEqual(slot, k)
        }
    }

    func testHomeCornerKeysAreActionsNotNavigation() {
        var (cfg, home, _, _) = makeSampleConfig()
        try! cfg.setAction(.openURL(URL(string: "https://a.com")!), folder: home, page: .first, slot: 0)
        var nav = DeckNavigator(config: cfg)
        XCTAssertEqual(nav.press(key: 0), .perform(.openURL(URL(string: "https://a.com")!), slot: 0))
        XCTAssertEqual(nav.press(key: 3), .none, "empty slot at Home does nothing")
        XCTAssertEqual(nav.currentPage, .first, "Home has no page toggle")
    }

    func testPageToggleInsideFolderShowsDownThenUp() {
        let (cfg, _, _, _) = makeSampleConfig()
        var nav = DeckNavigator(config: cfg)
        _ = nav.press(key: 1) // enter Projects
        XCTAssertEqual(nav.keyFaces()[3], .pageDown)
        XCTAssertEqual(nav.press(key: 3), .navigated(.pageChanged(.second)))
        XCTAssertEqual(nav.keyFaces()[3], .pageUp)
        XCTAssertEqual(nav.press(key: 3), .navigated(.pageChanged(.first)))
        XCTAssertEqual(nav.keyFaces()[3], .pageDown)
    }

    func testNoThirdPage() {
        let (cfg, _, _, _) = makeSampleConfig()
        var nav = DeckNavigator(config: cfg)
        _ = nav.press(key: 1)
        for _ in 0..<5 { _ = nav.press(key: 3) }
        XCTAssertEqual(nav.currentPage, .second)
        _ = nav.press(key: 3)
        XCTAssertEqual(nav.currentPage, .first)
    }

    func testEnterFolderStartsOnPage1WithBack() {
        let (cfg, _, projects, deep) = makeSampleConfig()
        var nav = DeckNavigator(config: cfg)
        XCTAssertEqual(nav.press(key: 1), .navigated(.enteredFolder(projects)))
        XCTAssertEqual(nav.currentPage, .first)
        XCTAssertEqual(nav.keyFaces()[0], .back(parentName: "Home"))
        _ = nav.press(key: 3) // page 2
        XCTAssertEqual(nav.press(key: 4), .navigated(.enteredFolder(deep)))
        XCTAssertEqual(nav.currentPage, .first, "entering a folder always starts on Page 1")
        XCTAssertEqual(nav.keyFaces()[0], .back(parentName: "Projects"))
    }

    func testBackRestoresParentPage() {
        let (cfg, home, projects, deep) = makeSampleConfig()
        var nav = DeckNavigator(config: cfg)
        _ = nav.press(key: 1)          // enter Projects
        _ = nav.press(key: 3)          // Projects p2
        _ = nav.press(key: 4)          // enter Deep
        XCTAssertEqual(nav.currentFolderID, deep)
        XCTAssertEqual(nav.backStack.map(\.folderID), [home, projects])
        XCTAssertEqual(nav.press(key: 0), .navigated(.back(to: projects, page: .second)))
        XCTAssertEqual(nav.currentPage, .second, "parent's last viewed page restored")
        XCTAssertEqual(nav.press(key: 0), .navigated(.back(to: home, page: .first)))
        XCTAssertTrue(nav.isAtRoot)
    }

    func testActionSlotsReturnPerform() {
        let (cfg, _, _, _) = makeSampleConfig()
        var nav = DeckNavigator(config: cfg)
        XCTAssertEqual(nav.press(key: 2), .perform(.openURL(URL(string: "https://example.com")!), slot: 2))
        XCTAssertEqual(nav.press(key: 4), .none, "empty slot does nothing")
        XCTAssertEqual(nav.press(key: 5), .perform(.toggleMicrophoneMute, slot: 5))
    }

    func testUpdateConfigFallsBackWhenFolderDeleted() {
        var (cfg, home, projects, deep) = makeSampleConfig()
        var nav = DeckNavigator(config: cfg)
        _ = nav.press(key: 1); _ = nav.press(key: 3); _ = nav.press(key: 4)
        XCTAssertEqual(nav.currentFolderID, deep)
        try! cfg.deleteFolder(deep)
        nav.updateConfig(cfg)
        XCTAssertEqual(nav.currentFolderID, projects)
        XCTAssertEqual(nav.currentPage, .second)
        try! cfg.deleteFolder(projects)
        nav.updateConfig(cfg)
        XCTAssertEqual(nav.currentFolderID, home)
        XCTAssertEqual(nav.currentPage, .first)
    }

    func testShowRebuildsBackStackAndClampsHomePage() {
        let (cfg, home, projects, deep) = makeSampleConfig()
        var nav = DeckNavigator(config: cfg)
        nav.show(folder: deep, page: .second)
        XCTAssertEqual(nav.backStack.map(\.folderID), [home, projects])
        XCTAssertEqual(nav.currentPage, .second)
        nav.show(folder: home, page: .second)
        XCTAssertEqual(nav.currentPage, .first, "Home has only one page")
    }
}
