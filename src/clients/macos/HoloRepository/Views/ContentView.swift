import SwiftUI

/// Main window: scans on the left, viewer in the middle, inspector on the right.
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(ViewerController.self) private var viewer

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                // Wide enough for the server's name and Browse Server… at the bottom.
                .navigationSplitViewColumnWidth(min: 250, ideal: 250, max: 400)
        } detail: {
            ViewerPane()
                .inspector(isPresented: $model.showInspector) {
                    InspectorView()
                        .inspectorColumnWidth(min: 270, ideal: 300, max: 400)
                }
        }
        .toolbar { MainToolbar() }
        .onChange(of: viewer.isShowingSomething) { _, showing in
            if showing { model.showInspector = true }
        }
        .background { SharedListsWatcher() }
        .onAppear {
            model.openWaitingRecords()
            model.showWaitingMessage()
            if AppModel.showOpenPanelInNextWindow {
                AppModel.showOpenPanelInNextWindow = false
                // Once the window is on screen, so the panel opens in front of it.
                DispatchQueue.main.async { model.showOpenPanel() }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            // Refused, so it visibly bounces back, while another import is running or being chosen from.
            guard model.canImport else { return false }
            model.importItems(urls)
            return true
        }
        .sheet(item: $model.importChoice, onDismiss: model.finishChoice) { result in
            ScanPickerSheet(result: result)
        }
        .sheet(item: $model.scanToSegment) { scan in
            SendToServerSheet(scan: scan)
        }
        // Once one is closed, the next kept while no window was open is shown.
        .onChange(of: model.message == nil && model.undeletedJob == nil) { _, free in
            if free { model.showWaitingMessage() }
        }
        .alert(item: $model.message) { message in
            Alert(title: Text(message.title), message: Text(message.detail))
        }
    }
}

/// Tells the window when another window removed, renamed or added what it shows. A view of its own, so the
/// lists changing (upload progress, status checks every few seconds) only redraws this, not the whole window.
private struct SharedListsWatcher: View {
    @Environment(AppModel.self) private var model
    @Environment(RecentScans.self) private var recents
    @Environment(ServerJobs.self) private var serverJobs

    var body: some View {
        Color.clear
            .onChange(of: recents.scans.map { [$0.id.uuidString, $0.name, $0.contentID ?? ""] }) { model.listsChanged() }
            .onChange(of: serverJobs.jobs.map { [$0.id.uuidString, $0.displayName, $0.hasResults ? "results" : ""] }) { model.listsChanged() }
    }
}

extension ImportResult: Identifiable {
    var id: [Scan.ID] { scans.map(\.id) }
}

private struct ViewerPane: View {
    @Environment(AppModel.self) private var model
    @Environment(ViewerController.self) private var viewer

    var body: some View {
        VStack(spacing: 0) {
            ViewerControlBar()
            Divider()
            ZStack {
                NiiVueView(controller: viewer)
                overlay
            }
            Divider()
            StatusBar()
        }
        .navigationTitle(viewer.loadedScan?.name ?? viewer.loadedResult?.displayName ?? "HoloRepository")
        .navigationSubtitle(subtitle)
    }

    private var subtitle: String {
        if let scan = viewer.loadedScan { return "\(scan.format.title) · \(scan.summary)" }
        if viewer.loadedResult != nil {
            let found = viewer.organs.count
            return viewer.status == .ready ? "Server results · \(found) \(found == 1 ? "structure" : "structures") found" : "Server results"
        }
        return ""
    }

    @ViewBuilder private var overlay: some View {
        if let scan = model.selectedScan, scan.id == model.notFoundScanID {
            ScanNotFoundView(scan: scan)
        } else if let job = model.selectedJob, !job.hasResults, viewer.loadedResult == nil, !viewer.startFailed {
            JobStatusView(job: job)
        } else {
            statusOverlay
        }
    }

    @ViewBuilder private var statusOverlay: some View {
        switch viewer.status {
        case .starting:
            ProgressView("Starting viewer…").padding().background(.regularMaterial, in: .rect(cornerRadius: 10))
        case .idle where !viewer.isShowingSomething:
            WelcomeView()
        case .loading(let message):
            ProgressView(message).padding().background(.regularMaterial, in: .rect(cornerRadius: 10))
        case .failed(let message):
            ContentUnavailableView {
                Label(viewer.startFailed ? "The viewer couldn't start"
                        : viewer.loadedResult != nil ? "Couldn't show these results" : "Couldn't show this scan",
                      systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                HStack {
                    Button("Try Again") { model.retrySelected() }
                    // The results need the server; the scan itself is on this Mac.
                    if let job = viewer.loadedResult, model.localScan(for: job) != nil {
                        Button("Show Scan from This Mac") { model.showOriginalScan(of: job) }
                            .help("Show the scan as it is on this Mac, without the server")
                    }
                }
                .fixedSize() // each button as wide as its own text, inside the box
            }
            .padding().background(.regularMaterial, in: .rect(cornerRadius: 10))
            // Results that can't be shown may be of a job deleted on the server: if so, it leaves the list.
            .task(id: message) {
                if let job = viewer.loadedResult { await model.resultsFailed(job) }
            }
            .frame(maxWidth: 480)
        default:
            EmptyView()
        }
    }
}

/// Shown for a selected job that has no results yet: what it is doing, or why it failed.
struct JobStatusView: View {
    let job: ServerJob

    static func title(for job: ServerJob) -> String {
        switch job.state {
        case .uploading: "Sending to the server"
        case .inQueue: "Waiting in the server's queue"
        case .inProgress: "Being segmented"
        case .failed: "Couldn't be segmented"
        case .done: "Getting the results"
        }
    }

    var body: some View {
        ContentUnavailableView {
            Label(Self.title(for: job), systemImage: job.isActive || job.state == .done ? "hourglass" : "exclamationmark.triangle")
        } description: {
            // Counts down between status checks, as in the sidebar.
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text("“\(job.displayName)”\n" + ServerJobRow(job: job).statusText(now: context.date))
            }
        }
        .padding()
        .background(.regularMaterial, in: .rect(cornerRadius: 10))
        .frame(maxWidth: 480)
        .environment(\.colorScheme, .dark)
    }
}

/// Shown when the selected Recent scan's files can't be found.
private struct ScanNotFoundView: View {
    @Environment(AppModel.self) private var model
    let scan: Scan

    var body: some View {
        ContentUnavailableView {
            Label("Scan not found", systemImage: "questionmark.folder")
        } description: {
            Text("“\(scan.name)” is no longer where it was. It may have been moved, renamed or deleted, or its drive isn't connected.")
        } actions: {
            HStack {
                Button("Try Again") { model.retrySelected() }
                    .help("Look for the scan's files again, for example after reconnecting its drive")
                // Not for a segmented job's original scan: it isn't listed, and removing it would only lose
                // the job's Show Original Scan.
                if model.unsegmentedScans.contains(where: { $0.id == scan.id }) {
                    Button("Remove from List") { model.removeFromRecents(scan) }
                        .help("Remove from Unsegmented Scans. The scan's files are not touched.")
                }
            }
            .fixedSize() // each button as wide as its own text, inside the box
        }
        .padding()
        .background(.regularMaterial, in: .rect(cornerRadius: 10))
        .frame(maxWidth: 480)
        .environment(\.colorScheme, .dark)
    }
}

/// Shown when no scan is open.
private struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "cube.transparent").font(.system(size: 48)).foregroundStyle(.secondary)
            Text("Open a scan to get started").font(.title2.weight(.semibold))
            Text("NIfTI (.nii, .nii.gz) files, DICOM (.dcm) files, or a folder with a DICOM series.\nYou can also drag files onto this window.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button {
                model.showOpenPanel()
            } label: {
                Label("Browse This Mac…", systemImage: "folder")
                    .padding(.horizontal, 6)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(!model.canImport)
            if model.isImporting { ProgressView("Looking for scans…").controlSize(.small) }
        }
        .padding(30)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
        .environment(\.colorScheme, .dark)
    }
}

private struct StatusBar: View {
    @Environment(ViewerController.self) private var viewer

    var body: some View {
        HStack(spacing: 16) {
            if let c = viewer.windowCenter, let w = viewer.windowWidth {
                Label("Level \(viewer.windowNumber(c))  Width \(viewer.windowNumber(w))", systemImage: "circle.lefthalf.filled")
                    .help("Current brightness (level) and contrast (width)")
            }
            if !viewer.sliceText.isEmpty {
                Text(viewer.sliceText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .help("The slice the crosshair is on, and how many slices there are. Scroll over a view to move through them (with the Pan tool, scrolling zooms instead).")
            }
            if !viewer.volumeInfo.isEmpty {
                Text(viewer.volumeInfo)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1) // the first to give way when the window is narrow
            }
            Spacer()
            Text(viewer.locationText).monospacedDigit().lineLimit(1).truncationMode(.head)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }
}

private struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model
    /// Read so the Segment button is redrawn when the server changes: Show Results only counts jobs on it.
    @AppStorage(ServerSettings.addressKey) private var serverAddress = ServerClient.defaultAddress

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if let scan = model.selectedScan {
                let problem = model.whyCantSegment(scan)
                // Sent before and done: the button shows those results rather than sending it again.
                let done = model.existingJob(for: scan)?.state == .done
                Button {
                    model.segmentSelectedScan()
                } label: {
                    Label(done ? "Show Results" : "Segment", systemImage: "square.3.layers.3d").labelStyle(.titleAndIcon)
                }
                .disabled(!model.canSegmentOrShowResults(scan))
                .id(serverAddress)
                .help(done ? "This scan was already segmented: show its results from the server (⇧⌘U)"
                           : problem ?? "Send this scan to the HoloRepository server to find its organs (⇧⌘U)")
            }
            Button {
                model.showInspector.toggle()
            } label: {
                Label(model.showInspector ? "Hide Panel" : "Show Panel", systemImage: "sidebar.right").labelStyle(.titleAndIcon)
            }
            .help("Show or hide the panel with scan details and 3D options (⌥⌘I)")
        }
    }
}
