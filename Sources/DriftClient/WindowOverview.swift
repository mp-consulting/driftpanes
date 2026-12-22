import AppKit
import DriftCore
import SwiftUI

/// App Exposé for a remote app: all its windows side by side, to pick one. macOS's own can't tell the remote apps apart,
/// because their windows all belong to Driftpanes here.
final class WindowOverview: NSObject, NSWindowDelegate {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private let macs: Macs
    /// Whose windows it shows.
    private var model: ClientModel?
    private var panel: NSPanel?
    private var previous: NSWindow?

    init(macs: Macs) { self.macs = macs }

    /// Of the app whose window is in front, or of all apps on the Mac in the window list when none is.
    func toggle() {
        if panel != nil { return close(goingBack: true) }
        guard let model = macs.target, let screen = NSApp.keyWindow?.screen ?? .main, !model.overview(of: nil).isEmpty else { return NSSound.beep() }
        previous = NSApp.keyWindow
        let app = model.focusedApp
        let panel = Panel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .modalPanel
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.fullScreenAuxiliary, .transient]
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        panel.contentViewController = NSHostingController(rootView: OverviewView(model: model, app: app, area: screen.visibleFrame.size) { [weak self] window in
            self?.close(goingBack: window == nil)
            if let window { model.bringToFront(window) }
        })
        panel.setFrame(screen.frame, display: true)
        self.panel = panel
        self.model = model
        model.overviewApp = app
        model.isOverviewShown = true
        panel.makeKeyAndOrderFront(nil)
    }

    private func close(goingBack: Bool) {
        guard let panel else { return }
        self.panel = nil
        model?.isOverviewShown = false
        model = nil
        panel.close()
        if goingBack { previous?.makeKeyAndOrderFront(nil) }
        previous = nil
    }

    /// Something else was clicked, or another app came forward.
    func windowDidResignKey(_ notification: Notification) { close(goingBack: false) }
}

struct OverviewView: View {
    let model: ClientModel
    /// `nil` for the windows of all apps.
    let app: String?
    let area: CGSize
    let pick: (RemoteWindow?) -> Void
    @State private var selection: UInt32?
    @FocusState private var isFocused: Bool

    private static let spacing: CGFloat = 32
    private static let captionHeight: CGFloat = 28
    private static let margin: CGFloat = 60
    private var windows: [RemoteWindow] { model.overview(of: app) }

    var body: some View {
        let tiles = WindowRules.tiles(windows.count, in: CGSize(width: area.width - Self.margin * 2, height: area.height - Self.margin * 2 - 40),
                                      spacing: Self.spacing, caption: Self.captionHeight)
        VStack(spacing: 24) {
            if let app {
                Label { Text(app) } icon: { if let icon = model.icons[app] { Image(nsImage: icon).resizable().frame(width: 28, height: 28) } }
                    .font(.title2.weight(.semibold))
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(tiles.width), spacing: Self.spacing), count: tiles.columns), spacing: Self.spacing) {
                ForEach(windows) { tile($0, width: tiles.width) }
            }
            .fixedSize()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
        .contentShape(.rect)
        .onTapGesture { pick(nil) }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear {
            isFocused = true
            selection = windows.first { $0.id == model.focusedID }?.id ?? windows.first?.id
        }
        .onKeyPress(.escape) {
            pick(nil)
            return .handled
        }
        .onKeyPress(.return) { pickSelected() }
        .onKeyPress(.space) { pickSelected() }
        .onKeyPress(.leftArrow) { move(-1) }
        .onKeyPress(.rightArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-tiles.columns) }
        .onKeyPress(.downArrow) { move(tiles.columns) }
    }

    private func tile(_ window: RemoteWindow, width: CGFloat) -> some View {
        let title = window.title.isEmpty ? window.app : window.title
        let isSelected = selection == window.id
        return Button { pick(window) } label: {
            VStack(spacing: 8) {
                Group {
                    if let picture = model.thumbnails[window.id] {
                        Image(nsImage: picture).resizable().scaledToFit()
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                }
                .clipShape(.rect(cornerRadius: 8))
                .overlay(alignment: .bottomLeading) { if model.lock != nil, !window.isScreen { LockBadge() } }
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.tint, lineWidth: isSelected ? 4 : 0) }
                .compositingGroup()
                .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
                .frame(width: width, height: width * ThumbnailSize.ratio)
                Text(title).lineLimit(1).fontWeight(isSelected ? .semibold : .regular).frame(height: 20)
            }
        }
        .buttonStyle(.plain)
        .onHover { if $0 { selection = window.id } }
        .accessibilityLabel("\(title), \(window.app)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func pickSelected() -> KeyPress.Result {
        pick(windows.first { $0.id == selection })
        return .handled
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard let index = windows.firstIndex(where: { $0.id == selection }) else {
            selection = windows.first?.id
            return .handled
        }
        if windows.indices.contains(index + step) { selection = windows[index + step].id }
        return .handled
    }
}
