import SwiftUI

enum ShortcutsWindow {
    static let id = "shortcuts"
}

/// HoloRepository ▸ Keyboard Shortcuts: every shortcut in the app, grouped by what it's for.
struct ShortcutsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Keyboard Shortcuts").font(.title.weight(.semibold))
                ForEach(Self.groups, id: \.title) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Label(group.title, systemImage: group.symbol).font(.headline)
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                            ForEach(group.shortcuts, id: \.what) { shortcut in
                                GridRow {
                                    Text(shortcut.keys)
                                        .font(.body.monospaced())
                                        .foregroundStyle(.secondary)
                                        .frame(minWidth: 70, alignment: .trailing)
                                        .gridColumnAlignment(.trailing)
                                    Text(shortcut.what)
                                }
                            }
                        }
                    }
                }
                Text("The same shortcuts are shown next to each command in the menus.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    struct Shortcut {
        let keys: String
        let what: String
    }

    struct Group {
        let title: String
        let symbol: String
        let shortcuts: [Shortcut]
    }

    /// Built from the same lists the menus use, so a renamed layout, tool or side shows up here too.
    static var groups: [Group] {
        [
            Group(title: "Scans and jobs", symbol: "folder", shortcuts: [
                Shortcut(keys: "⌘O", what: "Open a scan"),
                Shortcut(keys: "⇧⌘U", what: "Send the scan to the server (Segment), or show its results if it was segmented"),
                Shortcut(keys: "⇧⌘B", what: "Browse the jobs on the server"),
                Shortcut(keys: "⌘F", what: "Search the jobs on the server (in the Browse Server window)"),
                Shortcut(keys: "⌫", what: "In the sidebar: remove the selected scan from Unsegmented Scans, or the selected job (a finished one asks whether to remove it from the list or delete it from the server; one being sent asks before it stops)"),
            ]),
            Group(title: "Layout", symbol: "square.grid.2x2", shortcuts: SliceLayout.allCases.map { layout in
                Shortcut(keys: "⌘\(layout.shortcut.character)", what: layout.title)
            }),
            Group(title: "Mouse tool", symbol: "cursorarrow", shortcuts: MouseTool.allCases.map { tool in
                Shortcut(keys: "⌥⌘\(tool.shortcut.character)", what: tool.title)
            }),
            Group(title: "3D view: look from", symbol: "cube", shortcuts: CameraView.allCases.map { side in
                Shortcut(keys: "⌃⌘\(side.shortcut.character)", what: side.title)
            }),
            Group(title: "View", symbol: "eye", shortcuts: [
                Shortcut(keys: "⇧⌘R", what: "Reset the view (zoom, panning, turning, brightness)"),
                Shortcut(keys: "⌥⌘C", what: "Show segmented results without colours (the plain scan), or with them again"),
                Shortcut(keys: "⇧⌘⌫", what: "Delete all measurements"),
                Shortcut(keys: "⌥⌘I", what: "Show or hide the panel on the right"),
                Shortcut(keys: "⌃⌘S", what: "Show or hide the sidebar"),
                Shortcut(keys: "⌃⌘F", what: "Full screen"),
            ]),
            Group(title: "Windows and the app", symbol: "macwindow.on.rectangle", shortcuts: [
                Shortcut(keys: "⌘N", what: "New window"),
                Shortcut(keys: "⌘W", what: "Close the window"),
                Shortcut(keys: "⌘M", what: "Minimise the window"),
                Shortcut(keys: "⌘,", what: "Settings (the server's address)"),
                Shortcut(keys: "⌘?", what: "Search the menus (Help)"),
                Shortcut(keys: "⌘/", what: "These shortcuts"),
                Shortcut(keys: "⌘Q", what: "Quit"),
            ]),
        ]
    }
}
