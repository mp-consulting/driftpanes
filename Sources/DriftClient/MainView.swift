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
                ConnectingView(name: model.name, isUpdating: model.isUpdatingAgent, isWaking: model.isWaking, isReconnecting: model.isReconnecting, isKept: model.isKeptFromLocalNetwork) { model.disconnect() }
            }
        }
        .frame(minWidth: smallest.width, maxWidth: hasWindows ? .infinity : smallest.width, minHeight: smallest.height, maxHeight: hasWindows ? .infinity : smallest.height)
        .onChange(of: hasWindows, initial: true) { onSwitch(hasWindows) }
        .sheet(item: $macs.edited) { ConnectionEditor(draft: $0, macs: macs) }
        .sheet(item: $macs.introduction) { introduction in IntroductionSheet(introduction: introduction) { macs.finish(introduction, code: $0) } }
        .alert("Driftpanes", isPresented: Binding { macs.errorMessage != nil } set: { if !$0 { macs.errorMessage = nil } }) {
            if let model = macs.screenOffer {
                Button("Open Screen Sharing for \(model.name)") { model.shareScreen() }
                Button("OK", role: .cancel) {}
            }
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
    /// macOS keeps this app from the local network.
    var isKept = false
    let cancel: () -> Void
    @State private var isSlow = false

    var body: some View {
        VStack(spacing: 16) {
            ProgressView(isUpdating ? "Updating the agent on \(name)…" : isWaking ? "Waking \(name)…" : isReconnecting ? "Reconnecting to \(name)…" : "Connecting to \(name)…")
            HStack {
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                if isKept { Button("Open Settings") { NSWorkspace.shared.open(LocalNetwork.settings) } }
            }
            // Always takes its place, so nothing jumps.
            Text(isKept ? LocalNetwork.explanation : isReconnecting ? "Driftpanes keeps trying for ten minutes." : "On a slow network this can take up to a minute.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
                .opacity(isSlow || isKept ? 1 : 0)
                .accessibilityHidden(!isSlow && !isKept)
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
                    WindowGridView(model: model, updater: updater, name: model.name, access: { macs.access(to: $0, on: model) }, openUser: { macs.open($0, on: model) }) { macs.editSettings(of: model) }.id(ObjectIdentifier(model))
                } else {
                    ConnectingView(name: model.name, isUpdating: model.isUpdatingAgent, isWaking: model.isWaking, isReconnecting: model.isReconnecting, isKept: model.isKeptFromLocalNetwork) { model.disconnect() }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

/// Adds a Mac to the connected ones.
private struct ConnectMenu: View {
    let macs: Macs

    var body: some View {
        let others = macs.store.listed.filter { macs.session(for: $0) == nil }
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
        .contextMenu { if !group.isScreen { AppMenu(model: model, app: group.app) } }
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

/// Right-click on an app, or on one of its windows. The other Mac's Dock has the same.
struct AppMenu: View {
    let model: ClientModel
    let app: String
    /// The one that was clicked. Its line says what a click on it does, instead of the list of all.
    var window: RemoteWindow?

    private var sections: [[DockMenu.Item]] {
        let all = model.menu(ofApp: app)
        guard window != nil else { return all }
        return all.map { $0.filter { if case .window = $0.choice { false } else { true } } }.filter { !$0.isEmpty }
    }

    var body: some View {
        if let window {
            Button(model.floating.contains(window.id) ? "Stop Mirroring" : "Show on This Mac") { model.toggle(window) }
        }
        ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
            if index > 0 || window != nil { Divider() }
            ForEach(Array(section.enumerated()), id: \.offset) { _, item in line(item) }
        }
        if window == nil, model.windows.contains(where: { $0.app == app && model.floating.contains($0.id) }) {
            Divider()
            Button("Stop Mirroring") { model.stopMirroring(app: app) }
        }
    }

    @ViewBuilder private func line(_ item: DockMenu.Item) -> some View {
        let choose = { model.choose(item.choice, ofApp: app) }
        switch item.choice {
        case .window: Toggle(item.title, isOn: Binding { item.isChecked } set: { _ in choose() })
        case .quit:
            // It says which one: a window's title often doesn't.
            Button("Quit \(app)", action: choose).disabled(!model.takesCommands)
        case .showAll, .newWindow, .open:
            Button(item.title, action: choose).disabled(!model.takesCommands)
        }
    }
}

struct WindowGridView: View {
    @Bindable var model: ClientModel
    let updater: Updater
    let name: String
    var access: (MacUser) -> UserAccess = { $0.isCurrent ? .shown : .unavailable }
    var openUser: (MacUser) -> Void = { _ in }
    let editSettings: () -> Void
    @AppStorage("pictureWidth") private var pictureWidth = 176.0
    @AppStorage(Self.groupsKey) private var groupsByApp = true
    @AppStorage("windowListMode") private var mode = Mode.grid

    static let groupsKey = "groupsWindowsByApp"

    enum Mode: String, CaseIterable {
        case grid, list, masonry

        var name: String {
            switch self {
            case .grid: "Grid"
            case .list: "List"
            case .masonry: "Masonry"
            }
        }

        /// A segmented control takes the name for VoiceOver only from the image itself.
        var image: Image {
            let symbol = switch self {
            case .grid: "square.grid.2x2"
            case .list: "list.bullet"
            case .masonry: "rectangle.3.group"
            }
            return NSImage(systemSymbolName: symbol, accessibilityDescription: name).map(Image.init(nsImage:)) ?? Image(systemName: symbol)
        }
    }

    /// The widest still fits the narrowest window.
    private static let pictureWidths = 120.0...340.0

    private var groups: [ClientModel.WindowGroup] {
        model.groups.filter { model.listedApp == nil || $0.app == model.listedApp }
    }

    /// The other Mac fits its pictures into the shape of the grid's, so tall ones need more.
    private var sharpness: Int {
        switch mode {
        case .grid: ThumbnailSize.pixels(forPoints: pictureWidth)
        case .list: ThumbnailSize.pixels(forPoints: WindowCard.rowPicture.width)
        case .masonry:
            ThumbnailSize.pixels(forPoints: pictureWidth * max(1, (groups.flatMap(\.windows).map { Masonry.ratio(of: $0.frame.size) }.max() ?? 0) / ThumbnailSize.ratio))
        }
    }

    /// "All windows" leaves out whole screens, which show the same windows again.
    private var ordinary: [RemoteWindow] { groups.flatMap(\.windows).filter { !$0.isScreen } }

    @ViewBuilder private var versionNotice: some View {
        switch model.versionProblem {
        case .agentIsOlder where model.isAgentUpdatedElsewhere:
            Label("This user's agent on \(name) is still the older one. If it stays that way, it runs from another copy of the app: replace that one in their session.",
                  systemImage: "arrow.down.circle")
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
                if groupsByApp || model.listedApp != nil {
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 12) {
                            if model.listedApp == nil { groupHeader(group) } else { appHeader(group) }
                            cards(group.windows)
                        }
                    }
                } else {
                    cards(groups.flatMap(\.windows), showsApp: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
                if model.users.count > 1 { UserMenu(rows: model.users.map { .init(user: $0, access: access($0)) }, name: name, open: openUser).equatable() }
                OptionsMenu(model: model, editSettings: editSettings).equatable()
            }
            .padding()
            .background(.bar)
        }
        .onChange(of: sharpness, initial: true) { model.thumbnailWidth = sharpness }
        // The agent quits only apps from the list it sent.
        .onAppear { if model.apps.isEmpty { model.loadApps() } }
    }

    @ViewBuilder private func cards(_ windows: [RemoteWindow], showsApp: Bool = false) -> some View {
        switch mode {
        case .grid:
            LazyVGrid(columns: [GridItem(.adaptive(minimum: pictureWidth, maximum: pictureWidth), spacing: 16, alignment: .top)],
                      alignment: .leading, spacing: 12) {
                ForEach(windows) { card($0, showsApp: showsApp) }
            }
        case .list:
            LazyVStack(spacing: 2) { ForEach(windows) { card($0, showsApp: showsApp) } }
        case .masonry:
            MasonryLayout(width: pictureWidth, spacing: 16) { ForEach(windows) { card($0, showsApp: showsApp) } }
        }
    }

    /// Without headings the icon tells whose window it is.
    private func card(_ window: RemoteWindow, showsApp: Bool) -> some View {
        let icon = !showsApp ? nil : window.isScreen ? Image(systemName: "display") : model.icons[window.app].map(Image.init(nsImage:))
        return WindowCard(window: window, picture: model.thumbnails[window.id], mode: mode, showsApp: showsApp, icon: icon,
                          isFloating: model.floating.contains(window.id), isLocked: model.lock != nil && !window.isScreen, width: pictureWidth) { model.toggle(window) }
            .contextMenu { if !window.isScreen { AppMenu(model: model, app: window.app, window: window) } }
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
        .contentShape(.rect)
        .contextMenu { if !group.isScreen { AppMenu(model: model, app: group.app) } }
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
        // In a small window the pictures keep their size.
        ViewThatFits(in: .horizontal) {
            controls(withSlider: mode != .list)
            controls(withSlider: false)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func controls(withSlider: Bool) -> some View {
        HStack(spacing: 8) {
            if !ordinary.isEmpty {
                Toggle("All windows", sources: ordinary.map(floats), isOn: \.self).lineLimit(1)
                Text("\(ordinary.count { model.floating.contains($0.id) }) of \(ordinary.count)").foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 12)
            if model.listedApp == nil {
                Toggle(isOn: $groupsByApp) { Label("Group by app", systemImage: "rectangle.grid.1x2") }
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .controlSize(.small)
                    .help(groupsByApp ? "Show all windows together, without app headings" : "Group windows by app")
            }
            Picker("View", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { mode in
                    mode.image.tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .help("Grid, list, or masonry, where every picture has the shape of its window")
            if withSlider {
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
                .frame(width: 120)
                .help("Picture size")
            }
        }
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

private struct MasonryLayout: Layout {
    let width: CGFloat
    let spacing: CGFloat

    private func places(_ subviews: Subviews, in available: CGFloat?) -> (origins: [CGPoint], size: CGSize) {
        Masonry.places(heights: subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height },
                       width: width, in: available ?? .infinity, spacing: spacing)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { places(subviews, in: proposal.width).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, origin) in zip(subviews, places(subviews, in: proposal.width).origins) {
            view.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: ProposedViewSize(width: width, height: nil))
        }
    }
}

private struct WindowCard: View {
    static let rowPicture = CGSize(width: 64, height: 40)

    let window: RemoteWindow
    let picture: NSImage?
    let mode: WindowGridView.Mode
    let showsApp: Bool
    let icon: Image?
    let isFloating: Bool
    let isLocked: Bool
    let width: CGFloat
    let toggle: () -> Void
    @State private var isHovered = false

    private var title: String { window.title.isEmpty ? "Untitled" : window.title }

    var body: some View {
        Button(action: toggle) {
            Group {
                if mode == .list { row } else { card }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(!showsApp || window.isScreen ? title : "\(title), \(window.app)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(window.app)\(isLocked ? ", locked" : "")")
        .accessibilityAddTraits(isFloating ? [.isButton, .isToggle, .isSelected] : [.isButton, .isToggle])
        .accessibilityAction(.default, toggle)
    }

    private var card: some View {
        VStack(spacing: 8) {
            thumbnail
                // In the grid one size for all, so titles line up. Nothing moves when pictures arrive.
                .frame(width: width, height: width * (mode == .masonry ? Masonry.ratio(of: window.frame.size) : ThumbnailSize.ratio))
            HStack(spacing: 6) {
                icon?.resizable().scaledToFit().frame(width: 16, height: 16)
                Text(title).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var row: some View {
        HStack(spacing: 12) {
            picturePart
                .clipShape(.rect(cornerRadius: 4))
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.15)) }
                .frame(width: Self.rowPicture.width, height: Self.rowPicture.height)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                if showsApp {
                    HStack(spacing: 4) {
                        icon?.resizable().scaledToFit().frame(width: 14, height: 14)
                        Text(window.app).font(.callout).lineLimit(1)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if isLocked { Image(systemName: "lock.fill").foregroundStyle(.secondary) }
            Image(systemName: isFloating ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isFloating ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.primary.opacity(isHovered ? 0.06 : 0), in: .rect(cornerRadius: 7))
    }

    @ViewBuilder private var picturePart: some View {
        if let picture {
            Image(nsImage: picture).resizable().scaledToFit()
        } else {
            Rectangle().fill(.quaternary)
                // A minimized window has no picture to wait for.
                .overlay { if window.isOnScreen { ProgressView().controlSize(.small) } }
        }
    }

    private var thumbnail: some View {
        picturePart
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

/// Whose windows to show. Several people's can be open at once.
struct UserMenu: View, Equatable {
    struct Row: Equatable, Identifiable {
        let user: MacUser
        let access: UserAccess
        var id: UInt32 { user.id }

        var title: String {
            switch access {
            case .shown, .paired: user.name
            case .connected: "\(user.name) – Connected"
            // As everywhere, for what asks something first.
            case .needsCode: "\(user.name)…"
            case .unavailable: "\(user.name) – Agent Not Open"
            }
        }
    }

    let rows: [Row]
    let name: String
    let open: (MacUser) -> Void

    nonisolated static func == (one: Self, other: Self) -> Bool { MainActor.assumeIsolated { one.rows == other.rows && one.name == other.name } }

    var body: some View {
        Menu {
            Section("Windows on \(name)") {
                ForEach(rows) { row in
                    Toggle(row.title, isOn: Binding { row.access == .shown } set: { _ in open(row.user) })
                        .disabled(row.access == .unavailable)
                }
            }
        } label: {
            Label(shownName, systemImage: "person.crop.circle").labelStyle(.titleAndIcon)
        }
        .fixedSize()
        .help("Show the windows of someone else who is logged in on \(name). Their Driftpanes Agent has to be open.")
        .accessibilityLabel("User on \(name)")
        .accessibilityValue(current)
    }

    private var current: String { rows.first { $0.access == .shown }?.user.name ?? "Users" }

    /// A full name can be long, and the narrowest window has little room beside it.
    private var shownName: String { current.count > 20 ? current.prefix(19).trimmingCharacters(in: .whitespaces) + "…" : current }
}

/// Asks for the code of someone else's agent, once.
struct IntroductionSheet: View {
    let introduction: Macs.Introduction
    let connect: (PairingCode) -> Void
    @State var code = ""
    /// Connect was chosen with something that can't be a code.
    @State var isWrong = false
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                LabeledContent("Pairing code") {
                    TextField("Pairing code", text: $code, prompt: Text(verbatim: "XXXXX-XXXXX-XXXXX-XXXXX")).labelsHidden().monospaced()
                        .focused($isFocused).onSubmit(submit)
                }
            } header: {
                Text("Show the windows of \(introduction.user.name)")
            } footer: {
                Group {
                    if isWrong {
                        Label("A pairing code has 20 letters and digits, in four groups of five.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    } else {
                        Text("It's in the menu of Driftpanes Agent in \(introduction.user.name)'s session on \(introduction.mac). You need it only once.")
                            .foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Connect", action: submit).disabled(code.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .onAppear { isFocused = true }
        .onChange(of: code) { isWrong = false }
    }

    private func submit() {
        if let code = PairingCode(code) { connect(code) } else { isWrong = true }
    }
}

/// Everything about the connection that isn't a window. A view of its own, because the window list is drawn again with every picture that
/// arrives, and that would build this menu anew while it's open.
struct OptionsMenu: View, Equatable {
    @Bindable var model: ClientModel
    let editSettings: () -> Void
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
            Button("Settings…", systemImage: "gearshape", action: editSettings)
                .help("Name, color, address and everything else about the connection to \(name)")
            Button("Disconnect", systemImage: "xmark.circle", role: .destructive) { model.disconnect() }
        }
        .fixedSize()
        .popover(isPresented: $isLauncherShown, arrowEdge: .top) { LauncherView(model: model) }
    }
}
