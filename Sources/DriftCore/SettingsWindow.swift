import AppKit
import SwiftUI

/// The settings of either app, opened with ⌘,. Built anew each time, so nothing in it keeps looking at the system while it's closed.
@MainActor
public final class SettingsWindow<Content: View>: NSObject, NSWindowDelegate {
    private let title: String
    private let onKey: () -> Void
    private let content: () -> Content
    public private(set) var window: NSWindow?

    /// `onKey` runs whenever it gets the keyboard.
    public init(title: String, onKey: @escaping () -> Void = {}, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.onKey = onKey
        self.content = content
    }

    public func show() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: content()))
            window.title = title
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    public func windowDidBecomeKey(_ notification: Notification) { onKey() }

    public func windowWillClose(_ notification: Notification) {
        // AppKit isn't done with it yet.
        let closed = window
        window = nil
        Task { closed?.contentViewController = nil }
    }
}

/// macOS keeps this setting and doesn't say when it changes, so it's read again every second.
public struct LoginToggle: View {
    private let help: String
    @State private var state = NSControl.StateValue.off

    public init(help: String) { self.help = help }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(LoginItem.title, isOn: Binding { state == .on } set: { _ in
                LoginItem.toggle()
                state = LoginItem.state
            })
            Text(state == .mixed ? "Turned off in System Settings. Turning it on opens Login Items there." : help).font(.caption).foregroundStyle(.secondary)
        }
        .task {
            while !Task.isCancelled {
                state = LoginItem.state
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
