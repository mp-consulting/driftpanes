import DriftCore
import SwiftUI

struct MainView: View {
    @Bindable var macs: Macs
    var updater = Updater()
    /// Called with whether the window list is shown now, or else the connections.
    var onSwitch: @MainActor (Bool) -> Void = { _ in }

    /// The connections never need more, so their window has one size. The window list has any size from its smallest one.
    static let connectionsSize = CGSize(width: 440, height: 480), smallestList = CGSize(width: 680, height: 420)

    private var hasWindows: Bool { !macs.isChoosing && !macs.connected.isEmpty }

    private var smallest: CGSize { hasWindows ? Self.smallestList : Self.connectionsSize }

    var body: some View {
        Group {
            if macs.isChoosing || macs.active.isEmpty {
                VStack(spacing: 0) {
                    UpdateBanner(updater: updater)
                    ConnectionListView(macs: macs)
                }
            } else if hasWindows {
                WindowListView(macs: macs, updater: updater)
            } else if let model = macs.shown {
                ConnectingView(name: model.name, isUpdating: model.isUpdatingAgent, isWaking: model.isWaking, isReconnecting: model.isReconnecting) { model.disconnect() }
            }
        }
        .frame(minWidth: smallest.width, maxWidth: hasWindows ? .infinity : smallest.width, minHeight: smallest.height, maxHeight: hasWindows ? .infinity : smallest.height)
        .onChange(of: hasWindows, initial: true) { onSwitch(hasWindows) }
        .alert("Driftpanes", isPresented: Binding { macs.errorMessage != nil } set: { if !$0 { macs.errorMessage = nil } }) {
        } message: {
            Text(macs.errorMessage ?? "")
        }
    }
}

private struct ConnectingView: View {
    let name: String
    var isUpdating = false
    var isWaking = false
    var isReconnecting = false
    let cancel: () -> Void
    @State private var isSlow = false

    var body: some View {
        VStack(spacing: 16) {
            ProgressView(isUpdating ? "Updating the agent on \(name)…" : isWaking ? "Waking \(name)…" : isReconnecting ? "Reconnecting to \(name)…" : "Connecting to \(name)…")
            Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
            // Always takes its place, so nothing jumps.
            Text(isReconnecting ? "Driftpanes keeps trying for ten minutes." : "On a slow network this can take up to a minute.")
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

/// The Macs with their apps on the left, and the windows of the one picked next to them.
private struct WindowListView: View {
    let macs: Macs
    let updater: Updater

    var body: some View {
        NavigationSplitView {
            AppSidebar(macs: macs)
                .listStyle(.sidebar)
                .safeAreaInset(edge: .bottom, spacing: 0) { ConnectMenu(macs: macs) }
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 320)
        } detail: {
            if let model = macs.shown {
                if model.isConnected {
                    // Nothing of one Mac's list is left in the next one's.
                    WindowGridView(model: model, updater: updater, name: model.name).id(ObjectIdentifier(model))
                } else {
                    ConnectingView(name: model.name, isUpdating: model.isUpdatingAgent, isWaking: model.isWaking, isReconnecting: model.isReconnecting) { model.disconnect() }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

/// Adds a Mac to the connected ones.
private struct ConnectMenu: View {
    let macs: Macs

    var body: some View {
        let others = macs.store.connections.filter { macs.session(for: $0) == nil }
        Menu {
            ForEach(others) { connection in Button(connection.name) { macs.connect(to: connection) } }
            if !others.isEmpty { Divider() }
            Button("Connections…") { macs.isChoosing = true }
        } label: {
            Label("Connect a Mac", systemImage: "plus")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .foregroundStyle(.secondary)
        .help("Connect another Mac, or change the connections")
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

struct AppSidebar: View {
    let macs: Macs

    private enum Item: Hashable { case all(UUID), app(UUID, String) }

    private var selection: Binding<Item?> {
        Binding {
            guard let shown = macs.shown, let id = shown.id else { return nil }
            return shown.listedApp.map { .app(id, $0) } ?? .all(id)
        } set: { item in
            let id: UUID, app: String?
            switch item {
            case .all(let mac): (id, app) = (mac, nil)
            case .app(let mac, let name): (id, app) = (mac, name)
            // A click below the last app.
            case nil: return
            }
            guard let model = macs.active.first(where: { $0.id == id }) else { return }
            model.listedApp = app
            macs.show(model)
        }
    }

    var body: some View {
        List(selection: selection) {
            ForEach(macs.active, id: \.id) { model in
                if let id = model.id {
                    if model.isConnected {
                        DisclosureGroup(isExpanded: Binding { model.isExpanded } set: { model.isExpanded = $0 }) {
                            ForEach(model.groups) { group in appRow(group, of: model).tag(Item.app(id, group.app)) }
                        } label: {
                            macRow(model).tag(Item.all(id))
                        }
                    } else {
                        macRow(model).tag(Item.all(id))
                    }
                }
            }
        }
    }

    /// Stands for all windows of the Mac.
    private func macRow(_ model: ClientModel) -> some View {
        row(model.name, of: model, windows: model.isConnected ? model.overview(of: nil) : nil, state: model.lock != nil ? "locked" : model.microphone.isOn ? "microphone on" : nil) {
            ConnectionBadge(color: model.color, symbol: model.lock != nil ? "lock.fill" : model.microphone.isOn ? "mic.fill" : "display", size: 22)
        }
        .fontWeight(.semibold)
        .contextMenu {
            if model.isConnected { Button(model.isExpanded ? "Collapse" : "Expand") { model.isExpanded.toggle() } }
            Button("Disconnect") { model.disconnect() }
        }
    }

    private func appRow(_ group: ClientModel.WindowGroup, of model: ClientModel) -> some View {
        row(group.app, of: model, windows: group.windows) {
            if group.isScreen {
                Image(systemName: "display").foregroundStyle(.tint)
            } else if let icon = model.icons[group.app] {
                Image(nsImage: icon).resizable()
            } else {
                Image(systemName: "app.dashed")
            }
        }
    }

    /// Without windows it's still connecting.
    private func row(_ title: String, of model: ClientModel, windows: [RemoteWindow]?, state: String? = nil, @ViewBuilder icon: () -> some View) -> some View {
        let shown = windows?.count { model.floating.contains($0.id) } ?? 0
        return HStack(spacing: 8) {
            icon().frame(width: 24, height: 24).accessibilityHidden(true)
            Text(title).lineLimit(1)
            Spacer(minLength: 4)
            if let windows {
                Text(shown > 0 ? "\(shown) of \(windows.count)" : "\(windows.count)")
                    .font(.callout)
                    .fontWeight(.regular)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.vertical, 2)
        .help([title, state].compactMap(\.self).joined(separator: ", "))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, state].compactMap(\.self).joined(separator: ", "))
        .accessibilityValue(windows.map { "\($0.count) windows, \(shown) shown here" } ?? "Connecting")
    }
}

private struct WindowGridView: View {
    @Bindable var model: ClientModel
    let updater: Updater
    let name: String
    @AppStorage("pictureWidth") private var pictureWidth = 176.0

    /// The widest still fits the narrowest window.
    private static let pictureWidths = 120.0...340.0

    private var groups: [ClientModel.WindowGroup] {
        model.groups.filter { model.listedApp == nil || $0.app == model.listedApp }
    }

    /// "All windows" leaves out whole screens, which show the same windows again.
    private var ordinary: [RemoteWindow] { groups.flatMap(\.windows).filter { !$0.isScreen } }

    @ViewBuilder private var versionNotice: some View {
        switch model.versionProblem {
        case .agentIsOlder:
            HStack(alignment: .firstTextBaseline) {
                Label(model.canUpdateAgent ? "The agent on \(name) is older than this app, so some things may not work."
                      : "The agent on \(name) is older than this app, so some things may not work. Edit the connection and choose Send… to put the new one there.",
                      systemImage: "arrow.down.circle")
                Spacer()
                if model.canUpdateAgent {
                    Button("Update Agent") { model.updateAgent() }
                        .help("Replaces the agent on \(name) and connects again")
                }
            }
        case .clientIsOlder:
            Label("The agent on \(name) is newer than this app, so some things may not work. Update Driftpanes on this Mac.", systemImage: "arrow.down.circle")
        case nil: EmptyView()
        }
    }

    private var warnings: [String] {
        guard let status = model.status else { return [] }
        var warnings: [String] = []
        if !status.canCapture { warnings.append("Allow Screen Recording in the agent's menu on \(name), then reopen the agent.") }
        if !status.canControl { warnings.append("Give the agent full Accessibility access from its menu on \(name) to use mouse and keyboard.") }
        return warnings
    }

    /// Why the other screen isn't black, with the way back.
    @ViewBuilder private var curtainNotice: some View {
        if let end = model.curtainEnd {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Label(end == .escape ? "Someone at \(name) pressed Esc, so its screen is visible again."
                    : "The screen of \(name) can't be black: the agent needs full Accessibility access to notice Esc.", systemImage: "exclamationmark.triangle")
                Spacer(minLength: 0)
                Button(end == .escape ? "Make Black Again" : "Try Again") { model.hidesScreen = true }.fixedSize()
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                versionNotice
                ForEach(warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle") }
                curtainNotice
                if let lock = model.lock { LockBanner(lock: lock) { model.unlock() }.id(ObjectIdentifier(lock)) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: pictureWidth, maximum: pictureWidth), spacing: 16, alignment: .top)],
                          alignment: .leading, spacing: 12) {
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.windows) { window in
                                WindowCard(window: window, picture: model.thumbnails[window.id],
                                           isFloating: model.floating.contains(window.id), isLocked: model.lock != nil && !window.isScreen, width: pictureWidth) { model.toggle(window) }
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
            VStack(spacing: 0) {
                UpdateBanner(updater: updater)
                if !model.windows.isEmpty { header }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                ViewThatFits(in: .horizontal) {
                    if model.isStalled {
                        Label("Waiting for \(name)…", systemImage: "wifi.exclamationmark")
                    } else {
                        Text(model.isDirect ? "Connected to \(name) · Direct" : "Connected to \(name)")
                    }
                    Text(name).truncationMode(.middle)
                }
                .lineLimit(1)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(model.isStalled ? "Nothing arrives from \(name) at the moment. The windows show their last picture."
                    : model.isDirect ? "Video and sound come straight from \(name): \(model.directSummary)" : "Connected to \(name)")
                if model.microphone.isOn {
                    Label { Text("Microphone on") } icon: { Image(systemName: "mic.fill").foregroundStyle(.orange) }
                        .fixedSize()
                        .help("Apps on \(name) can record from \(model.microphone.device ?? "it"). Options and the Driftpanes menu turn it off.")
                }
                OptionsMenu(model: model).equatable()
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
private struct LockBanner: View {
    let lock: RemoteLock
    let openScreen: () -> Void
    @State private var isAsking = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.fill").font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(lock.name) is locked").font(.headline)
                Text((lock.sinceText.map { "\($0). " } ?? "") + "You can watch its windows, but not use them.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button("Unlock…") { isAsking = true }.fixedSize()
                .popover(isPresented: $isAsking, arrowEdge: .bottom) { UnlockForm(lock: lock, openScreen: openScreen).frame(width: 240).padding(16) }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
    }
}

private struct WindowCard: View {
    let window: RemoteWindow
    let picture: NSImage?
    let isFloating: Bool
    let isLocked: Bool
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
        .accessibilityLabel("\(title), \(window.app)\(isLocked ? ", locked" : "")")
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
        .overlay(alignment: .bottomLeading) { if isLocked { LockBadge() } }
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

/// Everything about the connection that isn't a window. A view of its own, because the window list is drawn again with every picture that
/// arrives, and that would build this menu anew while it's open.
struct OptionsMenu: View, Equatable {
    @Bindable var model: ClientModel
    @State private var isLauncherShown = false

    nonisolated static func == (one: Self, other: Self) -> Bool { MainActor.assumeIsolated { one.model === other.model } }

    var body: some View {
        let name = model.name
        Menu("Options") {
            Button("Open App…", systemImage: "square.grid.2x2") { isLauncherShown = true }
            Button("Screen Sharing", systemImage: "rectangle.inset.filled.and.person.filled") { model.shareScreen() }
                .help("Show the whole screen of \(name) in Screen Sharing")
            Divider()
            Toggle("Sound", systemImage: "speaker.wave.2", isOn: $model.hearsApps)
                .help("Hear the apps shown here")
            Toggle("Microphone", systemImage: "mic", isOn: $model.usesMicrophone)
                .help("Apps on \(name) can record from the microphone of this Mac, until you disconnect")
            Toggle("Black Screen", systemImage: "eye.slash", isOn: $model.hidesScreen)
                .help("The screen of \(name) is black while you use it. Esc there ends it.")
            Toggle("Menu Bar", systemImage: "menubar.rectangle", isOn: $model.showsMenuBar)
                .help("The menu bar icons of \(name) slide out when the pointer rests at the top of the screen")
            Toggle("Dock", systemImage: "dock.rectangle", isOn: $model.showsDock)
                .help("The Dock of \(name) slides out when the pointer rests at the edge where your Dock is")
            Toggle("Notifications", systemImage: "bell.badge", isOn: $model.showsNotifications)
                .help("What pops up on \(name) shows up here, too")
            Picker("Performance", selection: $model.quality) {
                ForEach(StreamQuality.allCases, id: \.self) { Text($0.title).help($0.explanation) }
            }
            .pickerStyle(.inline)
            Divider()
            Button("Disconnect", systemImage: "xmark.circle", role: .destructive) { model.disconnect() }
        }
        .fixedSize()
        .popover(isPresented: $isLauncherShown, arrowEdge: .top) { LauncherView(model: model) }
    }
}
