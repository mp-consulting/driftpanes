import DriftCore
import Foundation
import Observation

/// What is saved about the connected Mac. Changes made while connected are kept for the next time.
@Observable
final class ConnectionSettings {
    let store: ConnectionStore
    /// As it was when connecting, with the changes since. Stays after the end.
    private(set) var current: SavedConnection?

    init(store: ConnectionStore) { self.store = store }

    func use(_ connection: SavedConnection) { current = connection }

    /// Returns whether it was saved. A connection that isn't in the list only changes until the end.
    @discardableResult
    func change(_ change: (inout SavedConnection) -> Void) -> Bool {
        if current != nil { change(&current!) }
        guard var saved else { return false }
        change(&saved)
        return store.save(saved)
    }

    /// Saved by the editor.
    func rename(_ name: String) { current?.name = name }

    /// Where its windows were, for the next time.
    func keep(_ places: [WindowPlace]) {
        if latest?.places != places { change { $0.places = places } }
    }

    /// Returns whether it's safe to use. With another code the connection may belong to another Mac by now, which doesn't know this key.
    func pair(with secret: Data) -> Bool {
        guard let paired = current, let saved, PairingCode(saved.code) == PairingCode(paired.code) else { return false }
        let key = SavedConnection.Key(id: paired.id, secret: secret)
        guard store.saveKey(key, code: paired.code) else { return false }
        current?.key = key
        return true
    }

    var wakeAddresses: [String] { (saved ?? current)?.wakeAddresses ?? [] }

    func keep(userID: UInt32?) {
        if let userID, latest?.userID != userID { change { $0.userID = userID } }
    }

    func keep(address: String) {
        if latest?.address != address { change { $0.address = address } }
    }

    /// Saves them only if they changed: the status comes often.
    func keep(wakeAddresses: [String]) {
        let valid = WakeOnLAN.valid(wakeAddresses)
        if (saved ?? current)?.wakeAddresses != valid { change { $0.wakeAddresses = valid } }
    }

    /// The editor may have changed it since.
    private var saved: SavedConnection? { store.connections.first { $0.id == id } }
    var isSaved: Bool { saved != nil }
    /// For connecting again.
    var latest: SavedConnection? { saved ?? current }

    var id: UUID? { current?.id }
    var name: String { current?.name ?? "" }
    /// Follows the editor, also while connected.
    var color: ConnectionColor { saved?.color ?? current?.color ?? .blue }
    /// Around its windows here, `nil` for none. Follows the editor, too.
    var halo: HaloStyle? {
        if let preview = store.haloPreview, preview.id == id { return preview.style }
        return (saved ?? current)?.halo
    }
    var quality: StreamQuality { current?.quality ?? .standard }
    var hearsApps: Bool { current?.hearsApps ?? UserDefaults.standard.object(forKey: "hearsApps") as? Bool ?? true }
    var hidesScreen: Bool { current.map { $0.hidesScreen ?? true } == true }
    var showsMenuBar: Bool { (saved ?? current)?.showsMenuBar == true }
    var showsDock: Bool { (saved ?? current)?.showsDock == true }
    var showsNotifications: Bool { (saved ?? current)?.showsNotifications == true }
    var fitsScreen: Bool { (saved ?? current)?.fitsScreen == true }
    var givesRoom: Bool { (saved ?? current)?.givesRoom == true }
    /// Follows the editor, also while connected.
    var fillsSpaces: Bool { (saved ?? current)?.fillsSpaces ?? true }
    var isExpanded: Bool { current?.isCollapsed != true }
}
