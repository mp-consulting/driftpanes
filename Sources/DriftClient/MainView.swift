import DriftCore
import SwiftUI

struct MainView: View {
    @Bindable var model: ClientModel

    private var isConnected: Bool { if case .connected = model.phase { true } else { false } }

    var body: some View {
        Group {
            switch model.phase {
            case .disconnected: ConnectionListView(model: model)
            case .connecting(let name): ConnectingView(name: name) { model.disconnect() }
            case .connected(let name): WindowListView(model: model, name: name)
            }
        }
        .frame(minWidth: isConnected ? 680 : 440, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
        .alert("Driftpanes", isPresented: Binding { model.errorMessage != nil } set: { if !$0 { model.errorMessage = nil } }) {
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

private struct ConnectingView: View {
    let name: String
    let cancel: () -> Void
    @State private var isSlow = false

    var body: some View {
        VStack(spacing: 16) {
            ProgressView("Connecting to \(name)…")
            Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
            // Always takes its place, so nothing jumps.
            Text("On a slow network this can take up to a minute.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .opacity(isSlow ? 1 : 0)
                .accessibilityHidden(!isSlow)
        }
        .task {
            try? await Task.sleep(for: .seconds(8))
            withAnimation(.easeOut(duration: 0.2)) { isSlow = !Task.isCancelled }
        }
    }
}

/// The apps on the left, and the windows of the one picked next to them.
private struct WindowListView: View {
    @Bindable var model: ClientModel
    let name: String

    var body: some View {
        NavigationSplitView {
            AppSidebar(model: model)
                .listStyle(.sidebar)
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 320)
        } detail: {
            WindowGridView(model: model, name: name)
        }
    }
}

struct AppSidebar: View {
    @Bindable var model: ClientModel

    private enum Item: Hashable { case all, app(String) }

    private var selection: Binding<Item?> {
        Binding { model.listedApp.map(Item.app) ?? .all } set: { item in
            switch item {
            case .all: model.listedApp = nil
            case .app(let app): model.listedApp = app
            // A click below the last app.
            case nil: break
            }
        }
    }

    var body: some View {
        let groups = model.groups
        List(selection: selection) {
            row("All Windows", windows: model.overview(of: nil)) { Image(systemName: "macwindow.on.rectangle").foregroundStyle(.tint) }
                .tag(Item.all)
            ForEach(groups.filter(\.isScreen)) { group in
                row(group.app, windows: group.windows) { Image(systemName: "display").foregroundStyle(.tint) }
                    .tag(Item.app(group.app))
            }
            Section("Apps") {
                ForEach(groups.filter { !$0.isScreen }) { group in
                    row(group.app, windows: group.windows) {
                        if let icon = model.icons[group.app] { Image(nsImage: icon).resizable() } else { Image(systemName: "app.dashed") }
                    }
                    .tag(Item.app(group.app))
                }
            }
        }
    }

    private func row(_ title: String, windows: [RemoteWindow], @ViewBuilder icon: () -> some View) -> some View {
        let shown = windows.count { model.floating.contains($0.id) }
        return HStack(spacing: 8) {
            icon().frame(width: 24, height: 24).accessibilityHidden(true)
            Text(title).lineLimit(1)
            Spacer(minLength: 4)
            Text(shown > 0 ? "\(shown) of \(windows.count)" : "\(windows.count)")
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, 2)
        .help(title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(windows.count) windows, \(shown) shown here")
    }
}

private struct WindowGridView: View {
    @Bindable var model: ClientModel
    let name: String
    @State private var isLauncherShown = false
    @AppStorage("pictureWidth") private var pictureWidth = 176.0

    /// The widest still fits the narrowest window.
    private static let pictureWidths = 120.0...340.0

    private var groups: [ClientModel.WindowGroup] {
        model.groups.filter { model.listedApp == nil || $0.app == model.listedApp }
    }

    /// "All windows" leaves out whole screens, which show the same windows again.
    private var ordinary: [RemoteWindow] { groups.flatMap(\.windows).filter { !$0.isScreen } }

    private var warnings: [String] {
        guard let status = model.status else { return [] }
        var warnings: [String] = []
        if status.version != AgentStatus.currentVersion {
            warnings.append("Driftpanes on this Mac and the agent on \(name) are different versions, so windows may stay empty. Install the same version on both.")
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
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.windows) { window in
                                WindowCard(window: window, picture: model.thumbnails[window.id],
                                           isFloating: model.floating.contains(window.id), width: pictureWidth) { model.toggle(window) }
                            }
                        } header: {
                            if model.listedApp == nil { groupHeader(group) } else { appHeader(group) }
                        }
                    }
                }
            }
            .padding(16)
        }
        // Another app starts at its top.
        .id(model.listedApp)
        .safeAreaInset(edge: .top, spacing: 0) {
            if !model.windows.isEmpty { header }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                ViewThatFits(in: .horizontal) {
                    if model.isStalled {
                        Label("Waiting for \(name)…", systemImage: "wifi.exclamationmark")
                    } else {
                        Text("Connected to \(name)")
                    }
                    Text(name).truncationMode(.middle)
                }
                .lineLimit(1)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(model.isStalled ? "Nothing arrives from \(name) at the moment. The windows show their last picture." : "Connected to \(name)")
                Toggle("Sound", systemImage: model.hearsApps ? "speaker.wave.2.fill" : "speaker.slash.fill", isOn: $model.hearsApps)
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .help(model.hearsApps ? "Mute the apps on \(name)" : "Hear the apps shown here")
                Menu("Performance", systemImage: model.quality == .standard ? "gauge.with.dots.needle.33percent" : "gauge.with.dots.needle.67percent") {
                    Picker("Performance", selection: $model.quality) {
                        ForEach(StreamQuality.allCases, id: \.self) { Text($0.title) }
                    }
                    .pickerStyle(.inline)
                }
                .labelStyle(.iconOnly)
                // Looks like the buttons next to it.
                .menuIndicator(.hidden)
                .fixedSize()
                .help("\(model.quality.title): \(model.quality.explanation)")
                Button("Screen Sharing", systemImage: "rectangle.inset.filled.and.person.filled") { model.shareScreen() }
                    .labelStyle(.iconOnly)
                    .help("Show the whole screen of \(name) in Screen Sharing")
                Button("Open App…") { isLauncherShown = true }
                    .popover(isPresented: $isLauncherShown, arrowEdge: .top) { LauncherView(model: model) }
                    .fixedSize()
                Button("Disconnect") { model.disconnect() }.fixedSize()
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

    /// For the app picked in the sidebar.
    private func appHeader(_ group: ClientModel.WindowGroup) -> some View {
        HStack(spacing: 14) {
            Group {
                if group.isScreen {
                    Image(systemName: "display").resizable().scaledToFit().foregroundStyle(.tint).padding(6)
                } else if let icon = model.icons[group.app] {
                    Image(nsImage: icon).resizable()
                }
            }
            .frame(width: 56, height: 56)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(group.app).font(.title2.bold()).lineLimit(1)
                Text(group.isScreen ? "Everything on \(name)" : group.windows.count == 1 ? "1 window" : "\(group.windows.count) windows")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 12)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func floats(_ window: RemoteWindow) -> Binding<Bool> {
        Binding { model.floating.contains(window.id) } set: { model.setFloating(window, $0) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if !ordinary.isEmpty {
                Toggle("All windows", sources: ordinary.map(floats), isOn: \.self)
                Text("\(ordinary.count { model.floating.contains($0.id) }) of \(ordinary.count)").foregroundStyle(.secondary).monospacedDigit()
            }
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
                    // A minimized window has no picture to wait for.
                    .overlay { if window.isOnScreen { ProgressView().controlSize(.small) } }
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
