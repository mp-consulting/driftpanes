import AVFoundation
import DriftCore
import Observation
import os

/// What the microphone needs of this Mac. Tests replace it, because they can't record or ask for permission.
struct MicrophoneSystem {
    typealias Take = @Sendable (UnsafeBufferPointer<Float>) -> Void

    /// Asks the first time.
    var isAllowed: () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) }
    /// Records mono at `Microphone.sampleRate` until the result is called. `nil` without a microphone. `onEnd` when it goes away.
    var record: (_ take: @escaping Take, _ onEnd: @escaping () -> Void) -> (() -> Void)? = { take, onEnd in
        MicrophoneCapture(take: take, onEnd: onEnd).map { capture in { capture.stop() } }
    }
}

enum MicrophoneProblem: Equatable {
    case notAllowed, noMicrophone, microphoneGone, agentIsOlder, locked, stalled
    /// While it was on.
    case lockedMeanwhile, interrupted
    case there(MicrophoneState)

    func explanation(for mac: String) -> String {
        switch self {
        case .notAllowed: "Driftpanes may not use the microphone. Allow it in System Settings → Privacy & Security → Microphone, then turn it on again."
        case .noMicrophone: "This Mac has no microphone."
        case .microphoneGone: "The microphone was disconnected, so it's off for \(mac). Turn it on again to use another one."
        case .agentIsOlder: "The agent on \(mac) is too old for the microphone. Update it first."
        case .locked: "\(mac) is locked. Unlock it before you turn on the microphone."
        case .stalled: "\(mac) doesn't answer at the moment. Turn on the microphone once it does."
        case .lockedMeanwhile: "\(mac) was locked, so the microphone is off. Unlock it, then turn the microphone on again."
        case .interrupted: "\(mac) stopped answering, so the microphone is off. Turn it on again once \(mac) answers."
        case .there(.noDevice):
            """
            Apps on \(mac) can only record from an audio device, so it needs a virtual one. Install BlackHole on that Mac, from its site \
            existential.audio/blackhole or with Homebrew: brew install blackhole-2ch

            Then turn on Microphone again, and choose BlackHole as the microphone in the app there.
            """
        case .there(.deviceGone): "The audio device on \(mac) that apps record from is gone, so the microphone is off."
        case .there: "\(mac) couldn't play the microphone into its virtual audio device, so it's off."
        }
    }
}

/// This Mac's microphone for apps on the other one. Off for every new connection.
@Observable
final class Microphone {
    enum State { case off, asking, waiting, on }

    nonisolated static let sampleRate = 48_000.0
    /// Plenty for a voice.
    private static let bitRate = 64_000

    private(set) var state = State.off
    /// What apps there record from.
    private(set) var device: String?
    var isOn: Bool { state == .on }

    @ObservationIgnored var system = MicrophoneSystem()
    @ObservationIgnored var peer: () -> PeerConnection? = { nil }
    @ObservationIgnored var note: (String) -> Void = { _ in }
    @ObservationIgnored var onProblem: (MicrophoneProblem) -> Void = { _ in }
    @ObservationIgnored private var stopRecording: (() -> Void)?
    /// Cleared before recording stops, so nothing follows that was already on its way.
    @ObservationIgnored private var isSending: OSAllocatedUnfairLock<Bool>?
    /// Tells the answer to an old question apart.
    @ObservationIgnored private var run = 0

    /// Records only once the other Mac has something to play it into.
    func turnOn() {
        guard state == .off else { return }
        run += 1
        state = .asking
        Task { [run] in
            let isAllowed = await system.isAllowed()
            guard run == self.run, state == .asking else { return }
            guard isAllowed else { return fail(.notAllowed) }
            state = .waiting
            peer()?.send(.microphone(true))
        }
    }

    func turnOff() {
        guard state != .off else { return }
        isSending?.withLock { $0 = false }
        isSending = nil
        stopRecording?()
        stopRecording = nil
        if state != .asking { peer()?.send(.microphone(false)) }
        if isOn { note("Microphone off") }
        (state, device) = (.off, nil)
    }

    /// Someone may be talking, so they have to hear of it. Returns whether there was anything to turn off.
    @discardableResult
    func cut(_ problem: MicrophoneProblem) -> Bool {
        guard state != .off else { return false }
        fail(problem)
        return true
    }

    func fail(_ problem: MicrophoneProblem) {
        turnOff()
        onProblem(problem)
    }

    func answered(_ answer: MicrophoneState) {
        guard state == .waiting || state == .on else { return }
        guard case .playing(let device) = answer else { return fail(.there(answer)) }
        guard state == .waiting, let peer = peer(), let encoder = SoundEncoder(sampleRate: Self.sampleRate, channels: 1, bitRate: Self.bitRate) else { return }
        let isSending = OSAllocatedUnfairLock(initialState: true)
        guard let stop = system.record(Self.sender(to: peer, encoder: encoder, while: isSending), { [weak self] in self?.fail(.microphoneGone) }) else {
            return fail(.noMicrophone)
        }
        (self.isSending, stopRecording) = (isSending, stop)
        (state, self.device) = (.on, device)
        note("Microphone on")
    }

    /// Made outside the main actor, because sound arrives on a queue of its own. What can't go now is left out.
    private nonisolated static func sender(to peer: PeerConnection, encoder: SoundEncoder, while isSending: OSAllocatedUnfairLock<Bool>) -> MicrophoneSystem.Take {
        { samples in
            guard isSending.withLock({ $0 }), peer.takesMicrophone else { return }
            for sound in encoder.encode(samples) ?? [] { peer.send(.sound(sound)) }
        }
    }
}

extension ClientModel {
    /// Never saved: the user turns it on each time.
    var usesMicrophone: Bool {
        get { microphone.state != .off }
        set {
            guard newValue != usesMicrophone else { return }
            guard newValue else { return microphone.turnOff() }
            if (status?.version ?? 0) < 18 { return microphone.fail(.agentIsOlder) }
            if lock != nil { return microphone.fail(.locked) }
            if isStalled { return microphone.fail(.stalled) }
            onMicrophone?()
            microphone.turnOn()
        }
    }
}
