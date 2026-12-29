import XCTest
@testable import DeckCore

final class ConfigTests: XCTestCase {
    var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("deckmini-tests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    var paths: AppPaths { AppPaths(configFile: dir.appendingPathComponent("cfg/config.json"), logsDirectory: dir.appendingPathComponent("logs")) }

    func testRoundTripEncoding() throws {
        var (cfg, home, _, _) = makeSampleConfig()
        try cfg.setAction(.openApplication(bundleIdentifier: "com.apple.Safari", path: "/Applications/Safari.app"), folder: home, page: .first, slot: 0)
        let data = try ConfigStore.encode(cfg)
        let (decoded, migratedFrom) = try ConfigStore.decode(data)
        XCTAssertEqual(decoded, cfg)
        XCTAssertNil(migratedFrom)
    }

    func testActionJSONShape() throws {
        let data = try JSONEncoder().encode(Action.openFolder(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!))
        let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(obj["type"] as? String, "open_folder")
        XCTAssertEqual(obj["folder"] as? String, "00000000-0000-0000-0000-000000000001")
        let nullSlot = try JSONDecoder().decode([Action].self, from: Data("[null, {\"type\":\"empty\"}]".utf8))
        XCTAssertEqual(nullSlot, [.empty, .empty])
    }

    func testUnknownActionTypeRejected() {
        XCTAssertThrowsError(try JSONDecoder().decode(Action.self, from: Data("{\"type\":\"run_shell\",\"cmd\":\"rm\"}".utf8)))
    }

    func testMigrationFromV0() throws {
        let root = UUID()
        let v0: [String: Any] = [
            "version": 0,
            "root": root.uuidString,
            "folders": [["id": root.uuidString, "name": "Home",
                         "pages": [["slots": [["type": "empty"], ["type": "empty"], ["type": "empty"], ["type": "toggle_mic_mute"]]],
                                   ["slots": [NSNull(), NSNull(), NSNull(), NSNull()]]]]],
        ]
        let data = try JSONSerialization.data(withJSONObject: v0)
        let (cfg, from) = try ConfigStore.decode(data)
        XCTAssertEqual(from, 0)
        XCTAssertEqual(cfg.version, DeckConfig.currentVersion)
        XCTAssertEqual(cfg.rootFolderID, root)
        XCTAssertEqual(cfg.brightness, 70)
        XCTAssertEqual(cfg.root?.pages[0].slots[5].action, .toggleMicrophoneMute, "old page-1 slot 3 keeps physical key 5")
    }

    func testFutureVersionRejected() {
        let data = Data("{\"version\": 99}".utf8)
        XCTAssertThrowsError(try ConfigStore.decode(data)) { XCTAssertEqual($0 as? ConfigError, .futureVersion(99)) }
    }

    func testMissingVersionRejected() {
        XCTAssertThrowsError(try ConfigStore.decode(Data("{}".utf8))) { XCTAssertEqual($0 as? ConfigError, .missingVersion) }
    }

    func testValidatorDetectsStructuralProblems() {
        var (cfg, home, projects, _) = makeSampleConfig()
        XCTAssertTrue(ConfigValidator.isValid(cfg))

        var bad = cfg
        bad.folders[0].pages.append(Page(count: 6))
        XCTAssertTrue(ConfigValidator.validate(bad).contains { $0.kind == .wrongPageCount })

        bad = cfg
        bad.folders[0].pages[0].slots.append(.empty)
        XCTAssertTrue(ConfigValidator.validate(bad).contains { $0.kind == .wrongSlotCount })

        bad = cfg
        bad.folders[0].pages[0].slots[0] = Slot(.openFolder(projects)) // linked twice
        XCTAssertTrue(ConfigValidator.validate(bad).contains { $0.kind == .folderLinkedTwice })

        bad = cfg
        let pi = bad.index(of: projects)!
        bad.folders[pi].pages[0].slots[0] = Slot(.openFolder(home)) // links root
        XCTAssertTrue(ConfigValidator.validate(bad).contains { $0.kind == .rootLinked })

        bad = cfg
        bad.folders[0].pages[0].slots[0] = Slot(.openFolder(UUID()))
        XCTAssertTrue(ConfigValidator.validate(bad).contains { $0.kind == .danglingFolderLink })

        bad = cfg
        bad.folders.append(Folder(name: "Orphan"))
        XCTAssertTrue(ConfigValidator.validate(bad).contains { $0.kind == .orphanFolder })

        bad = cfg
        bad.folders[0].pages[0].slots[3] = Slot(.openURL(URL(string: "file:///etc/passwd")!))
        XCTAssertTrue(ConfigValidator.validate(bad).contains { $0.kind == .invalidAction })

        cfg.brightness = 101
        XCTAssertTrue(ConfigValidator.validate(cfg).contains { $0.kind == .brightnessOutOfRange })
    }

    func testValidatorStillLoadsALegacyLayoutDeeperThanTheCreationLimit() {
        var cfg = DeckConfig.makeDefault()
        let home = try! XCTUnwrap(cfg.root)
        let one = Folder(name: "One")
        let two = Folder(name: "Two")
        let three = Folder(name: "Three")
        var homeFolder = home
        var oneFolder = one
        var twoFolder = two
        homeFolder.pages[0].slots[0] = Slot(.openFolder(one.id))
        oneFolder.pages[0].slots[0] = Slot(.openFolder(two.id))
        twoFolder.pages[0].slots[0] = Slot(.openFolder(three.id))
        cfg.folders = [homeFolder, oneFolder, twoFolder, three]
        XCTAssertEqual(cfg.depth(of: three.id), 3)
        XCTAssertTrue(ConfigValidator.isValid(cfg), "depth is an editing limit, not a load/save rejection")
    }

    func testFolderNestingStopsAtTwoLevelsBelowHome() throws {
        var (cfg, home, projects, deep) = makeSampleConfig()
        XCTAssertEqual(FolderPolicy.maxDepth, 2)
        XCTAssertEqual(FolderPolicy.maxActionSlots, 384)
        XCTAssertEqual(FolderPolicy.term(forDepth: 0), "Home")
        XCTAssertEqual(FolderPolicy.term(forDepth: 1), "Folder")
        XCTAssertEqual(FolderPolicy.term(forDepth: 2), "Subfolder")
        XCTAssertEqual(FolderPolicy.creationLabel(forParentDepth: 0), "New Folder")
        XCTAssertEqual(FolderPolicy.creationLabel(forParentDepth: 1), "New Subfolder")
        XCTAssertEqual(FolderPolicy.creationLabel(forParentDepth: 2), "Subfolder Limit Reached")
        XCTAssertEqual(cfg.depth(of: home), 0)
        XCTAssertEqual(cfg.depth(of: projects), 1)
        XCTAssertEqual(cfg.depth(of: deep), 2)
        XCTAssertTrue(ConfigValidator.isValid(cfg))

        // A second level below Home is allowed.
        let leaf = try cfg.createSubfolder(named: "Leaf", in: projects, page: .second, slot: 0)
        XCTAssertEqual(cfg.depth(of: leaf), 2)
        XCTAssertTrue(ConfigValidator.isValid(cfg))

        // A third is not.
        XCTAssertThrowsError(try cfg.createSubfolder(named: "Too Deep", in: deep, page: .first, slot: 0)) {
            XCTAssertEqual($0 as? ConfigEditError, .folderDepthLimit)
        }
    }

    func testMoveCannotPushAFolderSubtreePastTheDepthLimit() throws {
        var cfg = DeckConfig.makeDefault()
        let home = cfg.rootFolderID
        let a = try cfg.createSubfolder(named: "A", in: home, page: .first, slot: 0)
        let b = try cfg.createSubfolder(named: "B", in: a, page: .first, slot: 0)
        let c = try cfg.createSubfolder(named: "C", in: home, page: .first, slot: 1)
        XCTAssertEqual(cfg.depth(of: b), 2)

        // Moving A under C would make B depth 3, even though A's slot is only moving one level.
        XCTAssertThrowsError(try cfg.moveSlot(from: SlotAddress(folder: home, page: .first, slot: 0),
                                              to: SlotAddress(folder: c, page: .first, slot: 0))) {
            XCTAssertEqual($0 as? ConfigEditError, .folderDepthLimit)
        }

        // A leaf folder may still move from Home into a depth-1 folder (becoming depth 2).
        XCTAssertNoThrow(try cfg.moveSlot(from: SlotAddress(folder: home, page: .first, slot: 1),
                                          to: SlotAddress(folder: a, page: .first, slot: 1)))
        XCTAssertEqual(cfg.depth(of: c), 2)
    }

    func testCycleDetected() {
        let (cfg, _, projects, deep) = makeSampleConfig()
        var bad = cfg
        let di = bad.index(of: deep)!
        bad.folders[di].pages[0].slots[0] = Slot(.openFolder(projects))
        let kinds = ConfigValidator.validate(bad).map(\.kind)
        XCTAssertTrue(kinds.contains(.cycle) || kinds.contains(.folderLinkedTwice))
    }

    func testStoreCreatesDefaultThenSavesWithBackup() throws {
        let store = ConfigStore(paths: paths)
        let first = store.load()
        XCTAssertTrue(first.createdDefault)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.configFile.path))

        var cfg = first.config
        try cfg.renameFolder(cfg.rootFolderID, to: "Main")
        try store.save(cfg)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.backupFile.path))
        let backup = try ConfigStore.decode(Data(contentsOf: paths.backupFile)).0
        XCTAssertEqual(backup.root?.name, "Home")
        XCTAssertEqual(store.load().config.root?.name, "Main")
    }

    func testSaveRejectsInvalidConfig() {
        let store = ConfigStore(paths: paths)
        var cfg = store.load().config
        cfg.folders[0].pages = [Page(count: 4), Page(count: 4)]
        XCTAssertThrowsError(try store.save(cfg))
    }

    func testCorruptPrimaryRecoversFromBackup() throws {
        let store = ConfigStore(paths: paths)
        var cfg = store.load().config
        try cfg.renameFolder(cfg.rootFolderID, to: "One")
        try store.save(cfg)
        try cfg.renameFolder(cfg.rootFolderID, to: "Two")
        try store.save(cfg) // backup now holds "One"
        try Data("{not json".utf8).write(to: paths.configFile)
        let result = store.load()
        XCTAssertNotNil(result.recoveredFrom)
        XCTAssertEqual(result.config.root?.name, "One")
        let quarantined = try FileManager.default.contentsOfDirectory(atPath: paths.configDirectory.path).filter { $0.hasPrefix("config.corrupt-") }
        XCTAssertEqual(quarantined.count, 1, "corrupt file preserved, not deleted")
    }

    func testEditingOperations() throws {
        var (cfg, home, projects, deep) = makeSampleConfig()
        // Slot occupied
        XCTAssertThrowsError(try cfg.createSubfolder(named: "X", in: home, page: .first, slot: 1))
        // Folder links cannot be set directly
        XCTAssertThrowsError(try cfg.setAction(.openFolder(deep), folder: home, page: .first, slot: 2))
        // Invalid URL rejected
        XCTAssertThrowsError(try cfg.setAction(.openURL(URL(string: "javascript:alert(1)")!), folder: home, page: .first, slot: 2))
        // Move a folder link into its own descendant is rejected
        XCTAssertThrowsError(try cfg.moveSlot(from: SlotAddress(folder: home, page: .first, slot: 1),
                                              to: SlotAddress(folder: deep, page: .first, slot: 0)))
        // Swap within page
        try cfg.moveSlot(from: SlotAddress(folder: home, page: .first, slot: 1), to: SlotAddress(folder: home, page: .first, slot: 3))
        XCTAssertEqual(cfg.root?.pages[0].slots[3].action, .openFolder(projects))
        XCTAssertEqual(cfg.root?.pages[0].slots[1].action, .empty)
        // Deleting a folder removes descendants and the link
        try cfg.deleteFolder(projects)
        XCTAssertNil(cfg.folder(projects)); XCTAssertNil(cfg.folder(deep))
        XCTAssertEqual(cfg.root?.pages[0].slots[3].action, .empty)
        XCTAssertThrowsError(try cfg.deleteFolder(home))
        XCTAssertTrue(ConfigValidator.isValid(cfg))
    }

    func testClearingFolderSlotRemovesSubtree() throws {
        var (cfg, home, projects, deep) = makeSampleConfig()
        try cfg.clearSlot(folder: home, page: .first, slot: 1)
        XCTAssertNil(cfg.folder(projects)); XCTAssertNil(cfg.folder(deep))
        XCTAssertTrue(ConfigValidator.isValid(cfg))
    }

    func testPaths() {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("fixture")
        let p = AppPaths.platformDefault(home: home)
        #if os(macOS)
        XCTAssertEqual(p.configFile.path, home.path + "/Library/Application Support/DeckMini/config.json")
        XCTAssertEqual(p.logsDirectory.path, home.path + "/Library/Logs/DeckMini")
        #endif
    }
}
