import Foundation

/// Abstraction over the OS audio API for input devices.
/// macOS: CoreAudio (DeckMac/Platform/CoreAudioMicrophoneBackend). Linux: PulseAudio/PipeWire (later).
/// Implementations must never record audio and must not require microphone permission.
public protocol MicrophoneBackend: AnyObject {
    /// The current default input device, or nil if none.
    func defaultInputDevice() -> MicDeviceInfo?
    /// Every connected input device.
    func inputDevices() -> [MicDeviceInfo]
    func hasWritableMute(_ device: MicDeviceInfo) -> Bool
    func mute(_ device: MicDeviceInfo) throws -> Bool
    func setMute(_ device: MicDeviceInfo, _ muted: Bool) throws
    /// Channels (element indices) whose input volume scalar is writable. Element 0 is the main element.
    func writableVolumeChannels(_ device: MicDeviceInfo) -> [UInt32]
    func volume(_ device: MicDeviceInfo, channel: UInt32) throws -> Float
    func setVolume(_ device: MicDeviceInfo, channel: UInt32, _ value: Float) throws
    /// Extra facts for the `mic_probe` log event. Must not include the device's name or UID.
    func probeDetails(_ device: MicDeviceInfo) -> [String: LogValue]
}

public extension MicrophoneBackend {
    func probeDetails(_ device: MicDeviceInfo) -> [String: LogValue] { [:] }
}

public struct MicDeviceInfo: Equatable, Hashable, Sendable {
    /// OS-level handle (AudioObjectID on macOS). Not stable across reconnects.
    public var handle: UInt32
    /// Stable identifier (kAudioDevicePropertyDeviceUID on macOS).
    public var uid: String
    public var name: String
    /// False for virtual and aggregate devices, which only pass on sound from elsewhere.
    public var isPhysical: Bool
    public init(handle: UInt32, uid: String, name: String, isPhysical: Bool = true) {
        self.handle = handle; self.uid = uid; self.name = name; self.isPhysical = isPhysical
    }
}

/// Which microphone(s) the mute key controls. One choice for the whole app, kept per Mac
/// (device UIDs mean nothing on another computer, so it is not part of the layout).
public enum MicTarget: Hashable, Sendable, Codable {
    case systemDefault
    /// Every physical microphone, plus the default input whatever it is.
    case all
    /// `name` is kept to show something while the device is disconnected.
    case device(uid: String, name: String)

    var logName: String {
        switch self {
        case .systemDefault: return "default"
        case .all: return "all"
        case .device: return "device"
        }
    }
}

public enum MicControlMethod: String, Sendable, Equatable, Codable {
    case muteProperty = "mute_property"
    case volume = "volume"
}

/// What DeckMini can do with the chosen microphone. For `MicTarget.all`, `device` is the default input.
public enum MicCapability: Equatable, Sendable {
    case noInputDevice
    case unsupported(MicDeviceInfo)
    case supported(MicDeviceInfo, MicControlMethod)

    public var device: MicDeviceInfo? {
        switch self {
        case .noInputDevice: return nil
        case .unsupported(let d), .supported(let d, _): return d
        }
    }
}

public enum MicStatus: Equatable, Sendable {
    case noInputDevice
    case unsupported(deviceName: String)
    case live(deviceName: String, method: MicControlMethod)
    case muted(deviceName: String, method: MicControlMethod)
    case error(code: String)

    public var isMuted: Bool { if case .muted = self { return true } else { return false } }
}

public enum MicError: Error, Equatable, Sendable {
    case noInputDevice
    case unsupportedDevice
    case backend(code: String)

    public var code: String {
        switch self {
        case .noInputDevice: return "E_MIC_NO_DEVICE"
        case .unsupportedDevice: return "E_MIC_UNSUPPORTED"
        case .backend(let c): return c
        }
    }
}

/// Saved pre-mute state, restored exactly on unmute.
public struct MicSavedState: Equatable, Sendable, Codable {
    public var method: MicControlMethod
    public var previousMute: Bool?
    public var previousVolumes: [UInt32: Float]
}

/// Mute/unmute state machine for the chosen microphone(s), by default the default input device.
///
/// Policy:
/// 1. Prefer the hardware mute property if writable; otherwise zero all writable volume channels.
/// 2. Before muting, save the exact previous mute/volume state, keyed by device UID.
/// 3. Unmuting restores the saved state for that device. If no saved state exists (muted
///    elsewhere), unmute clears the mute property, or for volume control sets volume to 1.0.
/// 4. On a default-device change nothing is changed automatically; status is re-probed.
///    Saved state is kept per UID, so AirPods that disconnect and reconnect can still be restored.
/// 5. Saved volumes are also written to `stateFile`, so quitting or crashing while muted does not
///    lose them. DeckMini never unmutes on its own.
/// 6. While DeckMini has a device muted by volume, a volume raised by another program is set back
///    to 0 (`holdMute`). Chrome raises a zero input volume when a call starts, which would
///    otherwise silently unmute. The mute property is not held: a headset's own button may clear it.
/// 7. With `MicTarget.all` the status is muted only if every controllable microphone is. If the
///    default input can't be controlled the status is unsupported, never a misleading "muted".
public final class MicrophoneController {
    private let backend: MicrophoneBackend
    private let logger: DeckLogger?
    private let stateFile: URL?
    private let targetFile: URL?
    /// Change only while live: a microphone that is no longer chosen keeps its current state.
    public var target: MicTarget { didSet { if target != oldValue { writeTarget() } } }
    public private(set) var saved: [String: MicSavedState] = [:] { didSet { if saved != oldValue { writeState() } } }
    /// Devices muted by volume that have been seen at 0 since. Only these are held at 0, so a device
    /// that never reaches 0 can't cause an endless series of writes.
    private var held: Set<String> = []
    private var loggedHold: Set<String> = []
    /// Chosen devices at the last `holdMute`, by UID, to recognise one that was just (re)connected.
    private var known: [String: UInt32] = [:]
    private static let mutedVolumeEpsilon: Float = 0.0001

    public init(backend: MicrophoneBackend, logger: DeckLogger? = nil, stateFile: URL? = nil, targetFile: URL? = nil) {
        self.backend = backend
        self.logger = logger
        self.stateFile = stateFile
        self.targetFile = targetFile
        self.target = targetFile.flatMap(Self.readTarget) ?? .systemDefault
        self.saved = stateFile.map(Self.readState) ?? [:]
    }

    private static func readTarget(_ file: URL) -> MicTarget? {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16 * 1024,
              let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(MicTarget.self, from: data)
    }

    private func writeTarget() {
        guard let targetFile else { return }
        do { try JSONEncoder().encode(target).write(to: targetFile, options: [.atomic]) } catch {
            logger?.log(.warning, .microphone, "mic_target_save", ["result": "failed", "error_code": "E_MIC_STATE"])
        }
    }

    private static func readState(_ file: URL) -> [String: MicSavedState] {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 256 * 1024,
              let data = try? Data(contentsOf: file),
              let states = try? JSONDecoder().decode([String: MicSavedState].self, from: data) else { return [:] }
        return states.filter { $0.value.previousVolumes.values.allSatisfy { (0...1).contains($0) } }
    }

    private func writeState() {
        guard let stateFile else { return }
        // Only volumes need restoring; the mute property has no level to lose.
        let volumes = saved.filter { $0.value.method == .volume }
        do {
            if volumes.isEmpty {
                if FileManager.default.fileExists(atPath: stateFile.path) { try FileManager.default.removeItem(at: stateFile) }
            } else {
                try JSONEncoder().encode(volumes).write(to: stateFile, options: [.atomic])
            }
        } catch {
            logger?.log(.warning, .microphone, "mic_state_save", ["result": "failed", "error_code": "E_MIC_STATE"])
        }
    }

    /// The connected devices the mute key applies to, default input first.
    public func targets() -> [MicDeviceInfo] {
        switch target {
        case .systemDefault:
            return backend.defaultInputDevice().map { [$0] } ?? []
        case .device(let uid, _):
            return backend.inputDevices().filter { $0.uid == uid }
        case .all:
            let main = backend.defaultInputDevice()
            return (main.map { [$0] } ?? []) + backend.inputDevices().filter { $0.isPhysical && $0.uid != main?.uid }
        }
    }

    private func method(_ dev: MicDeviceInfo) -> MicControlMethod? {
        if backend.hasWritableMute(dev) { return .muteProperty }
        return backend.writableVolumeChannels(dev).isEmpty ? nil : .volume
    }

    private func controllable() -> [(MicDeviceInfo, MicControlMethod)] {
        targets().compactMap { dev in method(dev).map { (dev, $0) } }
    }

    /// Names of chosen microphones that DeckMini can't mute.
    public func uncontrollableNames() -> [String] { targets().filter { method($0) == nil }.map(\.name) }

    /// Non-mutating capability probe.
    public func probe() -> MicCapability {
        guard let dev = targets().first else { return .noInputDevice }
        return method(dev).map { .supported(dev, $0) } ?? .unsupported(dev)
    }

    public func status() -> MicStatus {
        switch probe() {
        case .noInputDevice: return .noInputDevice
        case .unsupported(let d): return .unsupported(deviceName: d.name)
        case .supported(let d, let method):
            let name = target == .all ? "All microphones" : d.name
            do {
                let muted = try controllable().allSatisfy { try isMuted($0.0, $0.1) }
                return muted ? .muted(deviceName: name, method: method) : .live(deviceName: name, method: method)
            } catch {
                return .error(code: (error as? MicError)?.code ?? "E_MIC_READ")
            }
        }
    }

    /// Logs the capability probe result. Called on launch and on device change.
    @discardableResult
    public func logProbe(reason: String) -> MicCapability {
        let cap = probe()
        var fields: [String: LogValue] = ["reason": .string(reason), "target": .string(target.logName),
                                         "devices": .int(targets().count)]
        switch cap {
        case .noInputDevice: fields["result"] = "no_device"
        case .unsupported: fields["result"] = "unsupported"
        case .supported(_, let m): fields["result"] = "supported"; fields["method"] = .string(m.rawValue)
        }
        if let device = cap.device { fields.merge(backend.probeDetails(device)) { own, _ in own } }
        logger?.log(.info, .microphone, "mic_probe", fields)
        return cap
    }

    /// Call when the devices or their mute/volume changed. Sets the volume back to 0 if another program
    /// raised it while DeckMini has the device muted. A device that has just been connected or become
    /// the default is never changed; if it is live by then, it is no longer held.
    public func holdMute() {
        let devices = targets()
        let previous = known
        known = Dictionary(devices.map { ($0.uid, $0.handle) }, uniquingKeysWith: { first, _ in first })
        for dev in devices where method(dev) == .volume && saved[dev.uid]?.method == .volume {
            guard let muted = try? isMuted(dev, .volume) else { continue }
            if muted { held.insert(dev.uid); continue }
            if previous[dev.uid] != dev.handle { held.remove(dev.uid) }
            guard held.contains(dev.uid) else { continue }
            do {
                for ch in backend.writableVolumeChannels(dev) where try backend.volume(dev, channel: ch) > Self.mutedVolumeEpsilon {
                    try backend.setVolume(dev, channel: ch, 0)
                }
                // Once per mute: dragging the System Settings slider would otherwise fill the log.
                if loggedHold.insert(dev.uid).inserted { logger?.log(.info, .microphone, "mic_mute_held", ["result": "ok"]) }
            } catch {
                held.remove(dev.uid)
                logger?.log(.error, .microphone, "mic_mute_held", ["result": "failed", "error_code": "E_MIC_WRITE"])
            }
        }
    }

    /// Mutes everything chosen, or unmutes it if all of it is muted. One microphone failing doesn't
    /// stop the others; the error is thrown afterwards.
    @discardableResult
    public func toggle() throws -> MicStatus {
        switch probe() {
        case .noInputDevice: throw MicError.noInputDevice
        case .unsupported: throw MicError.unsupportedDevice
        case .supported: break
        }
        let devices = try controllable().map { (dev: $0.0, method: $0.1, muted: try isMuted($0.0, $0.1)) }
        let unmuting = devices.allSatisfy(\.muted)
        var failure: Error?
        for d in devices where d.muted == unmuting {
            do { if unmuting { try unmute(d.dev, d.method) } else { try mute(d.dev, d.method) } } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
        return status()
    }

    // MARK: - Internals

    private func isMuted(_ dev: MicDeviceInfo, _ method: MicControlMethod) throws -> Bool {
        do {
            switch method {
            case .muteProperty:
                return try backend.mute(dev)
            case .volume:
                let channels = backend.writableVolumeChannels(dev)
                guard !channels.isEmpty else { return false }
                return try channels.allSatisfy { try backend.volume(dev, channel: $0) <= Self.mutedVolumeEpsilon }
            }
        } catch let e as MicError { throw e } catch { throw MicError.backend(code: "E_MIC_READ") }
    }

    private func mute(_ dev: MicDeviceInfo, _ method: MicControlMethod) throws {
        do {
            switch method {
            case .muteProperty:
                let prev = try backend.mute(dev)
                saved[dev.uid] = MicSavedState(method: method, previousMute: prev, previousVolumes: [:])
                try backend.setMute(dev, true)
            case .volume:
                var prev: [UInt32: Float] = [:]
                let earlier = saved[dev.uid]?.previousVolumes ?? [:]
                for ch in backend.writableVolumeChannels(dev) {
                    let now = try backend.volume(dev, channel: ch)
                    // Still at 0 from a mute or unmute that failed halfway: keep the real level.
                    prev[ch] = now <= Self.mutedVolumeEpsilon ? (earlier[ch] ?? now) : now
                }
                saved[dev.uid] = MicSavedState(method: method, previousMute: nil, previousVolumes: prev)
                do {
                    for ch in prev.keys.sorted() { try backend.setVolume(dev, channel: ch, 0) }
                } catch {
                    // Half-muted: put the volumes back. The saved levels stay in case that fails too.
                    for (ch, volume) in prev { try? backend.setVolume(dev, channel: ch, volume) }
                    throw error
                }
            }
            logger?.log(.info, .microphone, "mic_mute", ["result": "ok", "method": .string(method.rawValue)])
        } catch {
            logger?.log(.error, .microphone, "mic_mute", ["result": "failed", "error_code": "E_MIC_WRITE"])
            throw MicError.backend(code: "E_MIC_WRITE")
        }
    }

    private func unmute(_ dev: MicDeviceInfo, _ method: MicControlMethod) throws {
        let state = saved[dev.uid]
        var restored = false
        held.remove(dev.uid)
        loggedHold.remove(dev.uid)
        do {
            switch method {
            case .muteProperty:
                // Restore the exact previous value only if it was "unmuted"; if the device was
                // already muted before we touched it, toggling still means "make it live".
                try backend.setMute(dev, false)
                restored = state?.method == .muteProperty
            case .volume:
                let channels = backend.writableVolumeChannels(dev)
                if let state, state.method == .volume, !state.previousVolumes.isEmpty,
                   state.previousVolumes.values.contains(where: { $0 > Self.mutedVolumeEpsilon }) {
                    for ch in channels { try backend.setVolume(dev, channel: ch, state.previousVolumes[ch] ?? 1.0) }
                    restored = true
                } else {
                    for ch in channels { try backend.setVolume(dev, channel: ch, 1.0) }
                }
            }
            saved[dev.uid] = nil
            logger?.log(.info, .microphone, "mic_unmute", ["result": "ok", "method": .string(method.rawValue),
                                                            "restored_saved_state": .bool(restored)])
        } catch {
            logger?.log(.error, .microphone, "mic_unmute", ["result": "failed", "error_code": "E_MIC_WRITE"])
            throw MicError.backend(code: "E_MIC_WRITE")
        }
    }
}
