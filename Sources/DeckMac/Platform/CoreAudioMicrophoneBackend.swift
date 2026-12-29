import CoreAudio
import Foundation
import DeckCore

// CoreAudio control of input devices' mute/volume properties.
//
// Behavioural reference: Altair (MIT) — default-input mute via hardware mute property with
// volume fallback. No code was copied. This only reads/writes device *properties*; it never
// opens an input stream, so no audio is recorded and no microphone permission is requested.

final class CoreAudioMicrophoneBackend: MicrophoneBackend {
    private func address(_ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                         element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    func defaultInputDevice() -> MicDeviceInfo? {
        var addr = address(kAudioHardwarePropertyDefaultInputDevice)
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return info(id)
    }

    func inputDevices() -> [MicDeviceInfo] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: AudioDeviceID(kAudioObjectUnknown), count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        // Devices may have gone since the size was read: `size` now says how many were filled in.
        return ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size)
            .filter { $0 != kAudioObjectUnknown && inputChannelCount($0) > 0 }.map(info)
    }

    private func info(_ id: AudioDeviceID) -> MicDeviceInfo {
        let transport = transportType(id)
        return MicDeviceInfo(handle: id, uid: string(id, kAudioDevicePropertyDeviceUID) ?? "device-\(id)",
                             name: string(id, kAudioObjectPropertyName) ?? "Input device",
                             isPhysical: transport != kAudioDeviceTransportTypeVirtual && transport != kAudioDeviceTransportTypeAggregate)
    }

    private func transportType(_ id: AudioDeviceID) -> UInt32? {
        var addr = address(kAudioDevicePropertyTransportType)
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &transport) == noErr ? transport : nil
    }

    func hasWritableMute(_ d: MicDeviceInfo) -> Bool {
        isSettable(d.handle, address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeInput))
    }

    func mute(_ d: MicDeviceInfo) throws -> Bool {
        var addr = address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeInput)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        try check(AudioObjectGetPropertyData(d.handle, &addr, 0, nil, &size, &value))
        return value != 0
    }

    func setMute(_ d: MicDeviceInfo, _ muted: Bool) throws {
        var addr = address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeInput)
        var value: UInt32 = muted ? 1 : 0
        try check(AudioObjectSetPropertyData(d.handle, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value))
    }

    func writableVolumeChannels(_ d: MicDeviceInfo) -> [UInt32] {
        let channelCount = inputChannelCount(d.handle)
        return (0...UInt32(channelCount)).filter {
            isSettable(d.handle, address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput, element: $0))
        }
    }

    func volume(_ d: MicDeviceInfo, channel: UInt32) throws -> Float {
        var addr = address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput, element: channel)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        try check(AudioObjectGetPropertyData(d.handle, &addr, 0, nil, &size, &value))
        return value
    }

    func setVolume(_ d: MicDeviceInfo, channel: UInt32, _ value: Float) throws {
        var addr = address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput, element: channel)
        var v = Float32(max(0, min(1, value)))
        try check(AudioObjectSetPropertyData(d.handle, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v))
    }

    func probeDetails(_ d: MicDeviceInfo) -> [String: LogValue] {
        func support(_ element: AudioObjectPropertyElement) -> String {
            let a = address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeInput, element: element)
            var addr = a
            return isSettable(d.handle, a) ? "writable" : AudioObjectHasProperty(d.handle, &addr) ? "read_only" : "none"
        }
        return ["built_in": .bool(transportType(d.handle) == kAudioDeviceTransportTypeBuiltIn),
                "mute_control": .string(support(kAudioObjectPropertyElementMain)),
                "channel_1_mute_control": .string(support(1)),
                "volume_channels": .string(writableVolumeChannels(d).map(String.init).joined(separator: ","))]
    }

    // MARK: helpers

    private struct OSStatusError: Error { let status: OSStatus }

    private func check(_ status: OSStatus) throws {
        if status != noErr { throw OSStatusError(status: status) }
    }

    private func isSettable(_ id: AudioObjectID, _ a: AudioObjectPropertyAddress) -> Bool {
        var addr = a
        guard AudioObjectHasProperty(id, &addr) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(id, &addr, &settable) == noErr && settable.boolValue
    }

    private func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    private func inputChannelCount(_ id: AudioObjectID) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

/// Called by CoreAudio on one of its own threads. A plain C function rather than a listener *block*:
/// Swift wraps a block anew on every call, so CoreAudio never recognises the one to remove and old
/// listeners pile up.
private func microphonePropertyChanged(_ object: AudioObjectID, _: UInt32, _: UnsafePointer<AudioObjectPropertyAddress>,
                                       _: UnsafeMutableRawPointer?) -> OSStatus {
    DispatchQueue.main.async { MainActor.assumeIsolated { MicrophoneObserver.current?.propertyChanged(on: object) } }
    return noErr
}

/// Watches the list of devices, the default input, and the chosen microphones' mute/volume properties;
/// calls `onChange` on the main actor.
/// The app has one observer; `current` lets the C callback reach it without holding a raw pointer.
@MainActor
final class MicrophoneObserver {
    fileprivate static weak var current: MicrophoneObserver?
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private let backend = CoreAudioMicrophoneBackend()
    private let targets: () -> [MicDeviceInfo]
    private let onChange: (_ devicesChanged: Bool) -> Void
    private var observed: [AudioObjectID: [AudioObjectPropertyAddress]] = [:]

    init(targets: @escaping () -> [MicDeviceInfo], onChange: @escaping (_ devicesChanged: Bool) -> Void) {
        self.targets = targets
        self.onChange = onChange
    }

    func start() {
        Self.current = self
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDevices] {
            var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListener(Self.system, &addr, microphonePropertyChanged, nil)
        }
        observeTargets()
    }

    fileprivate func propertyChanged(on object: AudioObjectID) {
        if object == Self.system {
            observeTargets()
            onChange(true)
        } else if observed[object] != nil {
            onChange(false)
        }
    }

    /// Call after the choice of microphone changes.
    func observeTargets() {
        let devices = targets()
        for (id, addresses) in observed where !devices.contains(where: { $0.handle == id }) {
            for var addr in addresses { AudioObjectRemovePropertyListener(id, &addr, microphonePropertyChanged, nil) }
            observed[id] = nil
        }
        for device in devices where observed[device.handle] == nil { observed[device.handle] = listen(to: device) }
    }

    private func listen(to device: MicDeviceInfo) -> [AudioObjectPropertyAddress] {
        // Some microphones only have per-channel volumes, so watch every channel DeckMini controls.
        let main = kAudioObjectPropertyElementMain
        let watched = [(kAudioDevicePropertyMute, main), (kAudioDevicePropertyVolumeScalar, main)]
            + backend.writableVolumeChannels(device).filter { $0 != main }.map { (kAudioDevicePropertyVolumeScalar, $0) }
        var added: [AudioObjectPropertyAddress] = []
        for (selector, element) in watched {
            var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeInput, mElement: element)
            guard AudioObjectHasProperty(device.handle, &addr),
                  AudioObjectAddPropertyListener(device.handle, &addr, microphonePropertyChanged, nil) == noErr else { continue }
            added.append(addr)
        }
        return added
    }
}
