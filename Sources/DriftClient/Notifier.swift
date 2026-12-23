import AppKit
import DriftCore
import UserNotifications

/// A notification of another Mac, as this one shows it.
struct LocalNotification {
    var mac: UUID
    var app: String
    var bundleID: String?
    var title: String
    var subtitle: String
    var body: String
    var icon: NSImage?
}

/// Tests replace it: `UNUserNotificationCenter` crashes in a process without a bundle.
protocol Notifying: AnyObject {
    /// macOS asks the user the first time, so only call it on a click.
    func askPermission() async -> Bool
    func post(_ notification: LocalNotification)
}

final class Notifier: NSObject, Notifying, UNUserNotificationCenterDelegate {
    static let deniedHint = "Allow notifications for Driftpanes in System Settings → Notifications, then turn this on again."

    private let onClick: (_ mac: UUID, _ app: String, _ bundleID: String?) -> Void

    /// At launch, or macOS drops the click that opened this app.
    init(onClick: @escaping (_ mac: UUID, _ app: String, _ bundleID: String?) -> Void) {
        self.onClick = onClick
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func askPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false
    }

    /// Without a sound: the other Mac's own may be playing here.
    func post(_ notification: LocalNotification) {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.subtitle = notification.subtitle
        content.body = notification.body
        content.threadIdentifier = notification.mac.uuidString
        content.userInfo = ["mac": notification.mac.uuidString, "app": notification.app, "bundleID": notification.bundleID ?? ""]
        if let icon = notification.icon.flatMap(attachment) { content.attachments = [icon] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// macOS moves the file away once the notification is posted.
    private func attachment(of icon: NSImage) -> UNNotificationAttachment? {
        guard let data = icon.tiffRepresentation, let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { return nil }
        let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
        guard (try? png.write(to: file)) != nil else { return nil }
        let attachment = try? UNNotificationAttachment(identifier: "icon", url: file)
        if attachment == nil { try? FileManager.default.removeItem(at: file) }
        return attachment
    }

    /// Also while this app is in front, as it is when a remote window has the keyboard.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        defer { completionHandler() }
        let info = response.notification.request.content.userInfo
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier, let mac = (info["mac"] as? String).flatMap(UUID.init(uuidString:)) else { return }
        let app = info["app"] as? String ?? "", bundleID = info["bundleID"] as? String ?? ""
        Task { @MainActor in self.onClick(mac, app, bundleID.isEmpty ? nil : bundleID) }
    }
}
