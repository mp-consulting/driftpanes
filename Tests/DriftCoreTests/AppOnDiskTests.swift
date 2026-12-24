@testable import DriftCore
import Foundation
import Testing

struct AppOnDiskTests {
    /// With a stand-in for `open` that works only the third time.
    @Test func opensAgainUntilItWorks() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let opener = folder.appending(path: "open"), log = folder.appending(path: "log")
        try "#!/bin/sh\necho \"$1\" >> \"\(log.path)\"\n[ $(wc -l < \"\(log.path)\") -ge 3 ]\n".write(to: opener, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener.path)
        let ended = try Process.run(URL(filePath: "/usr/bin/true"), arguments: [])
        ended.waitUntilExit()
        let shell = try Process.run(URL(filePath: "/bin/sh"), arguments: ["-c", AppOnDisk.openScript, "sh", String(ended.processIdentifier), "/Some App.app", opener.path, "0"])
        shell.waitUntilExit()
        #expect(shell.terminationStatus == 0)
        #expect(try String(contentsOf: log, encoding: .utf8) == String(repeating: "/Some App.app\n", count: 3))
    }
}
