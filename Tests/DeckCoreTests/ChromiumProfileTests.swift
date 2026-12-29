import XCTest
@testable import DeckCore

final class ChromiumProfileTests: XCTestCase {
    /// Shaped like a real Chrome `Local State` (account fields included to prove they're ignored).
    let localState = Data("""
    {"browser":{"enabled_labs_experiments":[]},
     "profile":{"last_used":"Profile 1","profiles_order":["Profile 1","Default","Profile 2"],
      "info_cache":{
        "Default":{"name":"Alpha","user_name":"someone@example.com","gaia_name":"Some One","is_using_default_name":false},
        "Profile 1":{"name":"Beta","user_name":"","avatar_icon":"chrome://theme/IDR_PROFILE_AVATAR_26"},
        "Profile 2":{"name":"Gamma"},
        "Guest Profile":{"name":"Guest"},
        "../../evil":{"name":"Nope"}}}}
    """.utf8)

    func testParseKeepsOrderAndDropsUnsafeEntries() {
        let profiles = ChromiumLocalState.parse(localState)
        XCTAssertEqual(profiles.map(\.directory), ["Profile 1", "Default", "Profile 2"])
        XCTAssertEqual(profiles.map(\.name), ["Beta", "Alpha", "Gamma"])
    }

    func testParseRejectsGarbage() {
        XCTAssertEqual(ChromiumLocalState.parse(Data("not json".utf8)), [])
        XCTAssertEqual(ChromiumLocalState.parse(Data("{\"profile\":{}}".utf8)), [])
    }

    func testReadsFromBrowserDataFolder() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("deckmini-home-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let chrome = try XCTUnwrap(ChromiumBrowsers.browser(bundleIdentifier: "com.google.Chrome"))
        let file = ChromiumLocalState.url(for: chrome, home: home)
        XCTAssertTrue(file.path.hasSuffix("Library/Application Support/Google/Chrome/Local State"))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try localState.write(to: file)
        XCTAssertEqual(ChromiumLocalState.profiles(for: chrome, home: home).count, 3)
        let brave = try XCTUnwrap(ChromiumBrowsers.browser(bundleIdentifier: "com.brave.Browser"))
        XCTAssertEqual(ChromiumLocalState.profiles(for: brave, home: home), [], "missing file → no profiles")
    }

    func testProfileDirectoryValidation() {
        for ok in ["Default", "Profile 1", "Profile 42", "Profile 999", "Guest Profile"] {
            XCTAssertTrue(ChromiumBrowsers.isValidProfileDirectory(ok), ok)
        }
        for bad in ["", "Profile", "Profile 0", "Profile 01", "Profile 1000", "profile 1", "Profile 1 --incognito",
                    "--user-data-dir=/tmp", "../Default", "Default\n", "Profile 1/x", "Profile 1\u{301}"] {
            XCTAssertFalse(ChromiumBrowsers.isValidProfileDirectory(bad), bad)
        }
    }

    func testLaunchArgumentsAreFixedShape() {
        XCTAssertEqual(ChromiumBrowsers.launchArguments(profile: "Profile 1", url: URL(string: "https://youtube.com")!),
                       ["--profile-directory=Profile 1", "https://youtube.com"])
        XCTAssertEqual(ChromiumBrowsers.launchArguments(profile: "Default", url: nil), ["--profile-directory=Default"])
        XCTAssertNil(ChromiumBrowsers.launchArguments(profile: "--incognito", url: nil))
        XCTAssertNil(ChromiumBrowsers.launchArguments(profile: "Default", url: URL(string: "file:///etc/passwd")!))
    }

    func testProfileOnlyAllowedForAllowlistedBrowsers() {
        func code(_ a: Action) -> String? { if case .failure(let e) = ActionValidator.validate(a, in: nil) { return e.code }; return nil }
        let url = URL(string: "https://example.com")!
        XCTAssertNil(code(.openURL(url, browser: AppRef(bundleIdentifier: "com.google.Chrome", path: nil, profileDirectory: "Profile 1"))))
        XCTAssertEqual(code(.openURL(url, browser: AppRef(bundleIdentifier: "com.apple.Safari", path: nil, profileDirectory: "Profile 1"))), "E_PROFILE_BROWSER")
        XCTAssertEqual(code(.openURL(url, browser: AppRef(bundleIdentifier: "com.google.Chrome", path: nil, profileDirectory: "x"))), "E_PROFILE_INVALID")
        XCTAssertNil(code(.openApplication(bundleIdentifier: "com.brave.Browser", path: nil, profile: "Default")))
        XCTAssertEqual(code(.openApplication(bundleIdentifier: nil, path: "/Applications/Google Chrome.app", profile: "Default")), "E_PROFILE_BROWSER",
                       "profile needs a bundle ID so the allowlist can be checked")
    }

    func testProfileRoundTripsAndV2Migrates() throws {
        var (cfg, home, _, _) = makeSampleConfig()
        try cfg.setAction(.openURL(URL(string: "https://mail.google.com")!,
                                   browser: AppRef(bundleIdentifier: "com.google.Chrome", path: nil, profileDirectory: "Profile 1")),
                          folder: home, page: .first, slot: 0)
        try cfg.setAction(.openApplication(bundleIdentifier: "com.google.Chrome", path: nil, profile: "Default"),
                          folder: home, page: .first, slot: 3)
        let data = try ConfigStore.encode(cfg)
        XCTAssertEqual(try ConfigStore.decode(data).0, cfg)

        var obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        obj["version"] = 2
        let (migrated, from) = try ConfigStore.decode(JSONSerialization.data(withJSONObject: obj))
        XCTAssertEqual(from, 2)
        XCTAssertEqual(migrated.version, DeckConfig.currentVersion)
    }

    func testSameTargetIgnoresPathWhenBundleIDsMatch() {
        let saved = AppRef(bundleIdentifier: "com.google.Chrome", path: nil, profileDirectory: "Profile 1")
        let listed = AppRef(bundleIdentifier: "com.google.Chrome", path: "/Applications/Google Chrome.app", profileDirectory: "Profile 1")
        XCTAssertTrue(saved.sameTarget(as: listed))
        XCTAssertFalse(saved.sameTarget(as: AppRef(bundleIdentifier: "com.google.Chrome", path: nil, profileDirectory: "Default")))
        XCTAssertFalse(saved.sameTarget(as: AppRef(bundleIdentifier: "com.brave.Browser", path: nil, profileDirectory: "Profile 1")))
    }
}
