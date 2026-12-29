import XCTest
@testable import DeckCore

final class ChromiumHelperTests: XCTestCase {
    func testArgumentsAreFixedShape() {
        let page = "chrome-extension://\(ChromiumHelper.extensionID)/deckmini.html"
        XCTAssertEqual(ChromiumHelper.arguments(.toggle, profile: "Profile 1"), ["--profile-directory=Profile 1", page + "#toggle"])
        XCTAssertEqual(ChromiumHelper.arguments(.show, profile: "Default")?.last, page + "#show")
        XCTAssertEqual(ChromiumHelper.arguments(.close, profile: "Profile 2"), ["--profile-directory=Profile 2", page + "#close"])
        XCTAssertNil(ChromiumHelper.arguments(.toggle, profile: "../x"))
    }

    func testInstalledIsPerProfile() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("deckmini helper \(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let chrome = home.appendingPathComponent("Library/Application Support/Google/Chrome")
        try FileManager.default.createDirectory(at: chrome.appendingPathComponent("Profile 1/Local Extension Settings/\(ChromiumHelper.extensionID)"), withIntermediateDirectories: true)
        func installed(_ p: String, _ b: String = "com.google.Chrome") -> Bool { ChromiumHelper.isInstalled(profile: p, bundleIdentifier: b, home: home) }
        XCTAssertTrue(installed("Profile 1"))
        XCTAssertFalse(installed("Default"))
        XCTAssertFalse(installed("Profile 1", "com.brave.Browser"))
        XCTAssertFalse(installed("../Chrome/Profile 1"))
        XCTAssertFalse(installed("Profile 1", "net.waterfox.waterfox"))
    }

    /// The ID DeckMini opens must be the one browsers derive from the manifest's key.
    func testManifestMatchesTheCode() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/ChromeHelper")
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("manifest.json"))) as? [String: Any])
        XCTAssertEqual(manifest["permissions"] as? [String], ["storage"], "nothing that reads pages or uses the network")
        XCTAssertNil(manifest["host_permissions"]); XCTAssertNil(manifest["content_scripts"]); XCTAssertNil(manifest["web_accessible_resources"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }.sorted(), ChromiumHelper.files.sorted())
        XCTAssertNotNil(manifest["key"])
        let policy = try XCTUnwrap((manifest["content_security_policy"] as? [String: String])?["extension_pages"])
        XCTAssertTrue(policy.hasPrefix("default-src 'none'; script-src 'self';"), "the browser must block all network access")
        XCTAssertEqual((manifest["externally_connectable"] as? [String: [String]])?["ids"], [], "no other extension may talk to it")
        // It can only minimize, show and close: nothing in it opens an address or runs text as code.
        let code = try ["background.js", "deckmini.js"].map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }.joined()
        for banned in ["fetch(", "XMLHttpRequest", "WebSocket", "location.replace", "location.href", "eval(", "innerHTML", "http", "onMessage", "onConnect"] {
            XCTAssertFalse(code.contains(banned), banned)
        }
    }
}
