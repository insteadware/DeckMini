import XCTest
@testable import DeckCore

/// PNG signature and header only; enough for DeckCore, which never decodes pixels.
func fakePNG(width: UInt32 = 256, height: UInt32 = 256, tail: [UInt8] = []) -> Data {
    func be(_ v: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> $0) } }
    return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + be(13) + Array("IHDR".utf8) + be(width) + be(height) + tail)
}

/// Damaged or hostile files must be refused without crashing, using excessive memory or losing data.
final class HardeningTests: XCTestCase {
    private var dir: URL!
    private var paths: AppPaths!
    private var icons: IconStore!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("deckmini-hard-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        paths = AppPaths(configFile: dir.appendingPathComponent("config.json"), logsDirectory: dir.appendingPathComponent("logs"))
        icons = IconStore(paths: paths)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func configCode(_ json: String) -> String? {
        do { _ = try ConfigStore.decode(Data(json.utf8)); return nil } catch { return (error as? ConfigError)?.code ?? "other" }
    }

    // MARK: Config

    func testInfiniteNumberIsAnErrorNotACrash() {
        XCTAssertEqual(configCode(#"{"version":4,"x":-1e999}"#), "E_CFG_JSON")
        XCTAssertEqual(configCode(#"{"version":4,"a":[{"b":-1e999}]}"#), "E_CFG_JSON")
    }

    /// Home → folder → folder → … (`count` folders including Home).
    private func chain(_ count: Int) -> DeckConfig {
        var folders = [Folder(name: "Home", layout: .home)] + (1..<count).map { _ in Folder(name: "F") }
        for i in 0..<(count - 1) { folders[i].pages[0].slots[0] = Slot(.openFolder(folders[i + 1].id)) }
        return DeckConfig(rootFolderID: folders[0].id, folders: folders)
    }

    func testFolderCountIsLimited() {
        XCTAssertTrue(ConfigValidator.isValid(chain(ConfigValidator.maxFolders)))
        XCTAssertEqual(ConfigValidator.validate(chain(20_000)).map(\.kind), [.tooManyFolders])
    }

    func testOversizedConfigFileIsRefused() throws {
        try Data(count: ConfigStore.maxFileBytes + 1).write(to: paths.configFile)
        XCTAssertEqual(ConfigStore(paths: paths).load().recoveredFrom?.code, "E_CFG_READ")
    }

    func testMissingConfigIsRestoredFromBackup() throws {
        let cfg = makeSampleConfig().0
        try ConfigStore.encode(cfg).write(to: paths.backupFile)
        let store = ConfigStore(paths: paths)
        let loaded = store.load()
        XCTAssertEqual(loaded.config, cfg)
        XCTAssertNotNil(loaded.recoveredFrom, "the user is told")
        try store.save(loaded.config)
        XCTAssertEqual(try ConfigStore.decode(Data(contentsOf: paths.backupFile)).0, cfg)
    }

    func testValidationMessageStaysShort() {
        XCTAssertLessThan(ConfigError.invalid(Array(repeating: "E_X: bad", count: 10_000)).description.count, 200)
    }

    func testTextIsLimitedInBytesAndAllowsJoinedEmoji() {
        func code(_ title: String) -> String? {
            if case .failure(let e) = StylePolicy.validate(KeyStyle(title: title)) { return e.code }
            return nil
        }
        XCTAssertEqual(code("a" + String(repeating: "\u{301}", count: 100_000)), "E_STYLE_TITLE_LONG")
        XCTAssertNil(code("👨‍👩‍👧 Home"))
        XCTAssertEqual(code("a\u{7}"), "E_STYLE_TITLE")
    }

    func testAppReferencesAreCheckedAsStored() {
        func fails(_ bid: String?, _ path: String?) -> Bool {
            if case .failure = ApplicationPolicy.validate(bundleIdentifier: bid, path: path) { return true }
            return false
        }
        XCTAssertTrue(fails(nil, " /Applications/X.app"))
        XCTAssertTrue(fails(" com.apple.Safari", nil))
        XCTAssertTrue(fails(nil, "/" + String(repeating: "a", count: 5000) + ".app"))
    }

    // MARK: Images

    func testImagesWithHugeDimensionsAreRefused() {
        XCTAssertTrue(IconStore.isPNG(fakePNG(width: 512, height: 1)))
        for (w, h) in [(513, 1), (1, 20_000), (0, 10), (UInt32.max, UInt32.max)] as [(UInt32, UInt32)] {
            XCTAssertFalse(IconStore.isPNG(fakePNG(width: w, height: h)), "\(w)×\(h)")
        }
        XCTAssertFalse(IconStore.isPNG(fakePNG().prefix(20)))
    }

    func testImagesInUnreadableConfigsAreKept() throws {
        let used = try icons.store(png: fakePNG()), unused = try icons.store(png: fakePNG())
        try Data(#"{"version":99,"icon":{"id":"\#(used)"}, broken"#.utf8).write(to: dir.appendingPathComponent("config.corrupt-1.json"))
        let keep = try XCTUnwrap(IconStore.idsMentioned(inConfigsAt: dir))
        XCTAssertEqual(keep, [used])
        XCTAssertEqual(icons.removeUnreferenced(keeping: keep), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: icons.url(for: unused)!.path))
        XCTAssertNil(IconStore.idsMentioned(inConfigsAt: dir.appendingPathComponent("missing")), "unreadable → caller deletes nothing")
    }

    func testImportNeverReplacesAnExistingImage() throws {
        var (cfg, home, _, _) = makeSampleConfig()
        let mine = fakePNG(tail: [1]), theirs = fakePNG(tail: [2])
        let id = try icons.store(png: mine)
        try cfg.setStyle(KeyStyle(icon: .image(id: id), pressedIcon: .image(id: id)), folder: home, page: .first, slot: 2)

        var same = cfg
        try icons.storeImported([id: mine], config: &same)
        XCTAssertEqual(same, cfg, "same picture: nothing to rename")

        try icons.storeImported([id: theirs], config: &cfg)
        XCTAssertEqual(try Data(contentsOf: icons.url(for: id)!), mine)
        let new = try XCTUnwrap(cfg.referencedImageIDs.first)
        XCTAssertEqual(cfg.referencedImageIDs.count, 1)
        XCTAssertNotEqual(new, id)
        XCTAssertEqual(try Data(contentsOf: icons.url(for: new)!), theirs)
    }

    // MARK: Layout files

    func testEntriesCannotShareData() {
        var z = ZipWriter()
        z.add(name: "a", data: Data(count: 10_000))
        z.add(name: "b", data: Data(count: 10_000))
        var data = z.finish()
        XCTAssertEqual(try ZipReader.entries(in: data, maxEntries: 5).count, 2)
        // Point the second directory entry at the first entry's data.
        let marker = Data([0x50, 0x4B, 0x01, 0x02])
        let second = data.range(of: marker, options: .backwards)!.lowerBound
        for i in 0..<4 { data[second + 42 + i] = 0 }
        XCTAssertThrowsError(try ZipReader.entries(in: data, maxEntries: 5)) { XCTAssertEqual($0 as? ZipReader.ZipError, .badName) }
        // Same, with matching names: the total size gives it away.
        data[second + 46] = UInt8(ascii: "a")
        XCTAssertThrowsError(try ZipReader.entries(in: data, maxEntries: 5))
    }

    // MARK: Navigation

    func testBackFollowsAFolderThatWasMoved() throws {
        var cfg = DeckConfig.makeDefault()
        let home = cfg.rootFolderID
        let a = try cfg.createSubfolder(named: "A", in: home, page: .first, slot: 0)
        let x = try cfg.createSubfolder(named: "X", in: a, page: .second, slot: 0)
        var nav = DeckNavigator(config: cfg)
        nav.show(folder: x, page: .second)
        try cfg.moveSlot(from: SlotAddress(folder: a, page: .second, slot: 0), to: SlotAddress(folder: home, page: .first, slot: 1))
        try cfg.deleteFolder(a)
        nav.updateConfig(cfg)
        XCTAssertEqual(nav.currentFolderID, x)
        XCTAssertEqual(nav.currentPage, .second)
        XCTAssertEqual(nav.goBack(), .navigated(.back(to: home, page: .first)))
        XCTAssertTrue(nav.isAtRoot)
    }
}
