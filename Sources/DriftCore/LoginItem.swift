import AppKit
import ServiceManagement

/// The app's own entry under Login Items in System Settings, where it can be turned off, too. macOS keeps the setting.
@MainActor
public enum LoginItem {
    public static let title = "Open at Login"

    /// Mixed when the user turned it off in System Settings: only they can allow it again, there.
    public static var state: NSControl.StateValue { state(for: SMAppService.mainApp.status) }

    public nonisolated static func state(for status: SMAppService.Status) -> NSControl.StateValue {
        switch status {
        case .enabled: .on
        case .requiresApproval: .mixed
        default: .off
        }
    }

    /// Without asking or saying anything if it doesn't work.
    public static func turnOn() { try? SMAppService.mainApp.register() }

    public static func toggle() {
        let service = SMAppService.mainApp
        do {
            switch state {
            case .on: try service.unregister()
            case .mixed: SMAppService.openSystemSettingsLoginItems()
            default:
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            // Turning it on throws, too, when the user has forbidden it.
            if service.status == .requiresApproval { return SMAppService.openSystemSettingsLoginItems() }
            let alert = NSAlert()
            alert.messageText = "Couldn't change \(title)"
            alert.informativeText = error.localizedDescription
            NSApp.activate()
            alert.runModal()
        }
    }
}
