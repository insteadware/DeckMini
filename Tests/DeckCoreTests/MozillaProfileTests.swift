import XCTest
import SQLite3
@testable import DeckCore

final class MozillaProfileTests: XCTestCase {
    private var home: URL!
    private var data: URL!
    private let waterfox = "net.waterfox.waterfox"

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("deckmini home #1 \(UUID())")
        data = home.appendingPathComponent("Library/Application Support/Waterfox")
        try FileManager.default.createDirectory(at: data.appendingPathComponent("Profile Groups"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    private func makeProfileFolders(_ names: String...) throws {
        for n in names {
            try FileManager.default.createDirectory(at: data.appendingPathComponent("Profiles/\(n)"), withIntermediateDirectories: true)
        }
    }

    private func writeIni(_ text: String) throws {
        try Data(text.utf8).write(to: data.appendingPathComponent("profiles.ini"))
    }

    private var list: [BrowserProfile] { ProfiledBrowsers.profiles(bundleIdentifier: waterfox, home: home) }

    #if os(macOS)
    func testFindsTheProcessThatHasAProfileOpen() throws {
        try makeProfileFolders("a.One", "b.Two")
        func owner(_ p: String) -> ProfiledBrowsers.ProfileProcess { ProfiledBrowsers.process(for: p, bundleIdentifier: waterfox, home: home) }
        XCTAssertEqual(owner("Profiles/a.One"), .own(nil), "never opened: no lock file")
        let file = data.appendingPathComponent("Profiles/a.One/.parentlock")
        try Data().write(to: file)
        try Data().write(to: data.appendingPathComponent("Profiles/b.Two/.parentlock"))
        XCTAssertEqual(owner("Profiles/a.One"), .own(nil), "file is left behind after quitting, but unlocked")

        // Another process has to hold the lock, as the browser does.
        let holder = Process(), out = Pipe()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        holder.arguments = ["-e", "use Fcntl qw(:DEFAULT :seek); $|=1; open(F,'+<',$ARGV[0]) or die; my $l=pack('qqiss',0,0,0,F_WRLCK,SEEK_SET); fcntl(F,F_SETLK,$l) or die; print 'ok'; sleep 30", file.path]
        holder.standardOutput = out
        try holder.run()
        defer { holder.terminate(); holder.waitUntilExit() }
        XCTAssertEqual(String(decoding: out.fileHandleForReading.readData(ofLength: 2), as: UTF8.self), "ok")
        XCTAssertEqual(owner("Profiles/a.One"), .own(holder.processIdentifier))
        XCTAssertEqual(owner("Profiles/b.Two"), .own(nil), "another profile is not affected")
        XCTAssertEqual(owner("Profiles/../a.One"), .own(nil), "only plain profile folders are looked at")
        XCTAssertEqual(ProfiledBrowsers.process(for: "Default", bundleIdentifier: "com.google.Chrome", home: home), .shared)
    }
    #endif

    private let ini = """
    [Install1234ABCD]
    Default=Profiles/aaaaaaaa.default-release
    Locked=1

    [Profile1]
    Name=Work
    IsRelative=1
    Path=Profiles/bbbbbbbb.Work

    [Profile0]
    Name=default-release
    IsRelative=1
    Path=Profiles/aaaaaaaa.default-release
    StoreID=1a2b3c4d
    Default=1

    [Profile2]
    Name=Elsewhere
    IsRelative=0
    Path=/Elsewhere/profile

    [Profile3]
    Name=Evil
    IsRelative=1
    Path=../../../evil

    [General]
    StartWithLastProfile=1
    Version=2
    """

    func testReadsProfilesIni() throws {
        try makeProfileFolders("aaaaaaaa.default-release", "bbbbbbbb.Work")
        try writeIni(ini)
        XCTAssertEqual(list, [BrowserProfile(directory: "Profiles/bbbbbbbb.Work", name: "Work"),
                              BrowserProfile(directory: "Profiles/aaaaaaaa.default-release", name: "default-release")])
        try writeIni(ini.replacingOccurrences(of: "\n", with: "\r\n"))
        XCTAssertEqual(list.count, 2, "Windows line endings")
    }

    func testProfilesWithoutAFolderAreNotListed() throws {
        try makeProfileFolders("bbbbbbbb.Work")
        try writeIni(ini)
        XCTAssertEqual(list.map(\.name), ["Work"], "launching a missing --profile folder would create it")
    }

    func testMissingOrOversizedIni() throws {
        XCTAssertEqual(list, [])
        try makeProfileFolders("bbbbbbbb.Work")
        try writeIni(ini + String(repeating: "\n; padding", count: 40_000))
        XCTAssertEqual(list, [])
    }

    func testReadsProfilesMadeInTheBrowser() throws {
        try makeProfileFolders("aaaaaaaa.default-release", "bbbbbbbb.Work", "cccccccc.Banking")
        try writeIni(ini)
        let db = try openDatabase(rows: [("Profiles/aaaaaaaa.default-release", "Personal"), ("Profiles/cccccccc.Banking", "Banking"),
                                         ("../escape", "Nope"), ("Profiles/dddddddd.Gone", "Gone")])
        let expected = ["Work", "Personal", "Banking"]
        XCTAssertEqual(list.map(\.name), expected, "browser running: rows still in the write-ahead log")

        let folder = data.appendingPathComponent("Profile Groups").path
        let file = folder + "/1a2b3c4d.sqlite"

        // Browser crashed: the log is still there but the shared-memory index is not.
        let live = [Data](try ["", "-wal"].map { try Data(contentsOf: URL(fileURLWithPath: file + $0)) })
        sqlite3_close(db)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder), ["1a2b3c4d.sqlite"])
        let closed = try Data(contentsOf: URL(fileURLWithPath: file))
        try live[0].write(to: URL(fileURLWithPath: file))
        try live[1].write(to: URL(fileURLWithPath: file + "-wal"))
        XCTAssertTrue(list.map(\.name).contains("Work"), "browser crashed: at least the profiles.ini entries")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file + "-shm"), "reading leaves no files behind")
        try FileManager.default.removeItem(atPath: file + "-wal")
        try closed.write(to: URL(fileURLWithPath: file))

        XCTAssertEqual(list.map(\.name), expected, "browser closed")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder), ["1a2b3c4d.sqlite"], "reading leaves no files behind")
    }

    func testCorruptDatabaseFallsBackToIni() throws {
        try makeProfileFolders("aaaaaaaa.default-release", "bbbbbbbb.Work")
        try writeIni(ini)
        try Data(repeating: 0x41, count: 5000).write(to: data.appendingPathComponent("Profile Groups/1a2b3c4d.sqlite"))
        XCTAssertEqual(list.map(\.name), ["Work", "default-release"])
    }

    func testStoreIDCannotLeaveTheFolder() {
        for bad in ["", "../x", "a/b", "a.b", "a?mode=rw", String(repeating: "a", count: 65)] {
            XCTAssertFalse(MozillaProfiles.isValidStoreID(bad), bad)
        }
        XCTAssertTrue(MozillaProfiles.isValidStoreID("1a2b3c4d"))
    }

    func testProfileValidation() {
        for ok in ["Profiles/bbbbbbbb.Work", "Profiles/x7.My Profile", "Profiles/a.b..c", "Profiles/ab.Büro"] {
            XCTAssertTrue(MozillaBrowsers.isValidProfileDirectory(ok), ok)
        }
        for bad in ["", "Profiles", "Profiles/", "Profiles/..", "Profiles/.hidden", "Profiles/a/b", "Profiles/../x", "/etc",
                    "Work", "Default", "--no-remote", "Profiles/a\nb", "Profiles/" + String(repeating: "a", count: 300)] {
            XCTAssertFalse(MozillaBrowsers.isValidProfileDirectory(bad), bad)
        }
    }

    func testLaunchArgumentsAreFixedShape() {
        func args(_ p: String, _ u: String?) -> [String]? {
            ProfiledBrowsers.launchArguments(bundleIdentifier: waterfox, profile: p, url: u.flatMap(URL.init(string:)),
                                             home: URL(fileURLWithPath: "/Users/me"))
        }
        let folder = "/Users/me/Library/Application Support/Waterfox/Profiles/bb.My Work"
        XCTAssertEqual(args("Profiles/bb.My Work", nil), ["--profile", folder, "--profiles-activate"])
        XCTAssertEqual(args("Profiles/bb.My Work", "https://example.com/a"), ["--profile", folder, "-new-tab", "https://example.com/a"])
        XCTAssertNil(args("Profiles/bb.Work", "file:///etc/passwd"))
        XCTAssertNil(args("Profile 1", nil), "a Chrome profile is not a Waterfox profile")
        XCTAssertNil(ProfiledBrowsers.launchArguments(bundleIdentifier: "com.apple.Safari", profile: "Default", url: nil))
    }

    func testValidatorChecksProfileAgainstItsOwnBrowser() {
        func code(_ bid: String, _ profile: String) -> String? {
            if case .failure(let e) = ActionValidator.validate(.openApplication(bundleIdentifier: bid, path: nil, profile: profile), in: nil) { return e.code }
            return nil
        }
        XCTAssertNil(code(waterfox, "Profiles/bb.Work"))
        XCTAssertEqual(code(waterfox, "Profile 1"), "E_PROFILE_INVALID")
        XCTAssertEqual(code("com.google.Chrome", "Profiles/bb.Work"), "E_PROFILE_INVALID")
        XCTAssertEqual(code("com.apple.Safari", "Profiles/bb.Work"), "E_PROFILE_BROWSER")
    }

    func testRoundTrips() throws {
        var (cfg, home, _, _) = makeSampleConfig()
        try cfg.setAction(.openApplication(bundleIdentifier: waterfox, path: nil, profile: "Profiles/bb.Work"), folder: home, page: .first, slot: 0)
        XCTAssertEqual(try ConfigStore.decode(ConfigStore.encode(cfg)).0, cfg)
    }

    /// A database shaped like the browser's, left open so its rows stay in the write-ahead log.
    private func openDatabase(rows: [(String, String)]) throws -> OpaquePointer? {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(data.appendingPathComponent("Profile Groups/1a2b3c4d.sqlite").path, &db), SQLITE_OK)
        // Apple's SQLite keeps the log files after closing; the browser's own copy removes them.
        var persist: Int32 = 0
        sqlite3_file_control(db, "main", SQLITE_FCNTL_PERSIST_WAL, &persist)
        var sql = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE Profiles(id INTEGER NOT NULL, path TEXT NOT NULL UNIQUE, name TEXT NOT NULL, avatar TEXT NOT NULL,
          themeId TEXT NOT NULL, themeFg TEXT NOT NULL, themeBg TEXT NOT NULL, PRIMARY KEY(id));
        """
        for (path, name) in rows { sql += "INSERT INTO Profiles VALUES(NULL,'\(path)','\(name)','a','t','f','b');" }
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        return db
    }
}
