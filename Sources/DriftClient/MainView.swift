import DriftCore
import SwiftUI

struct MainView: View {
    @Bindable var model: ClientModel

    var body: some View {
        Group {
            switch model.phase {
            case .disconnected: ConnectionListView(model: model)
            case .connecting(let name): 
                VStack(spacing: 16) {
                    ProgressView("Connecting to \(name)…")
                    Button("Cancel") { model.disconnect() }.keyboardShortcut(.cancelAction)
                }
            case .connected(let name): WindowListView(model: model, name: name)
            }
        }
        .frame(minWidth: 380, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
        .alert("Driftpane", isPresented: Binding { model.errorMessage != nil } set: { if !$0 { model.errorMessage = nil } }) {
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

private struct WindowListView: View {
    @Bindable var model: ClientModel
    let name: String
    @State private var isLauncherShown = false
    @AppStorage("pictureWidth") private var pictureWidth = 176.0

    /// The widest still fits the narrowest window.
    private static let pictureWidths = 120.0...340.0

    /// "All windows" leaves out whole screens, which show the same windows again.
    private var ordinary: [RemoteWindow] { model.windows.filter { !$0.isScreen } }

    private var warnings: [String] {
        guard let status = model.status else { return [] }
        var warnings: [String] = []
        if status.version != AgentStatus.currentVersion {
            warnings.append("Driftpane on this Mac and the agent on \(name) are different versions, so windows may stay empty. Install the same version on both.")
        }
        if !status.canCapture { warnings.append("Allow Screen Recording in the agent's menu on \(name), then reopen the agent.") }
        if !status.canControl { warnings.append("Give the agent full Accessibility access from its menu on \(name) to use mouse and keyboard.") }
        return warnings
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle") }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: pictureWidth, maximum: pictureWidth), spacing: 16, alignment: .top)],
                          alignment: .leading, spacing: 12) {
                    ForEach(model.groups) { group in
                        Section {
                            ForEach(group.windows) { window in
                                WindowCard(window: window, picture: model.thumbnails[window.id],
                                           isFloating: model.floating.contains(window.id), width: pictureWidth) { model.toggle(window) }
                            }
                        } header: { groupHeader(group) }
                    }
                }
            }
            .padding(16)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !model.windows.isEmpty { header }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Text("Connected to \(name)").foregroundStyle(.secondary)
                Spacer()
                Toggle("Sound", systemImage: model.hearsApps ? "speaker.wave.2.fill" : "speaker.slash.fill", isOn: $model.hearsApps)
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .help(model.hearsApps ? "Mute the apps on \(name)" : "Hear the apps shown here")
                Button("Screen Sharing", systemImage: "display") { model.shareScreen() }
                    .labelStyle(.iconOnly)
                    .help("Show the whole screen of \(name) in Screen Sharing")
                Button("Open App…") { isLauncherShown = true }
                    .popover(isPresented: $isLauncherShown, arrowEdge: .top) { LauncherView(model: model) }
                Button("Disconnect") { model.disconnect() }
            }
            .padding()
            .background(.bar)
        }
        .onChange(of: pictureWidth, initial: true) { model.thumbnailWidth = ThumbnailSize.pixels(forPoints: pictureWidth) }
    }

    /// The checkbox is for all of the app's windows at once.
    @ViewBuilder private func groupHeader(_ group: ClientModel.WindowGroup) -> some View {
        let title = HStack(spacing: 6) {
            if group.isScreen {
                Image(systemName: "display").frame(width: 20, height: 20)
            } else if let icon = model.icons[group.app] {
                Image(nsImage: icon).resizable().frame(width: 20, height: 20)
            }
            Text(group.app).font(.headline).lineLimit(1)
        }
        HStack {
            if group.windows.count > 1 {
                Toggle(sources: group.windows.map(floats), isOn: \.self) { title }
            } else {
                title
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 8)
    }

    private func floats(_ window: RemoteWindow) -> Binding<Bool> {
        Binding { model.floating.contains(window.id) } set: { model.setFloating(window, $0) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Toggle("All windows", sources: ordinary.map(floats), isOn: \.self)
            Text("\(ordinary.count { model.floating.contains($0.id) }) of \(ordinary.count)").foregroundStyle(.secondary).monospacedDigit()
            Spacer(minLength: 12)
            Slider(value: $pictureWidth, in: Self.pictureWidths) {
                Text("Picture size")
            } minimumValueLabel: {
                Image(systemName: "photo").imageScale(.small)
            } maximumValueLabel: {
                Image(systemName: "photo").imageScale(.large)
            }
            .labelsHidden()
            .foregroundStyle(.secondary)
            .controlSize(.small)
            .frame(width: 140)
            .help("Picture size")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

/// One remote window as it looks right now. A click floats it or puts it away.
private struct WindowCard: View {
    let window: RemoteWindow
    let picture: NSImage?
    let isFloating: Bool
    let width: CGFloat
    let toggle: () -> Void

    private var title: String { window.title.isEmpty ? "Untitled" : window.title }

    var body: some View {
        Button(action: toggle) {
            VStack(spacing: 8) {
                thumbnail
                    // One size for all, so titles line up and nothing moves when pictures arrive.
                    .frame(width: width, height: width * ThumbnailSize.ratio)
                Text(title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(window.app)")
        .accessibilityAddTraits(isFloating ? [.isButton, .isToggle, .isSelected] : [.isButton, .isToggle])
        .accessibilityAction(.default, toggle)
    }

    private var thumbnail: some View {
        Group {
            if let picture {
                Image(nsImage: picture).resizable().scaledToFit()
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .clipShape(.rect(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isFloating ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.15)), lineWidth: isFloating ? 3 : 1)
        }
        .overlay(alignment: .bottomTrailing) {
            if isFloating {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .tint)
                    .padding(8)
            }
        }
        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
    }
}
