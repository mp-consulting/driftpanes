import CoreAudio
import DriftCore
import Foundation

/// Takes over what certain apps play: it's sent to the client and silent on this Mac. Other apps are never heard.
///
/// ScreenCaptureKit can't do this. In a login session that isn't on the physical screen it only delivers silence, and
/// choosing apps makes macOS replace their windows' red, yellow and green buttons. Screen Recording covers Core Audio taps too.
@available(macOS 14.2, *)
final class AppSound {
    /// Above this much unsent data the link is behind. Sound that arrives late is worse than a gap.
    private nonisolated static let backlogLimit = 256 * 1024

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
        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Driftpane", kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        let status = AudioHardwareCreateAggregateDevice(settings as CFDictionary, &device)
        self.tap = tap
        self.device = device
        sampleRate = AudioObject.value(device, kAudioDevicePropertyNominalSampleRate, 0.0)
        do {
            try Self.check("device", status)
            let rate = UInt32(sampleRate)
            guard rate > 0 else { throw Failure(step: "sample rate", status: 0) }
            try Self.check("callback", AudioDeviceCreateIOProcIDWithBlock(&callback, device, DispatchQueue(label: "driftpane.sound", qos: .userInteractive),
                                                                         Self.sender(to: peer, sampleRate: rate)))
            try Self.check("start", AudioDeviceStart(device, callback))
        } catch {
            stop()
            throw error
        }
    }

    /// Made outside the main actor, because Core Audio calls it on its own queue.
    private nonisolated static func sender(to peer: PeerConnection, sampleRate: UInt32) -> AudioDeviceIOBlock {
        { _, input, _, _, _ in
            guard peer.unsentBytes < backlogLimit, input.pointee.mNumberBuffers > 0 else { return }
            // One buffer with both channels: what a stereo mixdown is.
            if let samples = Sound.packed(UnsafeBufferPointer<Float>(input.pointee.mBuffers)) {
                peer.send(.sound(Sound(sampleRate: sampleRate, samples: samples)))
            }
        }
    }

    /// Whether the speakers changed to another rate. Then it takes a new one of these.
    var isOutdated: Bool { AudioObject.value(device, kAudioDevicePropertyNominalSampleRate, 0.0) != sampleRate }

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
        if let callback {
            AudioDeviceStop(device, callback)
            AudioDeviceDestroyIOProcID(device, callback)
        }
        callback = nil
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        device = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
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
            return pid > 0 && (apps.contains(pid) || responsible(pid).map(apps.contains) == true)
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
