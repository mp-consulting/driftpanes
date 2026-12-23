import DriftCore
import os

protocol MicrophonePlaying: AnyObject {
    /// False if it can't.
    func play(_ sound: Sound) -> Bool
    func stop()
}
extension SoundPlayer: MicrophonePlaying {}

/// Plays the client's microphone into a virtual device the user has installed here, such as BlackHole, so apps can record from it.
/// Whatever comes while it's off is ignored. It never plays into the speakers.
final class ClientMicrophone {
    private let peer: PeerConnection
    private let system: AgentSystem
    private let note: (ActivityEvent.Kind, String) -> Void
    private let log = Logger(subsystem: "com.mpconsulting.DriftpaneAgent", category: "session")
    private var playing: (device: AudioDevice, player: any MicrophonePlaying)?
    private var nextCheck = ContinuousClock.now

    init(peer: PeerConnection, system: AgentSystem, note: @escaping (ActivityEvent.Kind, String) -> Void) {
        self.peer = peer
        self.system = system
        self.note = note
    }

    /// Always answers.
    func turnOn() {
        if let playing { return peer.send(.microphoneState(.playing(device: playing.device.name))) }
        guard let device = AudioDevice.loopback(in: system.audioDevices()) else { return peer.send(.microphoneState(.noDevice)) }
        playing = (device, system.makeMicrophonePlayer(device))
        note(.connection, "Microphone on")
        peer.send(.microphoneState(.playing(device: device.name)))
    }

    func turnOff() {
        guard let playing else { return }
        playing.player.stop()
        self.playing = nil
        note(.connection, "Microphone off")
    }

    func play(_ sound: Sound) {
        guard let playing, !playing.player.play(sound) else { return }
        // It may only just have gone.
        end(isThere(playing.device) ? .failed : .deviceGone)
    }

    /// Called often, looks twice a second.
    func follow() {
        guard let playing, ContinuousClock.now >= nextCheck else { return }
        nextCheck = .now + .milliseconds(500)
        if !isThere(playing.device) { end(.deviceGone) }
    }

    private func isThere(_ device: AudioDevice) -> Bool { system.audioDevices().contains { $0.id == device.id } }

    private func end(_ state: MicrophoneState) {
        log.notice("The microphone ended: \(String(describing: state), privacy: .public)")
        turnOff()
        peer.send(.microphoneState(state))
    }
}
