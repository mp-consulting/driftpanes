import DriftCore
import SwiftUI

/// Finds an app on the remote Mac and opens it there. Its window then shows up here.
struct LauncherView: View {
    let model: ClientModel
    /// For the one at the Dock, away from the window list.
    var close: (() -> Void)?
    var showWindows: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var selection: String?
    @FocusState private var isSearching: Bool

    private var matches: [InstalledApp] {
        search.isEmpty ? model.apps : model.apps.filter { $0.name.localizedStandardContains(search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search apps", text: $search)
                .textFieldStyle(.roundedBorder)
                .focused($isSearching)
                .onSubmit { open(selection ?? matches.first?.id) }
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .padding(12)
            Divider()
            if model.apps.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if matches.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                ScrollViewReader { proxy in
                    List(matches, selection: $selection) { app in
                        HStack(spacing: 10) {
                            Group {
                                if let icon = model.appIcons[app.id] { Image(nsImage: icon).resizable() } else { Color.clear }
                            }
                            .frame(width: 28, height: 28)
                            .accessibilityHidden(true)
                            Text(app.name).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                        .onTapGesture { open(app.id) }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { open(app.id) }
                    }
                    .onChange(of: selection) { if let selection { proxy.scrollTo(selection) } }
                }
            }
            if let showWindows {
                Divider()
                HStack {
                    Button("Window List") {
                        finish()
                        showWindows()
                    }
                    Button("Whole Screen") {
                        finish()
                        model.showWholeScreen()
                    }
                    Button("Screen Sharing") {
                        finish()
                        model.shareScreen()
                    }
                }
                .padding(10)
            }
        }
        .frame(width: 320, height: 420)
        .onChange(of: search) { selection = nil }
        .onAppear {
            isSearching = true
            model.loadApps()
        }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard !matches.isEmpty else { return .ignored }
        let current = matches.firstIndex { $0.id == selection } ?? (step > 0 ? -1 : 0)
        selection = matches[min(max(current + step, 0), matches.count - 1)].id
        return .handled
    }

    private func open(_ id: String?) {
        guard let app = matches.first(where: { $0.id == id }) else { return }
        model.open(app)
        finish()
    }

    private func finish() { if let close { close() } else { dismiss() } }
}
