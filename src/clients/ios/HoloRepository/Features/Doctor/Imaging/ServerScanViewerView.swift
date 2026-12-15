//
//  ServerScanViewerView.swift
//
//
//  Created by Ng Xin Ning on 03/12/2026.
//

import SwiftUI

/// The doctor's viewer for one server record: one large view with a switcher (Axial / Coronal / Sagittal / 3D).
///
/// 3D: downloads the textured mesh, cuts it into organs with the record's `mesh_parts` (`ServerOrgans`) and shows
/// them with the Structures sheet, search-to-highlight and tap-to-name. If the record has no mesh parts (older
/// jobs), it shows the mesh as one whole model instead.
/// 2D: the first time a slice view is chosen, downloads the CT (it can be hundreds of MB, so not before) with its
/// progress, then shows it with the label map coloured over it and a slider to move through the slices.
/// Measure: on a slice, drag a line to measure a distance in mm (drawn by NiiVue on that slice).
/// Pin: on a slice, adds a numbered pin with a short note at the crosshair. Pins and measurements are saved on this
/// phone only (`ScanAnnotationsStore`) and come back when the scan is opened again.
struct ServerScanViewerView: View {
    let record: APIRecord
    /// The server the record is on.
    let serverAddress: String

    init(record: APIRecord, serverAddress: String) {
        self.record = record
        self.serverAddress = serverAddress
        _annotations = State(initialValue: ScanAnnotationsStore(recordID: record.id))
    }

    /// The pin sheet: a new pin at the crosshair, or an existing one.
    private enum PinEditor: Identifiable {
        case new(mm: [Double], view: ViewerView, structureID: String?)
        case edit(ScanPin)

        var id: String {
            switch self {
            case .new: "new"
            case .edit(let pin): pin.id.uuidString
            }
        }
    }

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
    /// The last distance measured on this visit, shown while measuring.
    @State private var lastMeasured: ViewerMeasurement?
    @State private var annotations: ScanAnnotationsStore
    @State private var pinEditor: PinEditor?
    @State private var isShowingAnnotations = false
    /// A point to show once the CT is loaded (from the pins and measurements list), with its exact slice if known.
    @State private var pendingGoTo: (mm: [Double], slicePosition: Double?)?
    /// The name given with Rename on this visit (the list picks it up from the server when the viewer closes).
    @State private var windowPreset: WindowPreset = .softTissue
    /// Organs coloured in on the slices; off shows the plain CT.
    @State private var showsColours = true
    @State private var renamedTo: String?
    @State private var isRenaming = false
    @State private var newName = ""
    @State private var isSavingName = false
    @State private var renameError: String?

    /// The record with the name given on this visit, if any.
    private var shown: APIRecord {
        var shown = record
        if let renamedTo { shown.name = renamedTo }
        return shown
    }

    var body: some View {
        ZStack(alignment: .top) {
            Theme.viewerBackground
                .ignoresSafeArea()

            // Created straight away, so the page and NiiVue start while the files download.
            ModelWebView(bridge: bridge, accessibilityText: "\(shown.title), \(view.displayName) view")
                .ignoresSafeArea()
                .overlay { view.needsCT ? AnyView(sliceStatus) : AnyView(modelStatus) }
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
                    newName = shown.name ?? ""
                    isRenaming = true
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                .disabled(isSavingName)
                .accessibilityHint("Renames the scan on the server, for everyone using it.")
            }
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
                }
                .disabled(viewerModel == nil || !isShowingModel)
                Spacer()
                Toggle(isOn: $isMeasuring) {
                    Label("Measure", systemImage: "ruler")
                }
                .toggleStyle(.button)
                .disabled(!canAnnotate)
                .accessibilityHint(isMeasuring ? "Measuring: drag across the slice. Double-tap to stop."
                                               : "On a slice, drag to measure a distance in millimetres.")
                Spacer()
                Button {
                    addPin()
                } label: {
                    Label("Add pin", systemImage: "mappin.and.ellipse")
                }
                .disabled(!canAnnotate || bridge.crosshairMM == nil)
                .accessibilityHint("Adds a pin with a note where the crosshair is. Tap the slice to move the crosshair.")
                Spacer()
                Button {
                    isShowingAnnotations = true
                } label: {
                    Label("Pins and measurements", systemImage: "list.number")
                }
                .disabled(!isShowingModel)
                Spacer()
                displayMenu
                Spacer()
                Button {
                    bridge.resetView()
                } label: {
                    Label("Reset view", systemImage: "arrow.counterclockwise")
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
            ShowQRSheet(record: shown, serverAddress: serverAddress)
        }
        .alert("Rename scan", isPresented: $isRenaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { Task { await rename() } }
                .disabled(APIRecord.validName(newName) == nil || newName == shown.name)
        } message: {
            Text("Everyone using this server sees the new name. Up to \(APIRecord.maxNameLength) characters.")
        }
        .alert("Can't rename this scan", isPresented: Binding(get: { renameError != nil },
                                                              set: { if !$0 { renameError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(renameError ?? "")
        }
        .sheet(item: $pinEditor) { editor in
            pinSheet(editor)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isShowingAnnotations) {
            AnnotationsSheet(store: annotations, structureName: structureName(for:),
                             showPin: { show($0) },
                             editPin: { pin in
                                 isShowingAnnotations = false
                                 pinEditor = .edit(pin)
                             },
                             showMeasurement: { show($0) })
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationBackground(Theme.card)
        }
        // Tapping a structure in 3D finds it in the Structures list.
        .onChange(of: bridge.tapCount) { _, _ in
            guard view == .threeD, let id = bridge.tappedStructureID, let viewerModel,
                  viewerModel.studyModel.structures.contains(where: { $0.id == id }) else { return }
            viewerModel.focusedID = id
            isShowingStructures = true
        }
        .onChange(of: selectedName) { _, name in
            if let name {
                AccessibilityNotification.Announcement(name).post()
            }
        }
        .onChange(of: view) { _, newView in
            bridge.setView(newView)
            if newView.needsCT && sliceState == .notStarted { sliceRequest += 1 }
            if !newView.isSlice { isMeasuring = false }
        }
        .onChange(of: windowPreset) { _, preset in
            bridge.setWindow(preset)
        }
        .onChange(of: showsColours) { _, shows in
            bridge.setLabelOpacity(shows ? nil : 0)
        }
        .onChange(of: isMeasuring) { _, measuring in
            bridge.setTool(measuring ? .measure : .none)
        }
        .onChange(of: bridge.slicesLoaded) { _, loaded in
            if loaded {
                bridge.setMeasurements(annotations.measurements.map(\.line))
                applyPendingGoTo()
            }
            #if DEBUG
            if loaded { runDemoMeasure() }
            if loaded { Task { await addDemoPin() } }
            #endif
        }
        .onChange(of: annotations.pins) { _, _ in
            bridge.setPins(viewerPins)
        }
        .onChange(of: annotations.measurements) { _, measurements in
            if bridge.slicesLoaded { bridge.setMeasurements(measurements.map(\.line)) }
        }
        .onAppear {
            bridge.onMeasured = { measurement in
                lastMeasured = measurement
                annotations.addMeasurement(measurement, view: view)
                AccessibilityNotification.Announcement("Measured \(measurement.distance.formatted()) millimetres").post()
            }
            bridge.onPinTapped = { id in
                if let pin = annotations.pin(id: id) { pinEditor = .edit(pin) }
            }
        }
        .task { await load() }
        .task(id: sliceRequest) {
            if sliceRequest > 0 { await loadSlices() }
        }
    }

    // MARK: Display

    /// Brightness and contrast, the organ colours on the slices, and which side the 3D model is seen from.
    private var displayMenu: some View {
        Menu {
            if view.needsCT {
                Picker("Brightness and contrast", selection: $windowPreset) {
                    ForEach(WindowPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .pickerStyle(.menu)
                Toggle("Organ colours", isOn: $showsColours)
            }
            if view.showsModel {
                Section("Look from") {
                    ForEach(CameraSide.allCases) { side in
                        Button(side.displayName, systemImage: side.systemImage) {
                            bridge.setCamera(side)
                            AccessibilityNotification.Announcement("Looking from \(side.spokenName)").post()
                        }
                        .accessibilityLabel("Look from \(side.spokenName)")
                    }
                }
            }
        } label: {
            Label("Display", systemImage: "slider.horizontal.3")
        }
        .disabled(!isShowingModel)
        .accessibilityHint(view.needsCT ? "Brightness and contrast, and the organ colours on the slices."
                                        : "Turns the 3D model to look from one side.")
    }

    // MARK: Rename

    /// `PATCH /records/{id}` on the scan's server.
    private func rename() async {
        guard let name = APIRecord.validName(newName) else { return }
        guard let url = HoloServerSettings.url(from: serverAddress) else {
            renameError = HoloServerError.invalidAddress.localizedDescription
            return
        }
        isSavingName = true
        defer { isSavingName = false }
        do {
            try await HoloServerClient(baseURL: url).rename(id: record.id, to: name)
            renamedTo = name
            AccessibilityNotification.Announcement("Renamed to \(name)").post()
        } catch {
            renameError = error.localizedDescription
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
                Text(shown.title)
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
                        .accessibilityLabel(option.spokenName)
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
        let text = lastMeasured.map { "Last: \($0.distance.formatted(.number.precision(.fractionLength(1)))) mm · drag to measure again" }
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
        guard let client = HoloServerSettings.url(from: serverAddress).map({ HoloServerClient(baseURL: $0) }) else {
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
                                         meshNames: organs.meshNames, labelValues: organs.labelValues,
                                         texturedIDs: Set(organs.texturedIDs))
            viewerModel = model
            phase = .organs
            model.loadInViewer()
        case .wholeModel(let meshName):
            phase = .wholeModel
            bridge.loadServerMesh(caseID: record.id, meshName: meshName)
        }
        // Pins saved on this phone for this scan (the page clears them when a case loads).
        bridge.setPins(viewerPins)
        // A new case starts in the page's current view; reload the CT if a slice view is showing.
        bridge.setView(view)
        if view.needsCT { sliceRequest += 1 }
        bridge.setWindow(windowPreset)
        bridge.setLabelOpacity(showsColours ? nil : 0)

        #if DEBUG
        // Debug builds: -demoView axial|coronal|sagittal|3d|all starts in that view; -demoHighlight <label name>
        // highlights that structure; -demoWindow softTissue|lung|bone|brain|liver, -demoColours NO and
        // -demoCamera front|back|left|right|top|bottom set the Display menu's choices. -demoMeasure and -demoPin
        // are further down.
        let defaults = UserDefaults.standard
        if let demo = defaults.string(forKey: "demoView").flatMap(ViewerView.init(rawValue:)) {
            view = demo
        }
        if let preset = defaults.string(forKey: "demoWindow").flatMap(WindowPreset.init(rawValue:)) {
            windowPreset = preset
        }
        if defaults.object(forKey: "demoColours") != nil { showsColours = defaults.bool(forKey: "demoColours") }
        if let side = defaults.string(forKey: "demoCamera").flatMap(CameraSide.init(rawValue:)) {
            // After the model has loaded: loading resets the view.
            var waited = 0
            while bridge.loadedCaseID != record.id && waited < 120 {
                try? await Task.sleep(for: .milliseconds(500))
                waited += 1
            }
            bridge.setCamera(side)
        }
        // -demoFind <label name> finds that structure in the Structures list, as tapping it in 3D does.
        if let id = defaults.string(forKey: "demoFind"),
           viewerModel?.studyModel.structures.contains(where: { $0.id == id }) == true {
            viewerModel?.focusedID = id
            isShowingStructures = true
        }
        // -demoAnnotations YES opens the pins and measurements list.
        if UserDefaults.standard.bool(forKey: "demoAnnotations") { isShowingAnnotations = true }
        if let id = UserDefaults.standard.string(forKey: "demoHighlight"),
           let structure = viewerModel?.studyModel.structures.first(where: { $0.id == id }) {
            viewerModel?.highlight(structure)
        }
        #endif
    }

    #if DEBUG
    /// Debug builds: -demoPin <note> adds a pin with that note at the crosshair once the CT shows (after a
    /// -demoHighlight has moved it), as the Pin button and its sheet would.
    private func addDemoPin() async {
        guard let note = UserDefaults.standard.string(forKey: "demoPin") else { return }
        try? await Task.sleep(for: .seconds(2))
        guard view.isSlice, let mm = bridge.crosshairMM else { return }
        annotations.addPin(at: mm, view: view, note: note, structureID: bridge.crosshairStructureID)
    }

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

    // MARK: Pins and measurements

    private var viewerPins: [ViewerPin] {
        annotations.pins.map { ViewerPin(id: $0.id.uuidString, number: $0.number, mm: $0.mm) }
    }

    private func structureName(for id: String) -> String? {
        viewerModel?.studyModel.structures.first { $0.id == id }?.name ?? ServerLabelCatalogue.displayName(for: id)
    }

    private func addPin() {
        guard view.isSlice, let mm = bridge.crosshairMM else { return }
        isMeasuring = false
        pinEditor = .new(mm: mm, view: view, structureID: bridge.crosshairStructureID)
    }

    @ViewBuilder
    private func pinSheet(_ editor: PinEditor) -> some View {
        switch editor {
        case .new(let mm, let pinView, let structureID):
            PinNoteSheet(mode: .new(structureName: structureID.flatMap(structureName(for:)))) { note in
                let pin = annotations.addPin(at: mm, view: pinView, note: note, structureID: structureID)
                AccessibilityNotification.Announcement("Pin \(pin.number) added").post()
            }
        case .edit(let pin):
            PinNoteSheet(mode: .edit(pin, structureName: pin.structureID.flatMap(structureName(for:))),
                         onSave: { annotations.updateNote(of: pin, to: $0) },
                         onDelete: { annotations.remove(pin) })
        }
    }

    /// Shows a pin: on the slice it was placed on if the 3D view is showing, else on the current view's slice.
    private func show(_ pin: ScanPin) {
        if !view.isSlice, let pinView = ViewerView(rawValue: pin.view), pinView.isSlice { view = pinView }
        goTo(pin.mm, slicePosition: nil)
    }

    /// Shows a measurement on the view and slice it was made on (NiiVue draws it only there).
    private func show(_ measurement: ScanMeasurement) {
        if let measuredView = ViewerView(rawValue: measurement.view), measuredView.isSlice { view = measuredView }
        let start = measurement.line.startMM, end = measurement.line.endMM
        let middle = (0..<3).map { (start[$0] + end[$0]) / 2 }
        goTo(middle, slicePosition: measurement.line.slicePosition)
    }

    private func goTo(_ mm: [Double], slicePosition: Double?) {
        pendingGoTo = (mm, slicePosition)
        if bridge.slicesLoaded { applyPendingGoTo() }
    }

    private func applyPendingGoTo() {
        guard let target = pendingGoTo else { return }
        pendingGoTo = nil
        bridge.goTo(target.mm)
        if let position = target.slicePosition { bridge.setSlicePosition(position) }
    }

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
        guard let client = HoloServerSettings.url(from: serverAddress).map({ HoloServerClient(baseURL: $0) }) else {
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
