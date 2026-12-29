import DriftCore
import Foundation
import os

/// Hears the apps with a floating window, and only those.
final class FloatedSound {
    private let peer: PeerConnection
    private let windows: FloatedWindows
    private let log = Logger(subsystem: "com.mpconsulting.DriftpaneAgent", category: "session")
    /// An `AppSound`, which older systems don't have.
    private var sound: AnyObject?
    private var nextCheck = ContinuousClock.now
    var isOn = false { didSet { nextCheck = .now } }

    init(peer: PeerConnection, windows: FloatedWindows) {
        self.peer = peer
        self.windows = windows
    }

    func end() {
        if #available(macOS 14.2, *) { (sound as? AppSound)?.stop() }
        sound = nil
    }

    /// Called often, looks twice a second: the apps' helpers come and go.
    func follow() {
        guard #available(macOS 14.2, *), ContinuousClock.now >= nextCheck else { return }
        nextCheck = .now + .milliseconds(500)
        var sound = self.sound as? AppSound
        if let counts = sound?.finishedCounts() {
            log.notice("Sound ended: \(counts.sent) sent, \(counts.silent) silent, \(counts.late) dropped")
        }
        // A whole screen comes with the sound of everything on it.
        let shown = windows.floating.contains(where: RemoteWindow.isScreen)
            ? windows.catalog.apps.map(\.processID).filter { $0 != ProcessInfo.processInfo.processIdentifier }
            : windows.floating.compactMap(windows.pid)
        let apps = isOn ? Set(shown) : []
        let processes = apps.isEmpty ? [] : AudioObject.processes(of: apps)
        if processes.isEmpty || sound?.isOutdated == true {
            sound?.stop()
            sound = nil
            self.sound = nil
        }
        guard !processes.isEmpty, processes != sound?.processes else { return }
        do {
            // The audio service refuses to change a tap it no longer knows, as after its restart (seen on 27.3: '!hog'). A new one works.
            if let sound, (try? sound.update(processes)) == nil {
                log.notice("The sound's tap couldn't be changed, so a new one is made")
                sound.stop()
                self.sound = nil
                self.sound = try AppSound(processes, peer: peer)
            } else if sound == nil {
                self.sound = try AppSound(processes, peer: peer)
            }
        } catch {
            // The windows work without it, so try again later rather than bother anyone.
            log.error("Capturing sound failed: \(String(describing: error), privacy: .public)")
            sound?.stop()
            self.sound = nil
            nextCheck = .now + .seconds(5)
        }
    }
}
