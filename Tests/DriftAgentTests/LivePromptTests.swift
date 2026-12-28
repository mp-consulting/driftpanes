import ApplicationServices
import DriftCore
import Foundation
import Testing
@testable import DriftAgent

/// Shows real prompts of macOS for a moment, for a keychain made for this and deleted again. Needs Accessibility for the terminal, and nobody
/// typing meanwhile: `DRIFTPANES_PROMPTS=1 swift test --filter LivePromptTests`.
@Suite(.serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["DRIFTPANES_PROMPTS"] == "1" && AXIsProcessTrusted() && SystemPrompts.pid == nil))
struct LivePromptTests {
    @discardableResult private func security(_ arguments: String...) throws -> Process {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/security")
        process.arguments = arguments
        (process.standardOutput, process.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
        try process.run()
        return process
    }

    @Test(arguments: ["Allow", "Always Allow"]) func opensAKeychainItem(with title: String) async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "driftpanes-\(UUID().uuidString).keychain-db").path
        try security("create-keychain", "-p", "made up", path).waitUntilExit()
        defer { try? security("delete-keychain", path).waitUntilExit() }
        try security("add-generic-password", "-a", "test", "-s", "Driftpanes test", "-w", "nothing", "-T", "", path).waitUntilExit()
        let reader = try security("find-generic-password", "-w", "-s", "Driftpanes test", path)
        defer { reader.terminate() }

        // It must be ours, and nobody else's.
        func ask() async -> (pid_t, SystemPrompt)? {
            for _ in 0..<50 {
                if let pid = SystemPrompts.pid {
                    let prompt = SystemPrompt(id: 1, elements: await SystemPrompts.read(pid: pid))
                    if prompt.texts.first?.contains("Driftpanes test") == true, prompt.isReadable { return (pid, prompt) }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return nil
        }
        let (pid, prompt) = try #require(await ask())
        #expect(prompt.buttons.count == 3)
        let button = try #require(prompt.buttons.firstIndex(of: title))
        // Without the password it stays, as it did when only the default button took one.
        #expect(await !SystemPrompts.answer(pid: pid, prompt: prompt, values: [], button: button))
        #expect(reader.isRunning)
        #expect(await SystemPrompts.answer(pid: pid, prompt: prompt, values: ["made up"], button: button))
        for _ in 0..<50 where reader.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        #expect(!reader.isRunning)
        if !reader.isRunning { #expect(reader.terminationStatus == 0) }
    }
}
