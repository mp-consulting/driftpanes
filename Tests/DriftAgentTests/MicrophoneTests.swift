import DriftCore
import Foundation
import Testing
@testable import DriftAgent

/// Writes down what apps could have recorded.
final class FakeMicrophonePlayer: MicrophonePlaying {
    var device: String?
    var played: [Sound] = []
    var canPlay = true
    var stops = 0

    func play(_ sound: Sound) -> Bool {
        if canPlay { played.append(sound) }
        return canPlay
    }
    func stop() { stops += 1 }
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct MicrophoneTests {
    private let mac = FakeMac()
    private let blackHole = AudioDevice(id: 40, name: "BlackHole 2ch", isVirtual: true, hasInput: true, hasOutput: true)

    private func sound(_ number: UInt8) -> Sound { Sound(sampleRate: 48_000, packet: Data([number])) }

    private func received(_ state: MicrophoneState) -> Int { mac.received.count { $0 == .microphoneState(state) } }

    private func turnOn() async throws {
        mac.audioDevices = [blackHole]
        mac.peer?.send(.microphone(true))
        try await eventually { received(.playing(device: "BlackHole 2ch")) == 1 }
    }

    @Test func playsOnlyWhileItIsOn() async throws {
        defer { mac.stop() }
        try await mac.connect()
        mac.peer?.send(.sound(sound(1)))
        try await turnOn()
        #expect(mac.microphone.played.isEmpty && mac.microphone.device == "BlackHole 2ch")
        mac.peer?.send(.sound(sound(2)))
        try await eventually { mac.microphone.played == [sound(2)] }
        mac.peer?.send(.microphone(false))
        mac.peer?.send(.sound(sound(3)))
        try await eventually { mac.microphone.stops == 1 }
        // Its answer comes after the sound.
        mac.peer?.send(.microphone(true))
        try await eventually { received(.playing(device: "BlackHole 2ch")) == 2 }
        #expect(mac.microphone.played == [sound(2)])
    }

    @Test func saysThatThereIsNoDevice() async throws {
        defer { mac.stop() }
        try await mac.connect()
        mac.audioDevices = [AudioDevice(id: 1, name: "MacBook Pro Speakers", isVirtual: false, hasInput: false, hasOutput: true)]
        mac.peer?.send(.microphone(true))
        try await eventually { received(.noDevice) == 1 }
        #expect(mac.microphone.device == nil)
    }

    @Test func endsWithTheDevice() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await turnOn()
        mac.audioDevices = []
        try await eventually { received(.deviceGone) == 1 }
        #expect(mac.microphone.stops == 1)
    }

    @Test func saysWhenItCannotPlay() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await turnOn()
        mac.microphone.canPlay = false
        mac.peer?.send(.sound(sound(1)))
        try await eventually { received(.failed) == 1 }
        #expect(mac.microphone.stops == 1)
    }

    @Test func endsWithTheSessionAndWhenLocked() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await turnOn()
        mac.state.isLocked = true
        try await eventually { mac.microphone.stops == 1 }
        mac.state.isLocked = false
        // The next client has to turn it on again.
        try await mac.connect()
        try await turnOn()
        try await mac.connect()
        #expect(mac.microphone.stops == 2)
        mac.peer?.send(.sound(sound(1)))
        mac.audioDevices = []
        mac.peer?.send(.microphone(true))
        try await eventually { received(.noDevice) == 1 }
        #expect(mac.microphone.played.isEmpty)
    }
}
