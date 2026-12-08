import SwiftUI

/// App entry point. Owns the app model and injects it (and its parts) into the view tree.
///
/// - `RecentScans`: scans kept for quick access (bookmarks to their files, never copies).
/// - `ViewerController`: drives the NiiVue viewer that runs inside a WKWebView.
/// - `ServerJobs`: scans sent to the HoloRepository server for segmentation.
/// - `AppModel`: ties them together (opening files, Recent scans, sending scans).
@main
struct HoloRepository2027App: App {
    @State private var model = AppModel()

    var body: some Scene {
        // One window only: there is a single viewer (one WKWebView), and a view can only be
        // shown in one place. With several windows or tabs, the others would go blank.
        Window("HoloRepository2027", id: MainWindow.id) {
            ContentView()
                .environment(model)
                .environment(model.recents)
                .environment(model.viewer)
                .environment(model.serverJobs)
                .frame(minWidth: 1000, minHeight: 640)
        }
        .defaultSize(width: 1500, height: 920)
        .commands { AppCommands(model: model) }

        Settings {
            ServerSettingsView()
        }
    }
}

enum MainWindow {
    static let id = "main"
}

private struct AppCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open Scan…") {
                openWindow(id: MainWindow.id) // brings the window back if it was closed
                model.showOpenPanel()
            }
            .keyboardShortcut("o")
            .disabled(!model.canImport)
            Button("Add to Recent Scans") {
                if let scan = model.selectedScan { model.addToRecents(scan) }
            }
            .keyboardShortcut("s")
            .disabled(model.selectedScan?.isRecent ?? true)
            Divider()
            Button("Segment on Server…") { model.segmentSelectedScan() }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(!model.canSegment(model.selectedScan))
        }
        // Added to the standard View menu (a CommandMenu would create a second "View").
        CommandGroup(before: .toolbar) {
            ForEach(SliceLayout.allCases) { layout in
                Button(layout.title) { model.viewer.setLayout(layout) }
                    .keyboardShortcut(layout.shortcut, modifiers: .command)
            }
            Divider()
            Button("Reset View") { model.viewer.resetView() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Delete All Measurements") { model.viewer.deleteAllMeasurements() }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(model.viewer.measurements.isEmpty)
            Divider()
        }
    }
}
