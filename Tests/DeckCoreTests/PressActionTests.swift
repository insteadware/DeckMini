import XCTest
@testable import DeckCore

final class PressTrackerTests: XCTestCase {
    private func token(_ s: PressTracker.Step, _ time: Duration, line: UInt = #line) -> Int {
        guard case .wait(time, let t) = s else { XCTFail("expected a wait of \(time), got \(s)", line: line); return -1 }
        return t
    }

    func testPlainKeyRunsOnPress() {
        var t = PressTracker()
        XCTAssertEqual(t.keyDown(1, double: false, hold: false), .run(.tap))
        XCTAssertEqual(t.keyUp(1), .nothing)
    }

    func testHoldOnlyKey() {
        var t = PressTracker()
        let a = token(t.keyDown(1, double: false, hold: true), PressTracker.holdTime)
        XCTAssertEqual(t.keyUp(1), .run(.tap), "no double tap to wait for")
        XCTAssertNil(t.elapsed(1, token: a), "late timer")
        let b = token(t.keyDown(1, double: false, hold: true), PressTracker.holdTime)
        XCTAssertNil(t.elapsed(1, token: a), "timer of the earlier press")
        XCTAssertEqual(t.elapsed(1, token: b), .hold)
        XCTAssertEqual(t.keyUp(1), .nothing)
    }

    func testAllThree() {
        var t = PressTracker()
        // Tap.
        var hold = token(t.keyDown(1, double: true, hold: true), PressTracker.holdTime)
        var tap = token(t.keyUp(1), .milliseconds(300))
        XCTAssertNil(t.elapsed(1, token: hold), "the hold timer must not end the wait for a second tap")
        XCTAssertEqual(t.elapsed(1, token: tap), .tap)
        // Double tap: on the second press, once, even if that press is held.
        hold = token(t.keyDown(1, double: true, hold: true), PressTracker.holdTime)
        tap = token(t.keyUp(1), .milliseconds(300))
        XCTAssertEqual(t.keyDown(1, double: true, hold: true), .run(.double))
        XCTAssertNil(t.elapsed(1, token: tap))
        XCTAssertNil(t.elapsed(1, token: hold))
        XCTAssertEqual(t.keyUp(1), .nothing)
        // Hold.
        hold = token(t.keyDown(1, double: true, hold: true), PressTracker.holdTime)
        XCTAssertEqual(t.elapsed(1, token: hold), .hold)
        XCTAssertEqual(t.keyUp(1), .nothing)
    }

    func testDoubleOnlyKeyHeldLongIsStillATap() {
        var t = PressTracker()
        XCTAssertEqual(t.keyDown(1, double: true, hold: false), .nothing)
        let tap = token(t.keyUp(1), .milliseconds(300))
        XCTAssertEqual(t.elapsed(1, token: tap), .tap)
    }

    func testDoubleTapTimeCanBeChanged() {
        var t = PressTracker()
        t.doubleTapTime = .milliseconds(900)
        _ = t.keyDown(1, double: true, hold: false)
        _ = token(t.keyUp(1), .milliseconds(900))
    }

    func testAnotherKeySettlesAWaitingTapButNotAHeldKey() {
        var t = PressTracker()
        _ = t.keyDown(1, double: true, hold: true)
        let tap = token(t.keyUp(1), .milliseconds(300))
        let held = token(t.keyDown(2, double: true, hold: true), PressTracker.holdTime)
        XCTAssertEqual(t.finishTaps(except: 1), [], "not by its own second press")
        XCTAssertEqual(t.finishTaps(except: 3), [1])
        XCTAssertNil(t.elapsed(1, token: tap), "runs once")
        XCTAssertEqual(t.elapsed(2, token: held), .hold)
    }

    func testCancel() {
        var t = PressTracker()
        let a = token(t.keyDown(1, double: true, hold: true), PressTracker.holdTime)
        _ = t.keyDown(2, double: true, hold: false)
        let b = token(t.keyUp(2), .milliseconds(300))
        t.cancelAll()
        XCTAssertNil(t.elapsed(1, token: a)); XCTAssertNil(t.elapsed(2, token: b))
        XCTAssertEqual(t.keyUp(1), .nothing)
    }
}

final class KeyExtrasTests: XCTestCase {
    private let url = Action.openURL(URL(string: "https://extra.example")!)
    private let app = Action.openApplication(bundleIdentifier: "com.apple.Safari", path: nil)

    private func key(_ cfg: DeckConfig, _ slot: Int) -> Slot { cfg.root!.slot(page: .first, slot: slot) }
    private func roundTrip(_ cfg: DeckConfig) throws -> DeckConfig { try ConfigStore.decode(ConfigStore.encode(cfg)).0 }

    func testDefaultsForKeysThatOpenSomething() throws {
        var (cfg, home, _, _) = makeSampleConfig()
        XCTAssertEqual(key(cfg, 2).double, .minimize)
        XCTAssertEqual(key(cfg, 2).hold, .quit)
        XCTAssertEqual(key(cfg, 5).actions, [.toggleMicrophoneMute])
        XCTAssertEqual(key(cfg, 1).actions.count, 1, "folder")
        XCTAssertEqual(try roundTrip(cfg), cfg)

        // None sticks through edits and reloads.
        try cfg.setExtra(nil, on: .double, folder: home, page: .first, slot: 2)
        try cfg.setExtra(nil, on: .hold, folder: home, page: .first, slot: 2)
        try cfg.setAction(url, folder: home, page: .first, slot: 2)
        XCTAssertEqual(key(cfg, 2).actions, [url])
        XCTAssertEqual(try roundTrip(cfg), cfg)

        // Defaults fill only what is free, and go away with the app.
        try cfg.setExtra(.toggleMicrophoneMute, on: .hold, folder: home, page: .first, slot: 5)
        try cfg.setAction(app, folder: home, page: .first, slot: 5)
        XCTAssertEqual(key(cfg, 5).actions, [app, .minimize, .toggleMicrophoneMute])
        try cfg.setAction(.toggleMicrophoneMute, folder: home, page: .first, slot: 5)
        XCTAssertEqual(key(cfg, 5).actions, [.toggleMicrophoneMute, .toggleMicrophoneMute])
        XCTAssertTrue(ConfigValidator.isValid(cfg))
    }

    func testMigrationsKeepChoicesAndUpdateOldDefaults() throws {
        var (cfg, home, _, _) = makeSampleConfig()
        func with(_ double: Action?, _ hold: Action?, version: Int) -> DeckConfig {
            var c = cfg
            c.version = version
            c.folders[0].pages[0].slots[2].double = double
            c.folders[0].pages[0].slots[2].hold = hold
            return c
        }
        try cfg.setExtra(.toggleMicrophoneMute, on: .hold, folder: home, page: .first, slot: 5)
        for v in [4, 5] { XCTAssertEqual(try roundTrip(with(nil, nil, version: v)), cfg, "v\(v) gets the defaults, other keys unchanged") }
        XCTAssertEqual(try roundTrip(with(nil, .minimize, version: 6)), cfg, "old default")
        XCTAssertEqual(key(try roundTrip(with(nil, nil, version: 6)), 2).actions.count, 1, "None was chosen in v6")
        XCTAssertEqual(key(try roundTrip(with(nil, url, version: 6)), 2).hold, url)
        XCTAssertNil(key(try roundTrip(with(nil, url, version: 5)), 2).double)
        var swapped = cfg
        swapped.version = 6
        swapped.folders[0].pages[0].slots[2] = Slot(.minimize, hold: url)
        XCTAssertEqual(key(try roundTrip(swapped), 2), Slot(.minimize, hold: url))
    }

    func testAppControlTradesPlacesWithOpen() throws {
        var (cfg, home, _, _) = makeSampleConfig()
        try cfg.setStyle(KeyStyle(title: "Site"), folder: home, page: .first, slot: 2)
        let original = cfg, open = key(cfg, 2).action
        try cfg.setAppControl(.minimize, on: .tap, folder: home, page: .first, slot: 2)
        XCTAssertEqual(key(cfg, 2), Slot(.minimize, style: KeyStyle(title: "Site"), double: open, hold: .quit))
        XCTAssertEqual(key(cfg, 2).faceAction, open)
        XCTAssertEqual(try roundTrip(cfg), cfg)
        XCTAssertThrowsError(try cfg.setExtra(nil, on: .double, folder: home, page: .first, slot: 2), "nothing would open")
        try cfg.setAppControl(.minimize, on: .double, folder: home, page: .first, slot: 2)
        XCTAssertEqual(cfg, original)
        try cfg.setAppControl(.quit, on: .tap, folder: home, page: .first, slot: 2)
        XCTAssertEqual(key(cfg, 2).actions, [.quit, .minimize, open])
        // With nothing to trade with, a free trigger is used.
        cfg = original
        try cfg.setExtra(nil, on: .hold, folder: home, page: .first, slot: 2)
        try cfg.setAppControl(.quit, on: .tap, folder: home, page: .first, slot: 2)
        XCTAssertEqual(key(cfg, 2).actions, [.quit, .minimize, open])
        // Never at the cost of an unrelated action.
        cfg = original
        try cfg.setExtra(.toggleMicrophoneMute, on: .hold, folder: home, page: .first, slot: 2)
        XCTAssertThrowsError(try cfg.setAppControl(.quit, on: .tap, folder: home, page: .first, slot: 2))
        XCTAssertEqual(key(cfg, 2).hold, .toggleMicrophoneMute)
    }

    func testRejectsWhatCannotWork() throws {
        var (cfg, home, projects, _) = makeSampleConfig()
        let file = Action.openURL(URL(string: "file:///etc/passwd")!)
        for t in [KeyTrigger.double, .hold] {
            XCTAssertThrowsError(try cfg.setExtra(url, on: t, folder: home, page: .first, slot: 0), "empty key")
            XCTAssertThrowsError(try cfg.setExtra(.quit, on: t, folder: home, page: .first, slot: 5), "mic key opens nothing")
            for bad in [file, .openFolder(projects), .empty] {
                XCTAssertThrowsError(try cfg.setExtra(bad, on: t, folder: home, page: .first, slot: 2))
                var tampered = cfg
                tampered.folders[0].pages[0].slots[2][t] = bad
                XCTAssertFalse(ConfigValidator.isValid(tampered), "\(bad.typeName) must also be refused in a loaded file")
            }
            var tampered = cfg
            tampered.folders[0].pages[0].slots[5][t] = .quit
            XCTAssertFalse(ConfigValidator.isValid(tampered))
        }
        for t in KeyTrigger.allCases {
            for slot in [0, 1, 5] { XCTAssertThrowsError(try cfg.setAppControl(.quit, on: t, folder: home, page: .first, slot: slot)) }
        }
        XCTAssertThrowsError(try cfg.setAction(.quit, folder: home, page: .first, slot: 0))
    }

    func testMoveClearAndCopyExtras() throws {
        var (cfg, home, _, _) = makeSampleConfig()
        let old = key(cfg, 2)
        try cfg.moveSlot(from: SlotAddress(folder: home, page: .first, slot: 2), to: SlotAddress(folder: home, page: .first, slot: 4))
        XCTAssertEqual(key(cfg, 4), old)
        try cfg.clearSlot(folder: home, page: .first, slot: 4)
        XCTAssertEqual(key(cfg, 4), .empty)
        // On a folder key, extras that need an app are dropped; others are kept.
        try cfg.copyExtras(from: old, folder: home, page: .first, slot: 1)
        XCTAssertEqual(key(cfg, 1).actions.count, 1)
        try cfg.copyExtras(from: Slot(app, double: url, hold: .quit), folder: home, page: .first, slot: 1)
        XCTAssertEqual(key(cfg, 1).double, url)
        XCTAssertEqual(key(cfg, 1).hold, .quit)
        XCTAssertTrue(ConfigValidator.isValid(cfg))
    }

    func testDoubleTapTimeIsMigratedSavedAndLimited() throws {
        var (cfg, _, _, _) = makeSampleConfig()
        XCTAssertEqual(cfg.doubleTapMs, 300)
        cfg.doubleTapMs = 900
        XCTAssertEqual(try roundTrip(cfg), cfg)
        var doc = try XCTUnwrap(JSONSerialization.jsonObject(with: ConfigStore.encode(cfg)) as? [String: Any])
        doc["version"] = 7
        doc["doubleTapMs"] = nil
        let old = try ConfigStore.decode(JSONSerialization.data(withJSONObject: doc)).0
        XCTAssertEqual(old.doubleTapMs, 300)
        XCTAssertEqual(old.folders, cfg.folders)
        for bad in [0, 199, 1501] {
            cfg.doubleTapMs = bad
            XCTAssertTrue(ConfigValidator.validate(cfg).contains { $0.kind == .doubleTapOutOfRange })
        }
    }

    func testNavigatorSlotForKey() {
        let (cfg, _, projects, _) = makeSampleConfig()
        var nav = DeckNavigator(config: cfg)
        XCTAssertEqual(nav.slot(forKey: 2)?.key.hold, .quit)
        XCTAssertNil(nav.slot(forKey: 9))
        _ = nav.enter(folder: projects)
        XCTAssertNil(nav.slot(forKey: DeckLayout.backKey))
        XCTAssertNil(nav.slot(forKey: DeckLayout.pageToggleKey))
        XCTAssertEqual(nav.slot(forKey: 4)?.index, 2)
    }

    func testHiddenBrowserIsOnlyShownForTheLinkLastUsedInIt() {
        let other = Action.openURL(URL(string: "https://other.example")!)
        var m = LinkMemory()
        XCTAssertTrue(m.shouldOnlyShow(url, in: "a"), "nothing known yet, e.g. after a relaunch")
        m.used(url, in: "a")
        XCTAssertTrue(m.shouldOnlyShow(url, in: "a"))
        XCTAssertFalse(m.shouldOnlyShow(other, in: "a"), "another key's page has to open")
        m.used(other, in: "a")
        XCTAssertFalse(m.shouldOnlyShow(url, in: "a"))
        m.used(url, in: "b")
        XCTAssertTrue(m.shouldOnlyShow(other, in: "a"), "browsers are separate")
        // Hidden with the browser's own key.
        m.hid(app, in: "a")
        XCTAssertTrue(m.shouldOnlyShow(other, in: "a"), "the page is still there")
        m.hid(app, in: "c")
        XCTAssertFalse(m.shouldOnlyShow(url, in: "c"), "no link was opened there, so open it")
        m.hid(url, in: "a")
        XCTAssertFalse(m.shouldOnlyShow(other, in: "a"))
    }
}
