import DriftCore
import Foundation

/// Puts the agent that comes with this app on another Mac, over SSH, and opens it there.
enum AgentInstaller {
    /// Missing in builds that weren't made by `scripts/bundle.sh`.
    static var bundledAgent: URL? { Bundle.main.url(forResource: "Driftpanes Agent", withExtension: "zip") }

    /// The agent that now runs there.
    struct Installed {
        /// Whoever can sign in over SSH can read it anyway.
        var code: PairingCode
        /// Whose it is: the account that signed in. Others there have agents of their own, with other codes.
        var userID: UInt32
    }

    @concurrent nonisolated static func install(_ zip: URL, on destination: String, port: UInt16?,
                                                sshExecutable: URL = URL(filePath: "/usr/bin/ssh")) async throws -> Installed {
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = sshExecutable
        // The host's own config may be made for tunnels, without a command or input.
        process.arguments = try SSHTunnel.options(port: port, extra: ["ClearAllForwardings=yes", "SessionType=default", "StdinNull=no"])
            + ["--", SSHTunnel.checked(destination), "exec /bin/sh -c '\(script)'"]
        process.standardInput = try FileHandle(forReadingFrom: zip)
        process.standardOutput = output
        process.standardError = errors
        return try await withTaskCancellationHandler {
            try process.run()
            // Both are a few lines at most, so neither fills up while the other is read.
            let answer = try output.fileHandleForReading.readToEnd() ?? Data()
            let complaint = try errors.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            try Task.checkCancellation()
            guard process.terminationStatus == 0 else { throw failure(String(decoding: complaint, as: UTF8.self)) }
            let lines = answer.split(separator: UInt8(ascii: "\n"), maxSplits: 1)
            guard lines.count == 2, let userID = UInt32(String(decoding: lines[0], as: UTF8.self)),
                  let text = try? JSONDecoder().decode(String.self, from: lines[1]), let code = PairingCode(text) else {
                throw SSHTunnel.Failure(errorDescription: "The agent is installed, but its pairing code couldn't be read. It's in the agent's menu on the other Mac.")
            }
            return Installed(code: code, userID: userID)
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    private nonisolated static func failure(_ output: String) -> SSHTunnel.Failure {
        let problems = [
            "@upload": "The agent didn't arrive intact. Try again.",
            "@replace": "The agent couldn't be put into the Applications folder on the other Mac.",
            "@owner": "Several people use the agent on that Mac, and someone else there installed it, so only they can update it. Nothing was changed. Sign in as them, or update it on that Mac.",
            "@open": "The agent is installed but couldn't be opened. The user you sign in as over SSH must also be logged in on that Mac's screen.",
        ]
        if let known = problems.first(where: { output.contains($0.key) }) { return SSHTunnel.Failure(errorDescription: known.value) }
        return SSHTunnel.failure(output)
    }

    /// Reads the zip from standard input and prints the user's ID and the pairing code file. Replaces the agent where it is, and puts the old one back
    /// if that fails. No single quotes in here: it travels in them.
    nonisolated static let script = #"""
    fail() { echo "$1" >&2; exit 1; }
    name="Driftpanes Agent.app"
    folder="$HOME/Applications"
    shared="${DRIFTPANES_APPLICATIONS:-/Applications}"
    pid=$(pgrep -x -u "$(id -u)" DriftAgent | head -n 1)
    if [ -n "$pid" ]; then
      running=$(ps -o comm= -p "$pid")
      place=$(dirname "${running%/Contents/MacOS/DriftAgent}")
      case "$running" in
        */AppTranslocation/*) ;;
        *"/$name/Contents/MacOS/DriftAgent")
          if [ -w "$place" ] && [ -w "$place/$name" ]; then folder="$place"
          # A copy of their own would only run until they log in again: then the shared one opens.
          elif [ "$place" = "$shared" ]; then fail @owner; fi ;;
      esac
    elif [ ! -d "$folder/$name" ] && [ -w "$shared" ]; then
      # Everyone on that Mac can open it there. Someone else may have put it there, and only they can replace it.
      if [ ! -d "$shared/$name" ] || [ -w "$shared/$name" ]; then folder="$shared"; fi
    fi
    mkdir -p "$folder" || fail @replace
    new=$(mktemp -d "$folder/.driftpanes-new.XXXXXX") || fail @replace
    trap "rm -rf \"$new\"" EXIT
    cat > "$new/agent.zip" && ditto -xk "$new/agent.zip" "$new" && codesign --verify --deep --strict "$new/$name" || fail @upload
    if [ -n "$pid" ]; then
      kill "$pid"
      for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
    fi
    if [ -d "$folder/$name" ]; then mv "$folder/$name" "$new/old.app" || fail @replace; fi
    if ! mv "$new/$name" "$folder/$name"; then
      [ -d "$new/old.app" ] && mv "$new/old.app" "$folder/$name" && open "$folder/$name"
      fail @replace
    fi
    open "$folder/$name" || fail @open
    code="$HOME/Library/Application Support/Driftpane/agent-code.json"
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
      if [ -s "$code" ] && pgrep -x -u "$(id -u)" DriftAgent >/dev/null; then id -u; cat "$code"; exit 0; fi
      sleep 0.5
    done
    fail @open
    """#
}
