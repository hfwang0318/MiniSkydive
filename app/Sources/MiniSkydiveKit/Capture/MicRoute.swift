import CoreAudio
import Foundation

struct MicDevice: Equatable {
    let id: AudioDeviceID
    let uid: String
    let transport: UInt32
    let alive: Bool
    let channels: Int
    let rate: Double
    var clockDomain: UInt32 = 0

    var usable: Bool {
        id != kAudioObjectUnknown && !uid.isEmpty && alive && channels > 0 && rate.isFinite && rate > 0
    }
}

struct RouteKey: Equatable {
    let input: MicDevice
    let output: MicDevice?

    enum Backend { case voiceIO, captureSession, waiting }

    func backend(echoCancellation: Bool, failedVoiceRoute: RouteKey?) -> Backend {
        guard input.usable else { return .waiting }
        guard echoCancellation, self != failedVoiceRoute, let output, output.usable,
              input.transport == kAudioDeviceTransportTypeBuiltIn,
              output.transport == kAudioDeviceTransportTypeBuiltIn,
              input.rate == output.rate else { return .captureSession }
        return .voiceIO
    }
}

private let systemAudio = AudioObjectID(kAudioObjectSystemObject)
private let globalScope = kAudioObjectPropertyScopeGlobal

private func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = globalScope)
    -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

enum MicTopology {
    private static func property<T: Numeric>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> T {
        var key = address(selector)
        var result: T = 0
        let size = UInt32(MemoryLayout<T>.size)
        var count = size
        let status = withUnsafeMutableBytes(of: &result) { bytes in
            AudioObjectGetPropertyData(id, &key, 0, nil, &count, bytes.baseAddress!)
        }
        return status == noErr && count == size ? result : 0
    }

    private static func uid(_ id: AudioDeviceID) -> String {
        var key = address(kAudioDevicePropertyDeviceUID)
        var raw: Unmanaged<CFString>?
        let size = UInt32(MemoryLayout.size(ofValue: raw))
        var count = size
        guard AudioObjectGetPropertyData(id, &key, 0, nil, &count, &raw) == noErr,
              let raw else { return "" }
        let value = raw.takeRetainedValue() as String
        return count == size ? value : ""
    }

    private static func channels(_ id: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Int {
        var key = address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &key, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioBufferList>.size else { return 0 }
        let bytes = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { bytes.deallocate() }
        var count = size
        guard AudioObjectGetPropertyData(id, &key, 0, nil, &count, bytes) == noErr,
              count <= size, count >= MemoryLayout<AudioBufferList>.size else { return 0 }
        let list = bytes.assumingMemoryBound(to: AudioBufferList.self)
        let available = 1 + (Int(count) - MemoryLayout<AudioBufferList>.size) / MemoryLayout<AudioBuffer>.stride
        guard list.pointee.mNumberBuffers <= available else { return 0 }
        return UnsafeMutableAudioBufferListPointer(list).reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func device(_ id: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> MicDevice? {
        guard id != kAudioObjectUnknown else { return nil }
        let rate: Double = property(id, kAudioDevicePropertyNominalSampleRate)
        let alive: UInt32 = property(id, kAudioDevicePropertyDeviceIsAlive)
        return MicDevice(id: id, uid: uid(id), transport: property(id, kAudioDevicePropertyTransportType),
                         alive: alive != 0, channels: channels(id, scope), rate: rate.isFinite ? rate : 0,
                         clockDomain: property(id, kAudioDevicePropertyClockDomain))
    }

    static func snapshot() -> RouteKey? {
        let input: AudioDeviceID = property(systemAudio, kAudioHardwarePropertyDefaultInputDevice)
        let output: AudioDeviceID = property(systemAudio, kAudioHardwarePropertyDefaultOutputDevice)
        guard let mic = device(input, kAudioDevicePropertyScopeInput) else { return nil }
        let playback = device(output, kAudioDevicePropertyScopeOutput)
        guard input == property(systemAudio, kAudioHardwarePropertyDefaultInputDevice),
              output == property(systemAudio, kAudioHardwarePropertyDefaultOutputDevice) else { return nil }
        return RouteKey(input: mic, output: playback)
    }
}

/// CoreAudio requires the same queue and ObjC block pointer on removal.
struct MicListener {
    let id: AudioObjectID
    var key: AudioObjectPropertyAddress
    let queue: DispatchQueue
    let block: @convention(block) (UInt32, UnsafePointer<AudioObjectPropertyAddress>) -> Void

    static func install(route: RouteKey?, queue: DispatchQueue, changed: @escaping () -> Void) -> [Self] {
        var listeners: [Self] = []
        func add(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                 _ scope: AudioObjectPropertyScope = globalScope) {
            var item = Self(id: id, key: address(selector, scope), queue: queue, block: { _, _ in changed() })
            let status = AudioObjectAddPropertyListenerBlock(id, &item.key, queue, item.block)
            if status == noErr {
                listeners.append(item)
            } else {
                NSLog("MiniSkydive: audio listener registration failed (%d)", status)
            }
        }
        add(systemAudio, kAudioHardwarePropertyDefaultInputDevice)
        add(systemAudio, kAudioHardwarePropertyDefaultOutputDevice)
        if let route {
            var devices: Set<AudioDeviceID> = [route.input.id]
            add(route.input.id, kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput)
            if let output = route.output {
                devices.insert(output.id)
                add(output.id, kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeOutput)
            }
            for id in devices {
                add(id, kAudioDevicePropertyDeviceIsAlive)
                add(id, kAudioDevicePropertyNominalSampleRate)
            }
        }
        return listeners
    }

    mutating func remove() {
        let status = AudioObjectRemovePropertyListenerBlock(id, &key, queue, block)
        if status != noErr { NSLog("MiniSkydive: audio listener removal failed (%d)", status) }
    }
}
