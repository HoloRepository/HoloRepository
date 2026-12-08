//
//  ServerScanViewerView.swift
//
//
//  Created by Ng Xin Ning on 03/12/2026.
//

import SwiftUI

/// The doctor's viewer for one server record: one large view with a switcher (Axial / Coronal / Sagittal / 3D).
///
/// 3D: downloads the coloured mesh and label map, splits the mesh into organs (`ServerMeshSplitter`, as the Windows
/// client does) and shows them with the Structures sheet, search-to-highlight and tap-to-name. If the organs can't
/// be separated, it shows the mesh as one whole model instead.
/// 2D: the first time a slice view is chosen, downloads the CT (it can be hundreds of MB, so not before) with its
/// progress, then shows it with the label map coloured over it and a slider to move through the slices.
/// Measure: on a slice, drag a line to measure a distance in mm (drawn by NiiVue on that slice).
struct ServerScanViewerView: View {
    let record: APIRecord

    private enum Phase: Equatable {
        case downloading
        case separating
        case organs
        case wholeModel
        case failed(String)
    }

    private enum SliceState: Equatable {
        case notStarted
        case unavailable
        case downloading(Double)
        case opening
        case failed(String)
    }

    @State private var bridge = ViewerBridge()
    @State private var phase: Phase = .downloading
    @State private var viewerModel: StudyViewerModel?
    @State private var view: ViewerView = .threeD
    @State private var sliceState: SliceState = .notStarted
    /// Bumped to (re)start loading the CT; the load is cancelled if the screen closes.
    @State private var sliceRequest = 0
    @State private var isShowingStructures = false
    @State private var isShowingQR = false
    @State private var isMeasuring = false
    /// This visit's measurements, drawn on the slices they were made on.
    @State private var measurements: [ViewerMeasurement] = []

    var body: some View {
        ZStack(alignment: .top) {
            Theme.viewerBackground
                .ignoresSafeArea()

            // Created straight away, so the page and NiiVue start while the files download.
            ModelWebView(bridge: bridge, accessibilityText: "\(record.title), \(view.displayName) view")
                .ignoresSafeArea()
                .overlay { view.isSlice ? AnyView(sliceStatus) : AnyView(modelStatus) }
                .safeAreaInset(edge: .bottom) { sliceSlider }

            header
        }
        // The viewer is always dark, whatever the phone's setting.
        .environment(\.colorScheme, .dark)
        .navigationTitle("Viewer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.viewerBackground, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isShowingQR = true
                } label: {
                    Label("Show QR to patient", systemImage: "qrcode")
                }
                .accessibilityHint("Shows a QR code the patient can scan to open this scan on their phone.")
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    isShowingStructures = true
                } label: {
                    Label("Structures", systemImage: "list.bullet")
                        .labelStyle(.titleAndIcon)
                }
                .disabled(viewerModel == nil || !isShowingModel)
                Spacer()
                Toggle(isOn: $isMeasuring) {
                    Label("Measure", systemImage: "ruler")
                        .labelStyle(.titleAndIcon)
                }
                .toggleStyle(.button)
                .disabled(!canAnnotate)
                .accessibilityHint(isMeasuring ? "Measuring: drag across the slice. Double-tap to stop."
                                               : "Drag across a slice to measure a distance in millimetres.")
                Spacer()
                Button {
                    bridge.resetView()
                } label: {
                    Label("Reset view", systemImage: "arrow.counterclockwise")
                        .labelStyle(.titleAndIcon)
                }
                .disabled(!isShowingModel)
            }
        }
        .toolbarColorScheme(.dark, for: .bottomBar)
        .sheet(isPresented: $isShowingStructures) {
            if let viewerModel {
                StructuresSheet(model: viewerModel)
                    .presentationDetents([.medium, .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                    .presentationBackground(Theme.card)
            }
        }
        .sheet(isPresented: $isShowingQR) {
            ShowQRSheet(record: record)
        }
        .onChange(of: selectedName) { _, name in
            if let name {
                AccessibilityNotification.Announcement(name).post()
            }
        }
        .onChange(of: view) { _, newView in
            bridge.setView(newView)
            if newView.isSlice && sliceState == .notStarted { sliceRequest += 1 }
            if !newView.isSlice { isMeasuring = false }
        }
        .onChange(of: isMeasuring) { _, measuring in
            bridge.setTool(measuring ? .measure : .none)
        }
        .onChange(of: bridge.slicesLoaded) { _, loaded in
            if loaded { bridge.setMeasurements(measurements) }
            #if DEBUG
            if loaded { runDemoMeasure() }
            #endif
        }
        .onAppear {
            bridge.onMeasured = { measurement in
                measurements.append(measurement)
                AccessibilityNotification.Announcement("Measured \(measurement.distance.formatted()) millimetres").post()
            }
        }
        .task { await load() }
        .task(id: sliceRequest) {
            if sliceRequest > 0 { await loadSlices() }
        }
    }

    // MARK: State

    /// Measuring and pins work on a slice with the CT showing.
    private var canAnnotate: Bool {
        view.isSlice && bridge.slicesLoaded && bridge.slicesError == nil
    }

    private var isShowingModel: Bool {
        (phase == .organs || phase == .wholeModel) && bridge.loadedCaseID == record.id && bridge.loadError == nil
    }

    /// The highlighted structure's name, else the one last tapped.
    private var selectedName: String? {
        viewerModel?.highlightedStructure?.name ?? viewerModel?.tappedStructureName
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: Theme.Spacing.s) {
            VStack(spacing: Theme.Spacing.xs) {
                Text(record.title)
                    .font(.headline)
                    .monospacedDigit()
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, Theme.Spacing.m)
            .accessibilityElement(children: .combine)

            Picker("View", selection: $view) {
                ForEach(ViewerView.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, Theme.Spacing.m)
            .disabled(!isShowingModel)

            if isMeasuring {
                measuringCapsule
            } else {
                selectedCapsule
            }
        }
        .padding(.top, Theme.Spacing.s)
        .animation(.default, value: selectedName)
    }

    @ViewBuilder
    private var selectedCapsule: some View {
        if let highlighted = viewerModel?.highlightedStructure {
            HStack(spacing: Theme.Spacing.xs) {
                Text(highlighted.name)
                    .font(.subheadline.weight(.semibold))
                Button {
                    viewerModel?.highlight(nil)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Stop highlighting \(highlighted.name)")
            }
            .padding(.leading, Theme.Spacing.m)
            .background(.ultraThinMaterial, in: Capsule())
            .transition(.opacity)
        } else if let name = viewerModel?.tappedStructureName {
            Text(name)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.vertical, Theme.Spacing.xs)
                .background(.ultraThinMaterial, in: Capsule())
                .accessibilityLabel("Selected structure: \(name)")
                .transition(.opacity)
        }
    }

    private var measuringCapsule: some View {
        let text = measurements.last.map { "Last: \($0.distance.formatted(.number.precision(.fractionLength(1)))) mm · drag to measure again" }
            ?? "Drag across the slice to measure"
        return Text(text)
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.xs)
            .background(.ultraThinMaterial, in: Capsule())
            .accessibilityLabel(text)
    }

    private var subtitle: String {
        switch phase {
        case .organs:
            let count = viewerModel?.studyModel.structures.count ?? 0
            return "From the HoloRepository server · \(count) \(count == 1 ? "structure" : "structures")"
        case .wholeModel:
            return "From the HoloRepository server · whole model (organs couldn't be separated)"
        default:
            return "From the HoloRepository server"
        }
    }

    // MARK: Status overlays

    @ViewBuilder
    private var modelStatus: some View {
        if case .failed(let message) = phase {
            failure("Can't show this scan", message) { Task { await load() } }
        } else if let error = bridge.loadError, phase == .organs || phase == .wholeModel {
            failure("Can't show this scan", error) { Task { await load() } }
        } else if phase == .downloading {
            ProgressView("Downloading 3D model…")
        } else if phase == .separating {
            ProgressView("Separating organs…")
        } else if bridge.loadedCaseID != record.id {
            ProgressView("Loading 3D model…")
        }
    }

    @ViewBuilder
    private var sliceStatus: some View {
        if let error = bridge.slicesError {
            failure("Can't show the CT", error) { restartSlices() }
        } else if bridge.slicesLoaded {
            EmptyView()
        } else {
            switch sliceState {
            case .notStarted, .opening:
                ProgressView("Opening the CT…")
            case .downloading(let fraction):
                VStack(spacing: Theme.Spacing.s) {
                    ProgressView(value: fraction)
                        .frame(maxWidth: 240)
                    Text("Downloading the CT… \(fraction.formatted(.percent.precision(.fractionLength(0))))")
                        .font(.headline)
                        .monospacedDigit()
                    Text("CT scans can be hundreds of MB. Use Wi-Fi if you can. The 3D view works meanwhile.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(Theme.Spacing.l)
                .accessibilityElement(children: .combine)
            case .unavailable:
                ContentUnavailableView("No CT for this scan", systemImage: "square.stack.3d.up.slash",
                                       description: Text("The server has no CT file for this record, so only the 3D view is available."))
                    .background(Theme.viewerBackground)
            case .failed(let message):
                failure("Can't download the CT", message) { restartSlices() }
            }
        }
    }

    private func failure(_ title: String, _ message: String, retry: @escaping () -> Void) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Try again", action: retry)
                .buttonStyle(.borderedProminent)
        }
        .background(Theme.viewerBackground)
    }

    @ViewBuilder
    private var sliceSlider: some View {
        if view.isSlice && bridge.slicesLoaded {
            HStack(spacing: Theme.Spacing.s) {
                Image(systemName: "square.stack.3d.up")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Slider(value: Binding(get: { bridge.slicePosition }, set: { bridge.setSlicePosition($0) }), in: 0...1)
                    .accessibilityLabel("\(view.displayName) slice")
                    .accessibilityValue(bridge.slicePosition.formatted(.percent.precision(.fractionLength(0))))
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.s)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.button))
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.bottom, Theme.Spacing.s)
        }
    }

    // MARK: Loading

    private func load() async {
        phase = .downloading
        viewerModel = nil
        sliceState = .notStarted
        guard let client = HoloServerSettings.client else {
            phase = .failed(HoloServerError.invalidAddress.localizedDescription)
            return
        }
        let content: ServerScanContent
        do {
            content = try await ServerScanLoader.load(record, using: client) { phase = .separating }
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }

        switch content {
        case .organs(let organs):
            let model = StudyViewerModel(studyModel: organs.studyModel, region: "", bridge: bridge,
                                         meshNames: organs.meshNames, labelValues: organs.labelValues)
            viewerModel = model
            phase = .organs
            model.loadInViewer()
        case .wholeModel(let meshName):
            phase = .wholeModel
            bridge.loadServerMesh(caseID: record.id, meshName: meshName)
        }
        // A new case starts in the page's current view; reload the CT if a slice view is showing.
        bridge.setView(view)
        if view.isSlice { sliceRequest += 1 }

        #if DEBUG
        // Debug builds: -demoView axial|coronal|sagittal starts in that view; -demoHighlight <label name>
        // highlights that structure.
        if let demo = UserDefaults.standard.string(forKey: "demoView").flatMap(ViewerView.init(rawValue:)) {
            view = demo
        }
        if let id = UserDefaults.standard.string(forKey: "demoHighlight"),
           let structure = viewerModel?.studyModel.structures.first(where: { $0.id == id }) {
            viewerModel?.highlight(structure)
        }
        #endif
    }

    #if DEBUG
    /// Debug builds: -demoMeasure YES turns Measure on once the CT shows and drags a line across the slice, as a
    /// finger would (the Simulator can't drag from the command line).
    private func runDemoMeasure() {
        guard UserDefaults.standard.bool(forKey: "demoMeasure") else { return }
        isMeasuring = true
        bridge.debugRun("""
        (function () {
          var layer = document.getElementById("measure"), r = layer.getBoundingClientRect();
          function fire(type, fx, fy) {
            layer.dispatchEvent(new PointerEvent(type, { pointerId: 7, bubbles: true, isPrimary: true,
              clientX: r.left + r.width * fx, clientY: r.top + r.height * fy }));
          }
          setTimeout(function () {
            fire("pointerdown", 0.25, 0.45); fire("pointermove", 0.45, 0.5); fire("pointermove", 0.65, 0.55);
            fire("pointerup", 0.65, 0.55);
          }, 1500);
        })();
        """)
    }
    #endif

    private func restartSlices() {
        sliceState = .notStarted
        sliceRequest += 1
    }

    /// Downloads the CT (and, if the organs were separated, uses the label map already downloaded) and hands both
    /// to the page.
    private func loadSlices() async {
        guard let ctFile = record.ct else {
            sliceState = .unavailable
            return
        }
        guard let client = HoloServerSettings.client else {
            sliceState = .failed(HoloServerError.invalidAddress.localizedDescription)
            return
        }
        let progress = DownloadProgressBox()
        sliceState = .downloading(0)
        let watcher = Task {
            while !Task.isCancelled {
                if case .downloading = sliceState { sliceState = .downloading(progress.value) }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { watcher.cancel() }
        do {
            let ctName = try await ServerFileCache.file(ctFile, extension: "nii", using: client) { progress.value = $0 }
            var labelsName: String?
            if let viewerModel, let labelMap = record.labelMap {
                labelsName = try await ServerFileCache.file(labelMap, extension: "nii", using: client)
                sliceState = .opening
                bridge.loadSlices(ctName: ctName, labelsName: labelsName, labelValues: viewerModel.labelValues)
            } else {
                sliceState = .opening
                bridge.loadSlices(ctName: ctName, labelsName: nil, labelValues: [:])
            }
        } catch is CancellationError {
            sliceState = .notStarted
        } catch {
            sliceState = .failed(error.localizedDescription)
        }
    }
}

/// The latest download progress, written from URLSession's thread and read on the main thread.
private nonisolated final class DownloadProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0.0

    var value: Double {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
