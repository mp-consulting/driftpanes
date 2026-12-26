import AppKit
import CoreAudio
import DriftCore
import os

/// Finds out which ways of tapping sound work in this login session, with a quiet tone of its own and with the apps that play right now.
/// Run with `--args -soundTest <report file>`. With `-soundTestSeconds <n>` it only listens to the apps, that long. The report has levels only, never sound.
@available(macOS 14.2, *)
final class SoundTest: NSObject, NSApplicationDelegate {
    /// How many times Core Audio called, and the loudest sample.
    private struct Heard { var calls = 0, peak: Float = 0 }

    private let report: URL
    private var lines: [String] = []

    init(report: URL) { self.report = report }

    static func run(report: URL) {
        let test = SoundTest(report: report)
        let app = NSApplication.shared
        app.delegate = test
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(test) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            let seconds = UserDefaults.standard.integer(forKey: "soundTestSeconds")
            if seconds > 0 { await watch(for: .seconds(seconds)) } else { await run() }
            save()
            NSApp.terminate(nil)
        }
    }

    private func save() { try? lines.joined(separator: "\n").appending("\n").write(to: report, atomically: true, encoding: .utf8) }

    /// Each app that has its sound on, again and again.
    private func watch(for time: Duration) async {
        let end = ContinuousClock.now + time
        while ContinuousClock.now < end {
            let start = Date.now.formatted(date: .omitted, time: .standard)
            await withTaskGroup(of: Void.self) { group in
                for app in NSWorkspace.shared.runningApplications {
                    let processes = AudioObject.processes(of: [app.processIdentifier]).filter { AudioObject.isPlaying($0) }
                    guard !processes.isEmpty else { continue }
                    group.addTask { await self.listen(to: processes, "\(start) \(app.bundleIdentifier ?? "unknown")") }
                }
                group.addTask { try? await Task.sleep(for: .seconds(1)) }
            }
            save()
        }
    }

    private func run() async {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        lines.append("on physical screen: \(session["kCGSSessionOnConsoleKey"] ?? "unknown")")
        let tone = FileManager.default.temporaryDirectory.appending(path: "driftpanes-tone-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tone) }
        let player = Process()
        player.executableURL = URL(filePath: "/usr/bin/afplay")
        player.arguments = [tone.path]
        do {
            try Self.tone(seconds: 40).write(to: tone)
            try player.run()
        } catch { return lines.append("couldn't play: \(error)") }
        defer { player.terminate() }
        try? await Task.sleep(for: .seconds(1.5))
        let own = AudioObject.processes(of: [player.processIdentifier])
        lines.append("tone: \(own.count) process, playing \(own.map { AudioObject.isPlaying($0) })")
        for usesSpeakers in [false, true] {
            for mutes in [true, false] {
                await listen(to: own, "tone, \(mutes ? "muted" : "not muted"), \(usesSpeakers ? "with" : "without") the speakers", mutes: mutes, usesSpeakers: usesSpeakers)
            }
        }
        let apps = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        let playing = AudioObject.processes(of: apps).subtracting(own).filter { AudioObject.isPlaying($0) }
        // All at once, or the tone would end before the last check.
        await withTaskGroup(of: Void.self) { group in
            for process in playing {
                let app = NSRunningApplication(processIdentifier: AudioObject.value(process, kAudioProcessPropertyPID, pid_t(-1)))?.bundleIdentifier ?? "a helper"
                group.addTask { await self.listen(to: [process], app) }
            }
        }
        await listen(to: own.union(AudioObject.processes(of: apps)), "tone and all apps, as for a whole screen", mutes: true)
    }

    private func listen(to processes: Set<AudioObjectID>, _ name: String, mutes: Bool = false, usesSpeakers: Bool = false) async {
        let description = CATapDescription(stereoMixdownOfProcesses: Array(processes))
        description.isPrivate = true
        description.muteBehavior = mutes ? .mutedWhenTapped : .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown), device = AudioObjectID(kAudioObjectUnknown), callback: AudioDeviceIOProcID?
        let heard = OSAllocatedUnfairLock(initialState: Heard())
        var status = [AudioHardwareCreateProcessTap(description, &tap)]
        var settings = AppSound.device(for: description)
        if usesSpeakers, let speakers = Self.speakers {
            settings[kAudioAggregateDeviceMainSubDeviceKey] = speakers
            settings[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: speakers]]
        }
        status.append(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &device))
        status.append(AudioDeviceCreateIOProcIDWithBlock(&callback, device, DispatchQueue(label: "driftpane.soundtest"), Self.meter(heard)))
        status.append(AudioDeviceStart(device, callback))
        try? await Task.sleep(for: .seconds(3))
        AppSound.destroy(tap: tap, device: device, callback: callback)
        let result = heard.withLock { $0 }
        lines.append("\(name): \(result.calls) calls, peak \(result.peak), status \(status)")
    }

    private nonisolated static func meter(_ heard: OSAllocatedUnfairLock<Heard>) -> AudioDeviceIOBlock {
        { _, input, _, _, _ in
            var peak: Float = 0
            for buffer in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)) {
                for sample in UnsafeBufferPointer<Float>(buffer) { peak = max(peak, abs(sample)) }
            }
            heard.withLock { [peak] in
                $0.calls += 1
                $0.peak = max($0.peak, peak)
            }
        }
    }

    private static var speakers: String? {
        let device = AudioObject.value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(kAudioObjectUnknown))
        return AudioObject.text(device, kAudioDevicePropertyDeviceUID)
    }

    /// 440 Hz, so quiet that nobody next to that Mac minds.
    private static func tone(seconds: Int) -> Data {
        let rate = 48_000, bytes = UInt32(rate * seconds * 2)
        var data = Data()
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: "RIFF".utf8); add(36 + bytes); data.append(contentsOf: "WAVEfmt ".utf8)
        add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(rate)); add(UInt32(rate * 2)); add(UInt16(2)); add(UInt16(16))
        data.append(contentsOf: "data".utf8); add(bytes)
        for frame in 0..<rate * seconds { add(Int16(150 * sin(Double(frame) * 2 * .pi * 440 / Double(rate)))) }
        return data
    }
}
