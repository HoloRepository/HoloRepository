import SwiftUI

enum HelpWindow {
    static let id = "help"
}

/// HoloRepository ▸ HoloRepository Help: a short guide in plain words, and every keyboard shortcut.
struct HelpView: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("HoloRepository Help").font(.largeTitle.weight(.semibold))

                HelpSection(title: "Opening a scan", symbol: "folder") {
                    Tip("Choose **File ▸ Open Scan…** (⌘O) or the **Open…** button in the sidebar, or drag files onto the window. A scan is a NIfTI file (.nii or .nii.gz), DICOM files, or a folder of DICOM files.")
                    Tip("Every scan you open stays under **Unsegmented Scans** for next time, until you remove it or segment it. Only where it is is remembered: nothing is copied.")
                    Tip("**Drag** a scan or a job up or down in the sidebar to change the order, within its own list. The order is kept after you quit; a new one goes on top.")
                    Tip("**File ▸ New Window** (⌘N) opens another window, to look at two scans side by side.")
                }

                HelpSection(title: "Moving around", symbol: "hand.draw") {
                    Tip("**Scroll** over a slice to go through the slices. With the Pan tool, scrolling zooms instead.")
                    Tip("**Pinch** on the trackpad to zoom in and out.")
                    Tip("**Right-drag** (or two-finger click and drag) over a slice to change brightness and contrast. The sliders in the panel do the same.")
                    Tip("**Drag the 3D view** to turn it, and scroll over it to zoom. The **Look from** buttons in the panel turn it to face the front, back, sides, top or bottom.")
                    Tip("**Double-click the 3D view** to put the crosshair on the surface where you clicked.")
                    Tip("**Reset** (⇧⌘R) undoes the zoom, panning, turning and brightness.")
                }

                HelpSection(title: "Mouse tools", symbol: "cursorarrow") {
                    Tip("What dragging with the left button does on the slices. Dragging with the right button always changes brightness and contrast.")
                    Tip("**Point**: click to move the crosshair. The status bar shows where it is and the value there.", indent: true)
                    Tip("**Pan**: drag to move the image. In the 3D view it slides the model, so you can bring the part you zoomed into to the middle.", indent: true)
                    Tip("**Measure**: drag across the image to measure a distance. Every line is listed in the panel, where you can go to it or delete it.", indent: true)
                }

                HelpSection(title: "Finding the organs", symbol: "square.3.layers.3d") {
                    Tip("**Segment** (⇧⌘U) sends a CT scan to the HoloRepository server, which finds the organs in it. The job appears under **Segmented Scans** in the sidebar; select it when it's done. The scan then moves there, so it's never listed twice. **Show Without Colours** in the panel shows it as the plain scan.")
                    Tip("In the Segment sheet, **Also find** lists 12 add-ons in two groups: **Blood vessels and heart** and **Other structures**. The five marked * need a TotalSegmentator licence on the server, and are skipped without one.")
                    Tip("A scan is only sent once: after that, **Show Results** opens its job again. Removing a finished job asks how: **Remove from List** only takes it off this Mac's list (Browse Server… brings it back), and **Delete from Server…** deletes it there for everyone. A job added from Browse Server… can only be removed from the list. Every job in the sidebar can be selected, so the Delete key also stops sending a scan (after asking), or removes a job that failed. A job without results says what it is doing.")
                    Tip("The dot at the bottom of the sidebar shows whether the server answers: **green** when it does, **orange** when it can't be reached, grey while it checks. **Test Connection** in Settings updates it too. Hover over it for the reason, or click it to change the server in Settings.")
                    Tip("Give a scan or a job your own name with **Rename…** in the sidebar. A scan and its jobs share one name, everywhere in the app and on the server; the scan's files keep theirs. A job not finished yet gets the name on the server when it's done. Names can be at most 100 characters.")
                    Tip("**Browse Server…** (⇧⌘B, or the button at the bottom of the sidebar) lists every finished job on the server in Settings, newest first. Search it (⌘F), then double-click a job to add it to Segmented Scans and open it.")
                    Tip("**Point at an organ**, on a slice or in the 3D model, to see its name at the bottom of the view. It goes when the view changes, and comes back when you move the pointer.")
                    Tip("**Click an organ in the 3D model** to find it in the list on the right.")
                    Tip("In the list, click an organ to move the crosshair to it, untick it to hide it, and use its slider to make it see-through in 3D. Groups work the same way for everything in them. Right-click for **Show Only**.")
                }

                HelpSection(title: "Keyboard shortcuts", symbol: "keyboard") {
                    Tip("Every command's shortcut is shown next to it in the menus. **HoloRepository ▸ Keyboard Shortcuts** (⌘/) lists them all in one place, and **Help** (⌘?) searches the menus for any command.")
                    Button("Show Keyboard Shortcuts") { openWindow(id: ShortcutsWindow.id) }
                }
            }
            .padding(28)
            .frame(maxWidth: 640, alignment: .leading)
        }
    }
}

private struct HelpSection<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).font(.title3.weight(.semibold))
            content
        }
    }
}

/// One line of help. **Bold** marks the thing to do.
private struct Tip: View {
    let text: LocalizedStringKey
    var indent = false

    init(_ text: LocalizedStringKey, indent: Bool = false) {
        self.text = text
        self.indent = indent
    }

    var body: some View {
        Text(text)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, indent ? 16 : 0)
    }
}
