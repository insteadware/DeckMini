import XCTest
@testable import DeckCore

final class LayoutArchiveTests: XCTestCase {
    var dir: URL!
    var icons: IconStore!
    let png = fakePNG(tail: [9, 9, 9])

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("deckmini-archive-\(UUID())")
        icons = IconStore(directory: dir.appendingPathComponent("icons"))
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func styledConfig() throws -> (DeckConfig, String) {
        var (cfg, home, _, _) = makeSampleConfig()
        let id = try icons.store(png: png)
        try cfg.setStyle(KeyStyle(title: "YouTube", icon: .image(id: id)), folder: home, page: .first, slot: 2)
        _ = try icons.store(png: png) // unreferenced image: must not be exported
        return (cfg, id)
    }

    func testRoundTripIncludesOnlyReferencedIcons() throws {
        let (cfg, id) = try styledConfig()
        let data = try LayoutArchive.export(config: cfg, icons: icons, appVersion: "9.9")
        let names = try ZipReader.entries(in: data, maxEntries: 10).keys.sorted()
        XCTAssertEqual(names, ["icons/\(id)", "layout.json", "manifest.json"])
        let imported = try LayoutArchive.read(data)
        XCTAssertEqual(imported.config, cfg)
        XCTAssertEqual(imported.icons, [id: png])
        XCTAssertEqual(imported.missingIcons, [])
        XCTAssertEqual(imported.manifest.appVersion, "9.9")
    }

    func testMissingIconFallsBackToAutomatic() throws {
        let (cfg, id) = try styledConfig()
        try FileManager.default.removeItem(at: icons.url(for: id)!)
        let imported = try LayoutArchive.read(LayoutArchive.export(config: cfg, icons: icons, appVersion: "1"))
        XCTAssertEqual(imported.missingIcons, [id])
        XCTAssertNil(imported.config.root?.slot(page: .first, slot: 2).style.icon)
        XCTAssertEqual(imported.config.root?.slot(page: .first, slot: 2).style.title, "YouTube", "rest of the style kept")
    }

    func testPressedIconRoundTripsAndMissingPressedIconFallsBack() throws {
        var (cfg, home, _, _) = makeSampleConfig()
        let normal = try icons.store(png: png)
        let pressed = try icons.store(png: png)
        try cfg.setStyle(KeyStyle(icon: .image(id: normal), pressedIcon: .image(id: pressed)),
                         folder: home, page: .first, slot: 2)

        var data = try LayoutArchive.export(config: cfg, icons: icons, appVersion: "1")
        var names = try ZipReader.entries(in: data, maxEntries: 10).keys.sorted()
        XCTAssertEqual(names, ["icons/\(normal)", "icons/\(pressed)", "layout.json", "manifest.json"].sorted())
        var imported = try LayoutArchive.read(data)
        XCTAssertEqual(imported.config, cfg)
        XCTAssertEqual(imported.icons.count, 2)

        try FileManager.default.removeItem(at: icons.url(for: pressed)!)
        data = try LayoutArchive.export(config: cfg, icons: icons, appVersion: "1")
        names = try ZipReader.entries(in: data, maxEntries: 10).keys.sorted()
        XCTAssertEqual(names, ["icons/\(normal)", "layout.json", "manifest.json"])
        imported = try LayoutArchive.read(data)
        XCTAssertEqual(imported.missingIcons, [pressed])
        let style = try XCTUnwrap(imported.config.root?.slot(page: .first, slot: 2).style)
        XCTAssertEqual(style.icon, .image(id: normal))
        XCTAssertNil(style.pressedIcon)
    }

    private func archive(_ entries: [(String, Data)]) -> Data {
        var z = ZipWriter()
        for (n, d) in entries { z.add(name: n, data: d) }
        return z.finish()
    }

    private var manifest: Data {
        Data(#"{"format":"deckmini-layout","formatVersion":1,"schemaVersion":3,"appVersion":"1","exportedAt":"x"}"#.utf8)
    }

    private var layout: Data { try! ConfigStore.encode(makeSampleConfig().0) }

    private func code(_ data: Data) -> String? {
        do { _ = try LayoutArchive.read(data); return nil } catch let e as LayoutArchive.ArchiveError { return e.code } catch { return "other" }
    }

    func testRejectsUnexpectedEntries() {
        XCTAssertEqual(code(archive([("manifest.json", manifest), ("layout.json", layout), ("script.sh", Data("x".utf8))])), "E_LAYOUT_ENTRY")
        XCTAssertEqual(code(archive([("manifest.json", manifest), ("layout.json", layout), ("icons/evil.png", png)])), "E_LAYOUT_ENTRY")
        XCTAssertEqual(code(archive([("manifest.json", manifest), ("layout.json", layout),
                                     ("icons/\(UUID().uuidString.lowercased()).png", Data("not png".utf8))])), "E_LAYOUT_ENTRY")
    }

    func testRejectsPathTraversalNames() {
        XCTAssertEqual(code(archive([("manifest.json", manifest), ("layout.json", layout), ("../../.zshrc", Data())])), "E_LAYOUT_NOT_ARCHIVE")
        XCTAssertEqual(code(archive([("manifest.json", manifest), ("/etc/hosts", Data())])), "E_LAYOUT_NOT_ARCHIVE")
    }

    func testRejectsWrongFormatNewerFormatAndMissingLayout() {
        XCTAssertEqual(code(Data("hello".utf8)), "E_LAYOUT_NOT_ARCHIVE")
        XCTAssertEqual(code(archive([("layout.json", layout)])), "E_LAYOUT_NOT_ARCHIVE", "no manifest")
        let newer = Data(#"{"format":"deckmini-layout","formatVersion":99,"schemaVersion":3,"appVersion":"1","exportedAt":"x"}"#.utf8)
        XCTAssertEqual(code(archive([("manifest.json", newer), ("layout.json", layout)])), "E_LAYOUT_NEWER")
        XCTAssertEqual(code(archive([("manifest.json", manifest)])), "E_LAYOUT_MISSING")
        XCTAssertEqual(code(archive([("manifest.json", manifest), ("layout.json", Data(#"{"version":99}"#.utf8))])), "E_LAYOUT_NEWER")
    }

    func testRejectsInvalidLayout() {
        var cfg = makeSampleConfig().0
        cfg.folders[0].pages[0].slots[0] = Slot(.openURL(URL(string: "file:///etc/passwd")!))
        let bad = try! JSONEncoder().encode(cfg)
        XCTAssertEqual(code(archive([("manifest.json", manifest), ("layout.json", bad)])), "E_LAYOUT_INVALID")
    }

    func testRejectsCorruptedData() throws {
        let (cfg, _) = try styledConfig()
        var data = try LayoutArchive.export(config: cfg, icons: icons, appVersion: "1")
        // Flip one byte inside the first entry's data → CRC mismatch.
        data[60] ^= 0xFF
        XCTAssertEqual(code(data), "E_LAYOUT_NOT_ARCHIVE")
    }

    func testRejectsCompressedEntries() {
        var data = archive([("manifest.json", manifest), ("layout.json", layout)])
        data[8] = 8 // local header method → deflate
        // Patch the central directory method too.
        let cd = data.range(of: Data([0x50, 0x4B, 0x01, 0x02]))!.lowerBound
        data[cd + 10] = 8
        XCTAssertEqual(code(data), "E_LAYOUT_NOT_ARCHIVE")
    }

    func testOldSchemaLayoutsMigrateOnImport() throws {
        var obj = try JSONSerialization.jsonObject(with: layout) as! [String: Any]
        obj["version"] = 2
        let imported = try LayoutArchive.read(archive([("manifest.json", manifest),
                                                       ("layout.json", JSONSerialization.data(withJSONObject: obj))]))
        XCTAssertEqual(imported.migratedFrom, 2)
        XCTAssertEqual(imported.config.version, DeckConfig.currentVersion)
    }
}
