import DriftCore
import SwiftUI

/// Finds an app on the remote Mac and opens it there. Its window then shows up here.
/// The one at the Dock also has a tab with the windows that are already open.
struct LauncherView: View {
    static let size = CGSize(width: 340, height: 420)

    let model: ClientModel
    /// For the one at the Dock, away from the window list.
    var close: (() -> Void)?
    var showWindows: (() -> Void)?
    /// To switch between the connected Macs.
    var macs: Macs?
    enum Tab { case apps, windows }
    @State var tab = Tab.apps
    @Environment(\.dismiss) private var dismiss
    @State var search = ""
    @State private var selection: String?
    @FocusState private var isSearching: Bool

    /// Kept, unlike the filter: apps missing for a reason long forgotten would only confuse.
    @AppStorage("appOrder") private var order = AppOrder.mostUsed
    @State var filter = AppFilter.dock
    /// Windows that are here already.
    @State private var isShownOnly = false

    private var found: [InstalledApp] { order.sorted(model.apps.filter { search.isEmpty || $0.name.localizedStandardContains(search) }) }
    /// An older agent doesn't say what is in the Dock.
    private var appFilter: AppFilter { filter == .dock && !model.apps.contains { $0.isInDock == true } ? .all : filter }
    private var matches: [InstalledApp] { found.filter(appFilter.includes) }
    /// Whoever searches for an app may not know that it isn't in the Dock.
    private var others: [InstalledApp] { appFilter == .dock && !search.isEmpty ? found.filter { !appFilter.includes($0) } : [] }

    private var windows: [RemoteWindow] {
        order.sorted(model.groups.flatMap(\.windows).filter {
            (!isShownOnly || model.floating.contains($0.id))
                && (search.isEmpty || $0.title.localizedStandardContains(search) || $0.app.localizedStandardContains(search))
        }, apps: model.apps)
    }

    /// What the arrow keys go through.
    private var ids: [String] { tab == .apps ? (matches + others).map(\.id) : windows.map { String($0.id) } }

    var body: some View {
        VStack(spacing: 0) {
            if let macs, macs.connected.count > 1 {
                MacSwitcher(macs: macs.connected.map { MacSwitcher.Mac(id: ObjectIdentifier($0), name: $0.name, color: $0.color) },
                            selection: Binding { ObjectIdentifier(model) } set: { id in macs.connected.first { ObjectIdentifier($0) == id }.map(macs.show) })
                    .padding([.top, .horizontal], 12)
            }
            if showWindows != nil {
                Picker("Show", selection: $tab) {
                    Text("Apps").tag(Tab.apps)
                    Text("Windows").tag(Tab.windows)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding([.top, .horizontal], 12)
            }
            HStack(spacing: 8) {
                TextField(tab == .apps ? "Search apps" : "Search windows", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .focused($isSearching)
                    .onSubmit { open(selection ?? ids.first) }
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                options
            }
            .padding(12)
            Divider()
            Group {
                if tab == .apps, model.apps.isEmpty {
                    ProgressView()
                } else if ids.isEmpty {
                    nothingFound
                } else {
                    ScrollViewReader { proxy in
                        List(selection: $selection) {
                            if tab == .apps {
                                ForEach(matches) { app in row(app.id, title: app.name, icon: model.appIcons[app.id]) }
                                if !others.isEmpty {
                                    Section("Not in the Dock") {
                                        ForEach(others) { app in row(app.id, title: app.name, icon: model.appIcons[app.id]) }
                                    }
                                }
                                if appFilter == .dock, search.isEmpty {
                                    Button("Show All Apps") { filter = .all }.buttonStyle(.link).frame(maxWidth: .infinity).padding(.vertical, 6)
                                }
                            } else {
                                ForEach(windows) { windowRow($0) }
                            }
                        }
                        .onChange(of: selection) { if let selection { proxy.scrollTo(selection) } }
                    }
                }
            }
            // Fills the space, so the search field stays where it is.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let showWindows {
                Divider()
                HStack(spacing: 8) {
                    action("Main Window", symbol: "macwindow", help: "All apps, their windows and the settings", showWindows)
                    action("Whole Screen", symbol: "display", help: "The other Mac's screen in a Driftpanes window", model.showWholeScreen)
                    action("Screen Sharing", symbol: "rectangle.inset.filled.and.person.filled", help: "The whole screen in macOS's Screen Sharing", model.shareScreen)
                }
                .padding(10)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .onChange(of: search) { selection = nil }
        .onChange(of: filter) { selection = nil }
        .onChange(of: isShownOnly) { selection = nil }
        .onChange(of: tab) {
            search = ""
            (filter, isShownOnly) = (.dock, false)
            selection = nil
            isSearching = true
        }
        .onAppear { isSearching = true }
        .onChange(of: ObjectIdentifier(model), initial: true) {
            selection = nil
            model.loadApps()
        }
    }

    /// Other than usual. The Dock's apps are the usual ones, and a search finds the rest too.
    private var isFiltered: Bool { tab == .apps ? appFilter == .open : isShownOnly }
    private var filterTitle: String {
        guard tab == .apps else { return isShownOnly ? "Shown on This Mac Only" : "All Windows" }
        return switch appFilter {
        case .dock: "In the Dock"
        case .open: "Open Apps"
        case .all: "All Apps"
        }
    }

    /// How the list is sorted and what it leaves out.
    private var options: some View {
        Menu {
            Picker("Sort By", selection: $order) {
                Text("Most Used").tag(AppOrder.mostUsed)
                Text("Last Used").tag(AppOrder.lastUsed)
                Text("Name").tag(AppOrder.name)
            }
            .pickerStyle(.inline)
            if tab == .apps {
                Picker("Show", selection: Binding { appFilter } set: { filter = $0 }) {
                    if model.apps.contains(where: { $0.isInDock == true }) { Text("In the Dock").tag(AppFilter.dock) }
                    Text("Open Apps").tag(AppFilter.open)
                    Text("All Apps").tag(AppFilter.all)
                }
                .pickerStyle(.inline)
            } else {
                Section("Filter") { Toggle("Shown on This Mac Only", isOn: $isShownOnly) }
            }
        } label: {
            Image(systemName: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .font(.system(size: 17))
                .foregroundStyle(isFiltered ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Sort and filter: \(filterTitle)")
        .accessibilityLabel("Sort and filter")
        .accessibilityValue(filterTitle)
    }

    /// Says when it's the filter that hides everything, with the way out.
    @ViewBuilder private var nothingFound: some View {
        if isFiltered {
            ContentUnavailableView {
                Label("No \(search.isEmpty ? "" : "Matching ")\(tab == .apps ? "Open Apps" : "Windows on This Mac")", systemImage: "line.3.horizontal.decrease.circle")
            } actions: {
                Button(tab == .apps ? "Show All Apps" : "Show All Windows") { (filter, isShownOnly) = (.all, false) }
            }
        } else if search.isEmpty {
            ContentUnavailableView("No Open Windows", systemImage: "macwindow")
        } else {
            ContentUnavailableView.search(text: search)
        }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let ids = ids
        guard !ids.isEmpty else { return .ignored }
        let current = ids.firstIndex { $0 == selection } ?? (step > 0 ? -1 : 0)
        selection = ids[min(max(current + step, 0), ids.count - 1)]
        return .handled
    }

    /// The icon goes above the title, or three of them wouldn't fit.
    private func action(_ title: String, symbol: String, help: String, _ run: @escaping () -> Void) -> some View {
        Button {
            finish()
            run()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 17)).frame(height: 20)
                Text(title).font(.subheadline).lineLimit(1).fixedSize()
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
        }
        .help(help)
    }

    private func windowRow(_ window: RemoteWindow) -> some View {
        let isShown = model.floating.contains(window.id)
        return row(String(window.id), title: window.title.isEmpty ? window.app : window.title, subtitle: window.app,
                   icon: window.isScreen ? NSImage(systemSymbolName: "display", accessibilityDescription: nil) : model.icons[window.app],
                   isShown: isShown)
    }

    private func row(_ id: String, title: String, subtitle: String? = nil, icon: NSImage?, isShown: Bool = false) -> some View {
        HStack(spacing: 10) {
            Group {
                if let icon { Image(nsImage: icon).resizable().scaledToFit() } else { Color.clear }
            }
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if isShown {
                Image(systemName: "checkmark").foregroundStyle(.tint).help("Shown on this Mac").accessibilityLabel("Shown on this Mac")
            }
        }
        .contentShape(.rect)
        .onTapGesture { open(id) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open(id) }
        .tag(id)
        .id(id)
    }

    private func open(_ id: String?) {
        if tab == .apps {
            guard let app = (matches + others).first(where: { $0.id == id }) else { return }
            model.open(app)
        } else {
            guard let window = windows.first(where: { String($0.id) == id }) else { return }
            model.bringToFront(window)
        }
        finish()
    }

    private func finish() { if let close { close() } else { dismiss() } }
}

/// The launcher at the Dock icon, for the Mac used last.
struct DockLauncherView: View {
    let macs: Macs
    let close: () -> Void
    let showWindows: () -> Void

    var body: some View {
        if let model = macs.connected.first(where: { $0 === macs.shown }) ?? macs.connected.first {
            LauncherView(model: model, close: close, showWindows: showWindows, macs: macs)
        } else {
            ContentUnavailableView("Not Connected", systemImage: "display")
        }
    }
}

extension NSPopover {
    /// The launcher for the Dock icon.
    convenience init(launcher view: some View) {
        self.init()
        behavior = .transient
        let controller = NSHostingController(rootView: view)
        // Said explicitly. Left to find out, the popover takes it for lower than it is, and it ends up behind the Dock.
        controller.sizingOptions = []
        controller.preferredContentSize = LauncherView.size
        contentViewController = controller
        contentSize = LauncherView.size
    }
}
