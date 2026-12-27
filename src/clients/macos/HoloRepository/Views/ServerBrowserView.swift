import SwiftUI

/// Every finished job on the server, including ones sent from other computers. Opening one lists it under
/// Segmented Scans in the window that was in front, and shows its results.
struct ServerBrowserView: View {
    static let windowID = "browse-server"

    @Environment(ServerBrowser.self) private var browser
    @Environment(\.openWindow) private var openWindow
    @State private var selection: String?
    /// Goes up each time ⌘F is pressed, which puts the cursor in the search field.
    @State private var findRequests = 0
    /// Read so the list follows a change of server in Settings, as the sidebar's dot does.
    @AppStorage(ServerSettings.addressKey) private var address = ServerClient.defaultAddress

    var body: some View {
        @Bindable var browser = browser
        VStack(spacing: 0) {
            // In the window rather than the toolbar: a toolbar search field grows when used, and pushed Refresh
            // and Open into the toolbar's overflow menu.
            SearchField(text: $browser.search, prompt: "Search by name or ID", focusRequests: findRequests)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            Divider()
            // Fills the space below the field, so the field stays at the top whatever the state shows.
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 460, minHeight: 360, alignment: .top)
        .background {
            // ⌘F searches, as in other windows with a search field. Not shown; only its shortcut is used.
            Button("Find") { findRequests += 1 }
                .keyboardShortcut("f")
                .opacity(0)
                .accessibilityHidden(true)
        }
        .navigationTitle("Browse Server")
        .navigationSubtitle(browser.serverName ?? "")
        .onChange(of: address) { Task { await browser.addressChanged() } }
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await browser.refresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Ask the server for its list again")
            }
            ToolbarItem {
                Button("Open") { openSelected() }
                    .disabled(selectedRecord?.hasResults != true)
            }
        }
        .task { await browser.refresh() }
    }

    @ViewBuilder private var content: some View {
        switch browser.state {
        case .loading:
            ProgressView("Asking the server…")
        case .failed(let reason):
            ContentUnavailableView {
                Label("Couldn't get the list", systemImage: "exclamationmark.triangle")
            } description: {
                Text(reason)
            } actions: {
                Button("Try Again") { Task { await browser.refresh() } }
            }
        case .loaded where browser.records.isEmpty:
            ContentUnavailableView("No finished jobs on this server.", systemImage: "tray")
        case .loaded where browser.shown.isEmpty:
            ContentUnavailableView.search(text: browser.search)
        case .loaded:
            List(browser.shown, id: \.id, selection: $selection) { record in
                ServerRecordRow(record: record, name: browser.name(of: record), fromThisMac: browser.isFromThisMac(record))
                    .tag(record.id)
            }
            .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { ids in
                if let record = ids.first.flatMap(record(withID:)), record.hasResults { open(record) }
            }
        }
    }

    private var selectedRecord: ServerClient.Record? {
        selection.flatMap(record(withID:))
    }

    /// Only a row on show can be opened, so a selection hidden by the search does nothing.
    private func record(withID id: String) -> ServerClient.Record? {
        browser.shown.first { $0.id == id }
    }

    private func openSelected() {
        if let record = selectedRecord { open(record) }
    }

    /// Opens the job in the main window that was in front, or any open one. With none open, one is opened and
    /// shows the job when it appears.
    private func open(_ record: ServerClient.Record) {
        guard let server = browser.server else { return }
        if let model = AppModel.browseTarget {
            model.openServerRecord(record, on: server)
            model.bringWindowForward()
        } else {
            // Queued, so a second job opened before the window appears doesn't replace the first.
            AppModel.recordsToOpenInNextWindow.append((record, server))
            openWindow(id: MainWindow.id)
        }
    }
}

private struct ServerRecordRow: View {
    let record: ServerClient.Record
    let name: String?
    let fromThisMac: Bool

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name ?? "Unnamed job").lineLimit(1)
                Text(record.hasResults ? record.id : "No results to show")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if fromThisMac {
                Text("From this Mac")
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
            }
        }
        .padding(.vertical, 2)
        .opacity(record.hasResults ? 1 : 0.5)
    }
}

/// The system's search field (with its magnifying glass and clear button), for use outside a toolbar.
private struct SearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    /// Each change puts the cursor in the field.
    var focusRequests = 0

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.sendsSearchStringImmediately = true // on every key, and when the clear button is clicked
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
        if focusRequests != context.coordinator.focusRequests {
            context.coordinator.focusRequests = focusRequests
            field.window?.makeFirstResponder(field)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject {
        var text: Binding<String>
        var focusRequests = 0
        init(text: Binding<String>) { self.text = text }

        @objc func changed(_ field: NSSearchField) {
            text.wrappedValue = field.stringValue
        }
    }
}

/// Keeps `AppModel.frontmost` pointing at this window's model while the window is the one in front.
struct FrontmostWindowTracker: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> NSView {
        let view = TrackerView()
        view.model = model
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class TrackerView: NSView {
        var model: AppModel?
        private var observers: [any NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            stopObserving()
            guard let window else { return }
            model?.window = window
            if let model { AppModel.windowOpened(model) }
            if window.isKeyWindow { AppModel.frontmost = model }
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { AppModel.frontmost = self?.model }
            })
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if let model = self?.model { AppModel.windowClosed(model) }
                    self?.stopObserving() // the window is gone: nothing more to hear from it
                }
            })
        }

        private func stopObserving() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }

        isolated deinit {
            stopObserving()
        }
    }
}
