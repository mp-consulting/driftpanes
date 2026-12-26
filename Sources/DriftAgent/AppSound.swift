import CoreAudio
import DriftCore
import Foundation
import os

/// Takes over what certain apps play: it's sent to the client and silent on this Mac. Other apps are never heard.
///
/// ScreenCaptureKit can't do this. In a login session that isn't on the physical screen it only delivers silence, and
/// choosing apps makes macOS replace their windows' red, yellow and green buttons. Screen Recording covers Core Audio taps too.
@available(macOS 14.2, *)
final class AppSound {
    /// How many pieces of sound came in, and what became of them. Says in the log where missing sound got lost.
    struct Counts: Sendable, Equatable { var sent = 0, silent = 0, late = 0 }
    private let counts = OSAllocatedUnfairLock(initialState: Counts())
    private var seen = Counts()

    struct Failure: Error { var step: String, status: OSStatus }

    private(set) var processes: Set<AudioObjectID>
    private let description: CATapDescription
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var callback: AudioDeviceIOProcID?
    private let sampleRate: Double

    init(_ processes: Set<AudioObjectID>, peer: PeerConnection) throws {
        self.processes = processes
        description = CATapDescription(stereoMixdownOfProcesses: Array(processes))
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        var tap = AudioObjectID(kAudioObjectUnknown), device = AudioObjectID(kAudioObjectUnknown)
        try Self.check("tap", AudioHardwareCreateProcessTap(description, &tap))
        let status = AudioHardwareCreateAggregateDevice(Self.device(for: description) as CFDictionary, &device)
        self.tap = tap
        self.device = device
        sampleRate = AudioObject.value(device, kAudioDevicePropertyNominalSampleRate, 0.0)
        do {
            try Self.check("device", status)
            guard sampleRate > 0, let encoder = SoundEncoder(sampleRate: sampleRate) else { throw Failure(step: "encoder", status: 0) }
            try Self.check("callback", AudioDeviceCreateIOProcIDWithBlock(&callback, device, DispatchQueue(label: "driftpane.sound", qos: .userInteractive),
                                                                         Self.sender(to: peer, encoder: encoder, counts: counts)))
            try Self.check("start", AudioDeviceStart(device, callback))
        } catch {
            stop()
            throw error
        }
    }

    /// The settings of the device that a tap is heard through. `SoundTest` uses the same.
    static func device(for tap: CATapDescription) -> [String: Any] {
        [
            kAudioAggregateDeviceNameKey: "Driftpanes", kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tap.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
    }

    /// Made outside the main actor, because Core Audio calls it on its own queue.
    private nonisolated static func sender(to peer: PeerConnection, encoder: SoundEncoder, counts: OSAllocatedUnfairLock<Counts>) -> AudioDeviceIOBlock {
        { _, input, _, _, _ in
            guard input.pointee.mNumberBuffers > 0 else { return }
            guard peer.takesSound else { return counts.withLock { $0.late += 1 } }
            // One buffer with both channels: what a stereo mixdown is.
            if let sounds = encoder.encode(UnsafeBufferPointer<Float>(input.pointee.mBuffers)) {
                for sound in sounds { peer.send(.sound(sound)) }
                counts.withLock { $0.sent += 1 }
            } else {
                counts.withLock { $0.silent += 1 }
            }
        }
    }

    /// Whether the speakers changed to another rate. Then it takes a new one of these.
    var isOutdated: Bool { AudioObject.value(device, kAudioDevicePropertyNominalSampleRate, 0.0) != sampleRate }

    /// What came in since the last time, or `nil` while more keeps coming. Silence may go on for hours.
    func finishedCounts() -> Counts? {
        let now = counts.withLock { $0 }
        defer { seen = now }
        guard now.sent == seen.sent, now.late == seen.late, now.sent + now.late > 0 else { return nil }
        counts.withLock { $0 = Counts() }
        return now
    }

    func update(_ processes: Set<AudioObjectID>) throws {
        description.processes = Array(processes)
        var address = AudioObject.address(kAudioTapPropertyDescription)
        var value = description
        try Self.check("update", withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(tap, &address, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0)
        })
        self.processes = processes
    }

    func stop() {
        Self.destroy(tap: tap, device: device, callback: callback)
        callback = nil
        device = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
    }

    static func destroy(tap: AudioObjectID, device: AudioObjectID, callback: AudioDeviceIOProcID?) {
        if let callback {
            AudioDeviceStop(device, callback)
            AudioDeviceDestroyIOProcID(device, callback)
        }
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
    }

    private static func check(_ step: String, _ status: OSStatus) throws {
        guard status == noErr else { throw Failure(step: step, status: status) }
    }
}

/// Core Audio's objects.
enum AudioObject {
    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    /// Plain numbers only.
    static func value<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ fallback: T) -> T {
        var address = address(selector), value = fallback, size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : fallback
    }

    static func devices() -> [AudioDevice] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return [] }
        return devices.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).map { device in
            AudioDevice(id: device, name: text(device, kAudioObjectPropertyName) ?? "", isVirtual: value(device, kAudioDevicePropertyTransportType, UInt32(0)) == kAudioDeviceTransportTypeVirtual,
                        hasInput: hasStreams(device, kAudioObjectPropertyScopeInput), hasOutput: hasStreams(device, kAudioObjectPropertyScopeOutput))
        }
    }

    static func text(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector), text: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &text) == noErr else { return nil }
        return text?.takeRetainedValue() as String?
    }

    @available(macOS 14.2, *)
    static func isPlaying(_ process: AudioObjectID) -> Bool { value(process, kAudioProcessPropertyIsRunningOutput, UInt32(0)) != 0 }

    private static func hasStreams(_ device: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope, mElement: kAudioObjectPropertyElementMain), size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    /// The processes that play sound for these apps. Browsers and many others leave that to a helper.
    @available(macOS 14.2, *)
    static func processes(of apps: Set<pid_t>) -> Set<AudioObjectID> {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return Set(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).filter { object in
            let pid = value(object, kAudioProcessPropertyPID, pid_t(-1))
            // Never this app itself: it plays the client's microphone, which would go back there.
            return pid > 0 && pid != getpid() && (apps.contains(pid) || responsible(pid).map(apps.contains) == true)
        })
    }

    /// The app macOS holds responsible for a process, such as for permissions. Not public, but there is no other way to
    /// tell whose page a WebKit process plays.
    private static let responsibility: (@convention(c) (pid_t) -> pid_t)? =
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid").map {
            unsafeBitCast($0, to: (@convention(c) (pid_t) -> pid_t).self)
        }

    private static func responsible(_ pid: pid_t) -> pid_t? { responsibility?(pid) }
}
