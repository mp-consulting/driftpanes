import Foundation

/// Rules for files that go from one Mac to the other by copy and paste.
public enum CopiedFiles {
    /// Up to this size they go along without being asked for.
    public static let smallSize: Int64 = 20 * 1024 * 1024
    /// Files copied on the other Mac may never be pasted here, so there is a limit to what is fetched just in case.
    public static let maximumSize: Int64 = 200 * 1024 * 1024
    /// The same for the number of files and folders: creating very many holds up everything else.
    public static let maximumCount = 2000
    private static let lifetime: TimeInterval = 7 * 24 * 3600

    /// What pasting files into a text gives.
    public static func names(of files: [URL]) -> String { files.map(\.lastPathComponent).joined(separator: "\n") }

    /// Removes what a `FileReceiver` left in a folder of its own.
    public static func remove(_ files: [URL]) {
        // Two levels are the item's number and the item itself.
        guard let folder = files.first?.deletingLastPathComponent().deletingLastPathComponent() else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Pasted and dropped files stay for a while, because apps may go on using them where they are.
    public static func removeOld(in folder: URL) {
        let files = FileManager.default
        let folders = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            // The newest change inside counts: someone may be working on one of the documents.
            var newest = Date.distantPast
            let contents = files.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .addedToDirectoryDateKey])
            for case let url as URL in contents ?? .init() {
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .addedToDirectoryDateKey])
                newest = max(newest, values?.contentModificationDate ?? .now, values?.addedToDirectoryDate ?? .distantPast)
            }
            if newest.timeIntervalSinceNow < -lifetime { try? files.removeItem(at: folder) }
        }
    }
}
