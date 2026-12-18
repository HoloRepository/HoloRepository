import SwiftUI

/// App entry point. The lists every window shares live here; each window has its own model and viewer.
///
/// - `RecentScans`: scans kept for quick access (bookmarks to their files, never copies). Shared.
/// - `ServerJobs`: scans sent to the HoloRepository server for segmentation. Shared.
/// - `ServerStatus`: whether the server answers. Shared.
/// - `ServerBrowser`: the server's list of finished jobs, for the Browse Server window. Shared.
/// - `AppModel`: one per window. Ties the lists to that window's viewer (opening files, sending scans).
/// - `ViewerController`: one per window. Drives the NiiVue viewer that runs inside a WKWebView.
@main
struct HoloRepositoryApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var recents = RecentScans()
    @State private var serverJobs: ServerJobs
    @State private var serverStatus = ServerStatus()
    @State private var serverBrowser: ServerBrowser

    init() {
        let jobs = ServerJobs()
        _serverJobs = State(initialValue: jobs)
        _serverBrowser = State(initialValue: ServerBrowser(serverJobs: jobs))
    }

    var body: some Scene {
        // File ▸ New Window opens another, with a viewer of its own, so two scans can be shown side by side.
        WindowGroup("HoloRepository", id: MainWindow.id) {
            MainWindow(recents: recents, serverJobs: serverJobs, serverStatus: serverStatus)
                .frame(minWidth: 1000, minHeight: 640)
        }
        .defaultSize(width: 1500, height: 920)
        .commands {
            SidebarCommands() // View ▸ Show/Hide Sidebar, ⌃⌘S
            AppCommands()
        }

        Window("About HoloRepository", id: AboutWindow.id) {
            AboutView()
        }
        .commandsRemoved() // opened from the HoloRepository menu, so not listed in the Window menu
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)

        Window("HoloRepository Help", id: HelpWindow.id) {
            HelpView()
        }
        .commandsRemoved() // opened from the HoloRepository menu, so not listed in the Window menu
        .defaultSize(width: 640, height: 720)
        .restorationBehavior(.disabled)

        Window("Keyboard Shortcuts", id: ShortcutsWindow.id) {
            ShortcutsView()
        }
        .commandsRemoved() // opened from the HoloRepository menu, so not listed in the Window menu
        .defaultSize(width: 540, height: 780)
        .restorationBehavior(.disabled)

        Window("Browse Server", id: ServerBrowserView.windowID) {
            ServerBrowserView()
                .environment(serverBrowser)
        }
        .defaultSize(width: 560, height: 520)
        .restorationBehavior(.disabled)

        Settings {
            ServerSettingsView()
                .environment(serverStatus) // its Test Connection updates the sidebar's dot
        }
    }
}

/// One main window: its own model and viewer, with the shared lists.
struct MainWindow: View {
    static let id = "main"

    let recents: RecentScans
    let serverJobs: ServerJobs
    let serverStatus: ServerStatus
    /// Made once, when the window first appears. (Made in `init`, a new one, with its own web view,
    /// would be built every time SwiftUI re-creates this view, only to be thrown away.)
    @State private var model: AppModel?

    var body: some View {
        Group {
            if let model {
                ContentView()
                    .environment(model)
                    .environment(model.recents)
                    .environment(model.viewer)
                    .environment(model.serverJobs)
                    .environment(serverStatus)
                    .focusedSceneValue(\.appModel, model)
                    .background { FrontmostWindowTracker(model: model) }
            } else {
                Color.clear
            }
        }
        .onAppear {
            if model == nil { model = AppModel(recents: recents, serverJobs: serverJobs) }
            if let model { AppModel.windowOpened(model) } // counts as open from the start, before its window is known
            // Does nothing more if it is already running for another window. Not while the tests run: it would
            // check the server set in the user's own Settings.
            if !SavedLists.isRunningTests { serverStatus.start() }
        }
    }
}

extension FocusedValues {
    /// The model of the window in front, which the menus act on.
    @Entry var appModel: AppModel?
}

private struct AppCommands: Commands {
    /// Nil when no main window is in front (all closed, or the About, Help, Browse Server or Settings window is).
    @FocusedValue(\.appModel) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // The app's own menu (its name in bold): About first, then the guide and the shortcuts.
        CommandGroup(replacing: .appInfo) {
            Button("About HoloRepository") { openWindow(id: AboutWindow.id) }
            Button("HoloRepository Help") { openWindow(id: HelpWindow.id) }
            Button("Keyboard Shortcuts") { openWindow(id: ShortcutsWindow.id) }
                .keyboardShortcut("/")
        }
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: MainWindow.id) }
                .keyboardShortcut("n")
            Button("Open Scan…") {
                if let model {
                    model.showOpenPanel()
                } else if let target = AppModel.browseTarget {
                    // Browse Server, Help or Settings is in front: open it in the main window that was in front last.
                    target.bringWindowForward()
                    target.showOpenPanel()
                } else {
                    // No window to open it in: open one, which shows the Open panel once it's there.
                    AppModel.showOpenPanelInNextWindow = true
                    openWindow(id: MainWindow.id)
                }
            }
            .keyboardShortcut("o")
            .disabled((model ?? AppModel.browseTarget).map { !$0.canImport } ?? false)
            Divider()
            Button("Browse Server…") { openWindow(id: ServerBrowserView.windowID) }
                .keyboardShortcut("b", modifiers: [.command, .shift])
            // As on the toolbar: a scan already segmented shows its results rather than being sent again.
            Button(model?.segmentTitle ?? "Segment on Server…") { model?.segmentSelectedScan() }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(!(model?.canSegmentOrShowResults(model?.selectedScan) ?? false))
        }
        // Added to the standard View menu (a CommandMenu would create a second "View").
        CommandGroup(before: .toolbar) {
            ViewMenuItems(model: model)
        }
        // Help keeps only the search field macOS puts there (⌘?), which finds any menu item.
        CommandGroup(replacing: .help) {}
    }
}

/// The app's part of the View menu, for the window in front. Greyed out when no main window is in front.
private struct ViewMenuItems: View {
    let model: AppModel?

    var body: some View {
        let viewer = model?.viewer
        Group {
            ForEach(SliceLayout.allCases) { layout in
                Button(layout.title) { viewer?.setLayout(layout) }
                    .keyboardShortcut(layout.shortcut, modifiers: .command)
            }
            Divider()
            Menu("Mouse Tool") {
                ForEach(MouseTool.allCases) { tool in
                    Button(tool.title) { viewer?.setTool(tool) }
                        .keyboardShortcut(tool.shortcut, modifiers: [.command, .option])
                }
            }
            Menu("Look From") {
                ForEach(CameraView.allCases) { side in
                    Button(side.title) { viewer?.lookFrom(side) }
                        .keyboardShortcut(side.shortcut, modifiers: [.command, .control])
                }
            }
            .disabled(viewer?.status != .ready)
            Button(viewer?.showsColours == false ? "Show Colours" : "Show Without Colours") { viewer?.toggleColours() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(viewer?.loadedResult?.labelsFile == nil || viewer?.status != .ready)
            Divider()
            Button("Reset View") { viewer?.resetView() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Delete All Measurements") { viewer?.deleteAllMeasurements() }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(viewer?.measurements.isEmpty ?? true)
            Button(model?.showInspector == true ? "Hide Panel" : "Show Panel") { model?.showInspector.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
        }
        .disabled(model == nil)
        Divider()
    }
}

/// Asks before quitting while scans are being sent: quitting stops them, and a scan the server already has
/// in full would become a job there that this Mac never hears of.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Self.terminateReply(sending: ServerJobs.current?.uploadsInProgress ?? 0, quitAnyway: Self.askToQuit)
    }

    /// Quits at once with nothing being sent; otherwise only if `quitAnyway` (given how many are being sent) says so.
    static func terminateReply(sending: Int, quitAnyway: (Int) -> Bool) -> NSApplication.TerminateReply {
        guard sending > 0 else { return .terminateNow }
        return quitAnyway(sending) ? .terminateNow : .terminateCancel
    }

    private static func askToQuit(sending: Int) -> Bool {
        let alert = NSAlert()
        alert.messageText = sending == 1 ? "A scan is still being sent to the server" : "\(sending) scans are still being sent to the server"
        alert.informativeText = "Quitting stops sending. If the server already has the whole scan, it may make the job anyway, and this Mac won't know about it. Wait until it says it's in the queue, then quit."
        alert.addButton(withTitle: "Keep Sending")
        alert.addButton(withTitle: "Quit Anyway")
        return alert.runModal() == .alertSecondButtonReturn
    }
}
