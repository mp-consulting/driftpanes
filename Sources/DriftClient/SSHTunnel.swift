import Darwin
import DriftCore
import Foundation

/// Reaches the agent through `/usr/bin/ssh`, so the user's own keys, config and known hosts apply.
final class SSHTunnel {
    nonisolated struct Failure: LocalizedError {
        var errorDescription: String?
        /// The host is there, but wouldn't let this Mac in, or isn't known.
        var isRefusal = false
    }

    private let process = Process()
    private let errors = Pipe()
    private let localPort: UInt16

    init(destination: String, port: UInt16?, agentPort: UInt16 = Service.defaultPort, localPort preferred: UInt16 = 0,
         executable: URL = URL(filePath: "/usr/bin/ssh")) throws {
        localPort = try (try? Self.freePort(preferred)) ?? Self.freePort()
        process.executableURL = executable
        process.arguments = try Self.arguments(destination: destination, port: port, agentPort: agentPort, localPort: localPort)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
    }

    static func arguments(destination: String, port: UInt16?, agentPort: UInt16 = Service.defaultPort, localPort: UInt16) throws -> [String] {
        // The host's own config may forward ports that are already taken, which mustn't stop this tunnel.
        try ["-N"] + options(port: port, extra: ["ExitOnForwardFailure=no", "RemoteCommand=none"])
            + ["-L", "127.0.0.1:\(localPort):127.0.0.1:\(agentPort)", "--", checked(destination)]
    }

    nonisolated static func checked(_ destination: String) throws -> String {
        // ssh would read a leading dash as an option, and some options run commands.
        guard !destination.isEmpty, !destination.hasPrefix("-"), !destination.contains(where: \.isWhitespace) else {
            throw Failure(errorDescription: "“\(destination)” isn't a valid SSH destination.")
        }
        return destination
    }

    nonisolated static func options(port: UInt16?, extra: [String]) -> [String] {
        let options = [
            "BatchMode=yes",  // There is no terminal to ask for a password in.
            "ConnectTimeout=40", "ServerAliveInterval=5", "ServerAliveCountMax=6",
            // A shared master connection would own the tunnel, and outlive it.
            "ControlMaster=no", "ControlPath=none",
        ] + extra
        return ["-T"] + options.flatMap { ["-o", $0] } + (port.map { ["-p", String($0)] } ?? [])
    }

    /// Returns the local port that leads to the agent once `ssh` has signed in.
    func open() async throws -> UInt16 {
        try process.run()
        // Over a phone's hotspot it can take half a minute.
        for _ in 0..<450 {
            guard process.isRunning else { throw Self.failure(String(decoding: errors.fileHandleForReading.availableData, as: UTF8.self)) }
            if Self.accepts(localPort) {
                // Another user of this Mac could wait there for the password meant for the other one.
                guard Self.listens(process.processIdentifier, on: localPort) else {
                    close()
                    throw Failure(errorDescription: "Another program took the local port meant for SSH. Try again.")
                }
                return localPort
            }
            do { try await Task.sleep(for: .milliseconds(100)) } catch {
                close()
                throw error
            }
        }
        close()
        throw Failure(errorDescription: "SSH didn't connect in time.")
    }

    var isOpen: Bool { process.isRunning }

    func close() {
        if process.isRunning { process.terminate() }
    }

    nonisolated static func failure(_ output: String) -> Failure {
        let output = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if output.contains("Host key verification failed") {
            return Failure(errorDescription: "This Mac doesn't know the host yet, or its key changed. Connect once with ssh in Terminal to check it.", isRefusal: true)
        }
        if output.contains("Permission denied") {
            return Failure(errorDescription: "SSH sign-in was refused. Driftpanes needs a key that works without typing a password.", isRefusal: true)
        }
        return Failure(errorDescription: output.isEmpty ? "SSH stopped." : "SSH: \(output)")
    }

    /// For a command there, not a tunnel. The host's own config may be made for tunnels, without a command or input.
    nonisolated static func arguments(running command: String, on destination: String, port: UInt16?, extra: [String] = []) throws -> [String] {
        try options(port: port, extra: ["ClearAllForwardings=yes", "SessionType=default"] + extra) + ["--", checked(destination), command]
    }

    /// What a short command prints on the other Mac, or `nil` if it didn't get to run there within a few seconds.
    nonisolated static func answer(to command: String, on destination: String, port: UInt16?, executable: URL) async -> String? {
        let process = Process(), output = Pipe()
        guard let arguments = try? arguments(running: command, on: destination, port: port) else { return nil }
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // The host has just answered, so it needs no more.
        let patience = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled, process.isRunning { process.terminate() }
        }
        defer { patience.cancel() }
        return await withTaskCancellationHandler {
            // Waiting for it would block one of Swift's few threads.
            let hasRun = await withCheckedContinuation { ended in
                process.terminationHandler = { _ in ended.resume(returning: true) }
                do { try process.run() } catch {
                    process.terminationHandler = nil
                    ended.resume(returning: false)
                }
                // Cancelled before it ran, which `onCancel` couldn't stop.
                if Task.isCancelled, process.isRunning { process.terminate() }
            }
            guard hasRun, process.terminationStatus == 0, let answer = try? output.fileHandleForReading.readToEnd() else { return nil }
            return String(decoding: answer, as: UTF8.self)
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    // MARK: Loopback sockets

    private static func freePort(_ port: UInt16 = 0) throws -> UInt16 {
        try withLoopbackSocket(port: port) { socket, address, length in
            var length = length
            guard bind(socket, address, length) == 0, getsockname(socket, address, &length) == 0 else {
                throw Failure(errorDescription: "No local port is free.")
            }
            return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
        }
    }

    private static func accepts(_ port: UInt16) -> Bool {
        (try? withLoopbackSocket(port: port) { connect($0, $1, $2) == 0 }) ?? false
    }

    /// Whether it's this process that answers there.
    static func listens(_ process: pid_t, on port: UInt16) -> Bool {
        let size = proc_pidinfo(process, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return false }
        var files = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
        let filled = proc_pidinfo(process, PROC_PIDLISTFDS, 0, &files, size)
        return files.prefix(max(0, Int(filled) / MemoryLayout<proc_fdinfo>.stride)).contains { file in
            guard file.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { return false }
            var info = socket_fdinfo()
            let length = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(process, file.proc_fd, PROC_PIDFDSOCKETINFO, &info, length) == length, info.psi.soi_kind == SOCKINFO_TCP else { return false }
            let connection = info.psi.soi_proto.pri_tcp
            return connection.tcpsi_state == TSI_S_LISTEN && UInt16(bigEndian: UInt16(truncatingIfNeeded: connection.tcpsi_ini.insi_lport)) == port
        }
    }

    private static func withLoopbackSocket<T>(port: UInt16, _ body: (Int32, UnsafeMutablePointer<sockaddr>, socklen_t) throws -> T) throws -> T {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure(errorDescription: "Can't open a socket.") }
        defer { Darwin.close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let length = socklen_t(MemoryLayout<sockaddr_in>.size)
        return try withUnsafeMutablePointer(to: &address) {
            try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { try body(descriptor, $0, length) }
        }
    }
}
