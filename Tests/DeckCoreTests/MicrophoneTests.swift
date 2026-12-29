import XCTest
@testable import DeckCore

/// Mock CoreAudio-like backend: properties per device UID.
final class MockMicBackend: MicrophoneBackend {
    struct Dev {
        var info: MicDeviceInfo
        var muteWritable: Bool
        var mute: Bool = false
        var volumes: [UInt32: Float] = [:]  // writable channels
    }
    var devices: [String: Dev] = [:]
    var defaultUID: String?
    var failWrites = false
    /// Fail this many writes to `failChannel`.
    var failCount = 0
    var failChannel: UInt32 = 0
    var writeLog: [String] = []

    func add(_ uid: String, muteWritable: Bool, volumes: [UInt32: Float] = [:], handle: UInt32 = 1) {
        devices[uid] = Dev(info: MicDeviceInfo(handle: handle, uid: uid, name: uid), muteWritable: muteWritable, volumes: volumes)
    }

    func defaultInputDevice() -> MicDeviceInfo? { defaultUID.flatMap { devices[$0]?.info } }
    func inputDevices() -> [MicDeviceInfo] { devices.values.map(\.info).sorted { $0.uid < $1.uid } }
    func hasWritableMute(_ d: MicDeviceInfo) -> Bool { devices[d.uid]?.muteWritable ?? false }
    func mute(_ d: MicDeviceInfo) throws -> Bool { devices[d.uid]!.mute }
    func setMute(_ d: MicDeviceInfo, _ m: Bool) throws {
        if failWrites { throw NSError(domain: "x", code: 1) }
        writeLog.append("mute=\(m)"); devices[d.uid]!.mute = m
    }
    func writableVolumeChannels(_ d: MicDeviceInfo) -> [UInt32] { devices[d.uid]?.volumes.keys.sorted() ?? [] }
    func volume(_ d: MicDeviceInfo, channel: UInt32) throws -> Float { devices[d.uid]!.volumes[channel]! }
    func setVolume(_ d: MicDeviceInfo, channel: UInt32, _ v: Float) throws {
        if failWrites { throw NSError(domain: "x", code: 1) }
        if channel == failChannel, failCount > 0 { failCount -= 1; throw NSError(domain: "x", code: 2) }
        writeLog.append("vol[\(channel)]=\(v)"); devices[d.uid]!.volumes[channel] = v
    }
}

final class MicrophoneTests: XCTestCase {
    func testNoDevice() {
        let b = MockMicBackend()
        let c = MicrophoneController(backend: b)
        XCTAssertEqual(c.probe(), .noInputDevice)
        XCTAssertEqual(c.status(), .noInputDevice)
        XCTAssertThrowsError(try c.toggle()) { XCTAssertEqual($0 as? MicError, .noInputDevice) }
    }

    func testUnsupportedDevice() {
        let b = MockMicBackend()
        b.add("usb-mic", muteWritable: false)
        b.defaultUID = "usb-mic"
        let c = MicrophoneController(backend: b)
        XCTAssertEqual(c.status(), .unsupported(deviceName: "usb-mic"))
        XCTAssertThrowsError(try c.toggle()) { XCTAssertEqual($0 as? MicError, .unsupportedDevice) }
        XCTAssertTrue(b.writeLog.isEmpty, "probe/status must not mutate")
    }

    func testPrefersMuteProperty() throws {
        let b = MockMicBackend()
        b.add("airpods", muteWritable: true, volumes: [0: 0.8])
        b.defaultUID = "airpods"
        let c = MicrophoneController(backend: b)
        XCTAssertEqual(c.probe(), .supported(b.devices["airpods"]!.info, .muteProperty))
        XCTAssertEqual(try c.toggle(), .muted(deviceName: "airpods", method: .muteProperty))
        XCTAssertTrue(b.devices["airpods"]!.mute)
        XCTAssertEqual(b.devices["airpods"]!.volumes[0], 0.8, "volume untouched when mute property is used")
        XCTAssertEqual(c.saved["airpods"]?.previousMute, false)
        XCTAssertEqual(try c.toggle(), .live(deviceName: "airpods", method: .muteProperty))
        XCTAssertFalse(b.devices["airpods"]!.mute)
        XCTAssertNil(c.saved["airpods"])
    }

    func testVolumeFallbackSavesAndRestoresExactValues() throws {
        let b = MockMicBackend()
        b.add("airpods", muteWritable: false, volumes: [1: 0.42, 2: 0.37])
        b.defaultUID = "airpods"
        let c = MicrophoneController(backend: b)
        XCTAssertEqual(try c.toggle(), .muted(deviceName: "airpods", method: .volume))
        XCTAssertEqual(b.devices["airpods"]!.volumes, [1: 0, 2: 0])
        XCTAssertEqual(c.status(), .muted(deviceName: "airpods", method: .volume))
        XCTAssertEqual(try c.toggle(), .live(deviceName: "airpods", method: .volume))
        XCTAssertEqual(b.devices["airpods"]!.volumes, [1: 0.42, 2: 0.37])
    }

    func testVolumeUnmuteWithoutSavedStateUsesFullVolume() throws {
        let b = MockMicBackend()
        b.add("mic", muteWritable: false, volumes: [0: 0])
        b.defaultUID = "mic"
        let c = MicrophoneController(backend: b)
        XCTAssertTrue(c.status().isMuted)
        _ = try c.toggle()
        XCTAssertEqual(b.devices["mic"]!.volumes[0], 1.0)
    }

    func testExternallyMutedDeviceToggleUnmutes() throws {
        let b = MockMicBackend()
        b.add("airpods", muteWritable: true)
        b.devices["airpods"]!.mute = true
        b.defaultUID = "airpods"
        let c = MicrophoneController(backend: b)
        XCTAssertEqual(try c.toggle(), .live(deviceName: "airpods", method: .muteProperty))
        XCTAssertFalse(b.devices["airpods"]!.mute)
    }

    func testDefaultDeviceChangeKeepsSavedStatePerDevice() throws {
        let b = MockMicBackend()
        b.add("airpods", muteWritable: false, volumes: [0: 0.6], handle: 10)
        b.add("builtin", muteWritable: true, handle: 20)
        b.defaultUID = "airpods"
        let c = MicrophoneController(backend: b)
        _ = try c.toggle() // mute AirPods via volume
        // AirPods disconnect: default switches to built-in mic, which is live — not auto-muted.
        b.defaultUID = "builtin"
        XCTAssertEqual(c.status(), .live(deviceName: "builtin", method: .muteProperty))
        XCTAssertFalse(b.devices["builtin"]!.mute)
        // AirPods reconnect with a new handle; saved state is keyed by UID.
        b.devices["airpods"]!.info.handle = 11
        b.defaultUID = "airpods"
        XCTAssertTrue(c.status().isMuted)
        _ = try c.toggle()
        XCTAssertEqual(b.devices["airpods"]!.volumes[0], 0.6)
    }

    func testHalfFailedMuteOrUnmuteKeepsTheRealVolumes() throws {
        for failures in [1, 2] { // 2 = putting the volume back fails as well
            let b = MockMicBackend()
            b.add("mic", muteWritable: false, volumes: [1: 0.42, 2: 0.37])
            b.defaultUID = "mic"
            let c = MicrophoneController(backend: b)
            b.failChannel = 2; b.failCount = failures
            XCTAssertThrowsError(try c.toggle())
            XCTAssertEqual(b.devices["mic"]!.volumes, [1: 0.42, 2: 0.37], "nothing left half-muted")

            _ = try c.toggle()
            XCTAssertTrue(c.status().isMuted)
            b.failCount = 1
            XCTAssertThrowsError(try c.toggle(), "unmute fails on channel 2")
            _ = try c.toggle() // channel 1 is live, so this mutes again
            _ = try c.toggle()
            XCTAssertEqual(b.devices["mic"]!.volumes, [1: 0.42, 2: 0.37])
        }
    }

    func testVolumesSurviveQuittingWhileMuted() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("deckmini-mic-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let b = MockMicBackend()
        b.add("mic", muteWritable: false, volumes: [1: 0.42, 2: 0.37])
        b.defaultUID = "mic"
        _ = try MicrophoneController(backend: b, stateFile: file).toggle()

        let relaunched = MicrophoneController(backend: b, stateFile: file)
        XCTAssertTrue(relaunched.status().isMuted, "never unmuted by itself")
        _ = try relaunched.toggle()
        XCTAssertEqual(b.devices["mic"]!.volumes, [1: 0.42, 2: 0.37])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "nothing left to remember")

        try Data("junk".utf8).write(to: file)
        XCTAssertEqual(MicrophoneController(backend: b, stateFile: file).saved, [:])
    }

    private func volumeMic() -> (MockMicBackend, MicrophoneController) {
        let b = MockMicBackend()
        b.add("mic", muteWritable: false, volumes: [1: 0.42, 2: 0.37])
        b.defaultUID = "mic"
        return (b, MicrophoneController(backend: b))
    }

    func testVolumeRaisedByAnotherAppWhileMutedIsPutBackToZero() throws {
        let (b, c) = volumeMic()
        _ = try c.toggle()
        c.holdMute()
        for _ in 0..<2 { // Chrome raises a zero input volume when a call starts
            b.devices["mic"]!.volumes = [1: 0.08, 2: 0.08]
            c.holdMute()
            XCTAssertEqual(b.devices["mic"]!.volumes, [1: 0, 2: 0])
        }
        let writes = b.writeLog.count
        c.holdMute()
        XCTAssertEqual(b.writeLog.count, writes, "the change caused by our own write causes no more")

        _ = try c.toggle()
        c.holdMute()
        XCTAssertEqual(b.devices["mic"]!.volumes, [1: 0.42, 2: 0.37], "the user's own level, and not re-muted")
    }

    func testHoldNeverMutesALiveMic() throws {
        let (b, c) = volumeMic()
        c.holdMute()
        XCTAssertTrue(b.writeLog.isEmpty)
        b.devices["mic"]!.volumes = [1: 0, 2: 0] // zeroed by someone else, not by DeckMini
        c.holdMute()
        b.devices["mic"]!.volumes = [1: 0.5, 2: 0.5]
        c.holdMute()
        XCTAssertTrue(b.writeLog.isEmpty)
    }

    func testHoldLeavesAReconnectedLiveMicAlone() throws {
        let (b, c) = volumeMic()
        _ = try c.toggle()
        c.holdMute()
        b.defaultUID = nil
        c.holdMute()
        b.defaultUID = "mic"
        b.devices["mic"]!.volumes = [1: 0.5, 2: 0.5]
        c.holdMute()
        c.holdMute()
        XCTAssertEqual(b.devices["mic"]!.volumes, [1: 0.5, 2: 0.5])
    }

    func testHoldDoesNotFightAHeadsetsOwnMuteButton() throws {
        let b = MockMicBackend()
        b.add("airpods", muteWritable: true, volumes: [0: 0.8])
        b.defaultUID = "airpods"
        let c = MicrophoneController(backend: b)
        _ = try c.toggle()
        c.holdMute()
        b.devices["airpods"]!.mute = false
        c.holdMute()
        XCTAssertFalse(c.status().isMuted)
    }

    func testHoldStopsAfterAFailedWrite() throws {
        let (b, c) = volumeMic()
        _ = try c.toggle()
        c.holdMute()
        b.devices["mic"]!.volumes = [1: 0.08, 2: 0.08]
        b.failWrites = true
        c.holdMute()
        XCTAssertFalse(c.status().isMuted, "the key must show the mic is live")
    }

    /// AirPods are the default input; the laptop microphone can only be muted by volume.
    private func laptop(target: MicTarget) -> (MockMicBackend, MicrophoneController) {
        let b = MockMicBackend()
        b.add("airpods", muteWritable: true, handle: 10)
        b.add("builtin", muteWritable: false, volumes: [0: 0.6], handle: 20)
        b.add("virtual", muteWritable: true, handle: 30)
        b.devices["virtual"]!.info.isPhysical = false
        b.defaultUID = "airpods"
        let c = MicrophoneController(backend: b)
        c.target = target
        return (b, c)
    }

    func testChosenMicIsMutedInsteadOfTheDefault() throws {
        let (b, c) = laptop(target: .device(uid: "builtin", name: "Laptop"))
        XCTAssertEqual(try c.toggle(), .muted(deviceName: "builtin", method: .volume))
        XCTAssertFalse(b.devices["airpods"]!.mute)
        c.holdMute()
        b.devices["builtin"]!.volumes[0] = 0.1
        c.holdMute()
        XCTAssertEqual(b.devices["builtin"]!.volumes[0], 0, "held although it isn't the default input")
        _ = try c.toggle()
        XCTAssertEqual(b.devices["builtin"]!.volumes[0], 0.6)
        b.devices["builtin"] = nil
        XCTAssertEqual(c.status(), .noInputDevice, "never falls back to another microphone")
        XCTAssertThrowsError(try c.toggle()) { XCTAssertEqual($0 as? MicError, .noInputDevice) }
    }

    func testAllMutesEveryPhysicalMic() throws {
        let (b, c) = laptop(target: .all)
        XCTAssertTrue(try c.toggle().isMuted)
        XCTAssertTrue(b.devices["airpods"]!.mute)
        XCTAssertEqual(b.devices["builtin"]!.volumes[0], 0)
        XCTAssertFalse(b.devices["virtual"]!.mute)
        // The headset's own button makes one live: shown as live, and the next press mutes it again.
        b.devices["airpods"]!.mute = false
        XCTAssertFalse(c.status().isMuted)
        XCTAssertTrue(try c.toggle().isMuted)
        XCTAssertFalse(try c.toggle().isMuted)
        XCTAssertEqual(b.devices["builtin"]!.volumes[0], 0.6, "the level from before the first mute")
    }

    func testAllReportsWhatItCannotMute() throws {
        let (b, c) = laptop(target: .all)
        b.add("usb", muteWritable: false, handle: 40)
        XCTAssertEqual(c.uncontrollableNames(), ["usb"])
        XCTAssertTrue(try c.toggle().isMuted)
        b.defaultUID = "usb"
        XCTAssertEqual(c.status(), .unsupported(deviceName: "usb"), "the default input is live: never shown as muted")
    }

    func testAllKeepsGoingWhenOneMicFails() throws {
        let (b, c) = laptop(target: .all)
        b.add("another", muteWritable: false, volumes: [5: 0.5], handle: 50)
        b.failChannel = 5; b.failCount = 1
        XCTAssertThrowsError(try c.toggle())
        XCTAssertTrue(b.devices["airpods"]!.mute)
        XCTAssertEqual(b.devices["builtin"]!.volumes[0], 0)
        XCTAssertFalse(c.status().isMuted)
    }

    func testMicChoiceIsRemembered() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("deckmini-target-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let b = MockMicBackend()
        XCTAssertEqual(MicrophoneController(backend: b, targetFile: file).target, .systemDefault)
        for target in [MicTarget.all, .device(uid: "u", name: "n"), .systemDefault] {
            MicrophoneController(backend: b, targetFile: file).target = target
            XCTAssertEqual(MicrophoneController(backend: b, targetFile: file).target, target)
        }
        try Data("junk".utf8).write(to: file)
        XCTAssertEqual(MicrophoneController(backend: b, targetFile: file).target, .systemDefault)
    }

    func testWriteFailureSurfacesStableCode() {
        let b = MockMicBackend()
        b.add("airpods", muteWritable: true)
        b.defaultUID = "airpods"
        b.failWrites = true
        let c = MicrophoneController(backend: b)
        XCTAssertThrowsError(try c.toggle()) { XCTAssertEqual(($0 as? MicError)?.code, "E_MIC_WRITE") }
    }
}
