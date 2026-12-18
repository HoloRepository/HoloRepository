import Observation
import OSLog
import SwiftUI
import WebKit

/// Messages from the web viewer. Read them with:
/// `log stream --predicate 'subsystem == "uk.ac.ucl.holorepository2027"'`
private let viewerLog = Logger(subsystem: "uk.ac.ucl.holorepository2027", category: "viewer")

/// A line drawn with the Measure tool.
struct Measurement: Identifiable, Hashable {
    /// The page's number for it, which is how the page finds it.
    let id: Int
    let millimetres: Double
    /// The view it was drawn in: "Axial", "Coronal" or "Sagittal".
    let view: String

    var title: String {
        millimetres.formatted(.number.precision(.fractionLength(1))) + " mm"
    }
}

/// The NiiVue view layouts. Raw values match NiiVue's `SLICE_TYPE` enum.
enum SliceLayout: Int, CaseIterable, Identifiable {
    case axial = 0, coronal, sagittal, multiplanar, render

    /// The order on screen and in the View menu: the single views first, then all of them together.
    /// (The raw values can't be reordered: they are NiiVue's.)
    static let allCases: [SliceLayout] = [.axial, .coronal, .sagittal, .render, .multiplanar]

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .axial: "Axial"
        case .coronal: "Coronal"
        case .sagittal: "Sagittal"
        case .multiplanar: "All views"
        case .render: "3D"
        }
    }

    var help: String {
        switch self {
        case .axial: "Show slices from top to bottom (axial plane)"
        case .coronal: "Show slices from front to back (coronal plane)"
        case .sagittal: "Show slices from side to side (sagittal plane)"
        case .multiplanar: "Show axial, coronal, sagittal and 3D together"
        case .render: "Show only the 3D view. Drag to rotate."
        }
    }

    var symbol: String {
        switch self {
        case .axial: "square.split.1x2"
        case .coronal: "person"
        case .sagittal: "person.fill.turn.right"
        case .multiplanar: "square.grid.2x2"
        case .render: "cube"
        }
    }

    /// ⌘1 to ⌘5, in the order on screen.
    var shortcut: KeyEquivalent { KeyEquivalent(Character(String(Self.allCases.firstIndex(of: self)! + 1))) }
}

/// What a left-drag does in the viewer. Raw values are NiiVue `DRAG_MODE` names.
enum MouseTool: String, CaseIterable, Identifiable {
    case crosshair, pan, measurement

    var id: String { rawValue }

    var title: String {
        switch self {
        case .crosshair: "Point"
        case .pan: "Pan"
        case .measurement: "Measure"
        }
    }

    var help: String {
        switch self {
        case .crosshair: "Click to move the crosshair and read the value under it"
        case .pan: "Drag to move the image. Scroll or pinch to zoom."
        case .measurement: "Drag across the image to measure a distance in mm"
        }
    }

    var symbol: String {
        switch self {
        case .crosshair: "scope"
        case .pan: "hand.draw"
        case .measurement: "ruler"
        }
    }

    /// ⌥⌘1 to ⌥⌘3, in the order on screen.
    var shortcut: KeyEquivalent { KeyEquivalent(Character(String(Self.allCases.firstIndex(of: self)! + 1))) }
}

/// Standard CT window presets (Hounsfield units).
struct WindowPreset: Identifiable, Hashable {
    let name: String
    let center: Double
    let width: Double
    var id: String { name }

    static let ct: [WindowPreset] = [
        .init(name: "Soft tissue", center: 40, width: 400),
        .init(name: "Lung", center: -600, width: 1500),
        .init(name: "Bone", center: 400, width: 1800),
        .init(name: "Brain", center: 40, width: 80),
        .init(name: "Liver", center: 60, width: 160),
    ]
}

/// How the 3D-only view shows the scan.
enum RenderPreset: String, CaseIterable, Identifiable {
    case standard, bone, skin

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: "Standard"
        case .bone: "Bone"
        case .skin: "Skin"
        }
    }

    var help: String {
        switch self {
        case .standard: "Uses the same brightness/contrast as the 2D views"
        case .bone: "Makes everything except bone transparent (CT only)"
        case .skin: "Shows the outer skin surface (CT only)"
        }
    }
}

/// The sides the 3D view's camera buttons look from.
enum CameraView: String, CaseIterable, Identifiable {
    case front, back, left, right, top, bottom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .front: "Front"
        case .back: "Back"
        case .left: "Left"
        case .right: "Right"
        case .top: "Top"
        case .bottom: "Bottom"
        }
    }

    /// Which side of the patient the camera looks from. Left and right are the patient's own.
    var help: String {
        switch self {
        case .front: "Look at the front of the patient"
        case .back: "Look at the patient's back"
        case .left: "Look at the patient's left side"
        case .right: "Look at the patient's right side"
        case .top: "Look down from above the head"
        case .bottom: "Look up from below the feet"
        }
    }

    /// NiiVue's camera angles, in degrees. Azimuth 180 looks at the front, 90 at the patient's left.
    /// From the top and the bottom, the front of the body is at the top of the screen, as on the axial slices
    /// (which are seen from the feet, like Bottom).
    var angles: (azimuth: Double, elevation: Double) {
        switch self {
        case .front: (180, 0)
        case .back: (0, 0)
        case .left: (90, 0)
        case .right: (270, 0)
        case .top: (0, 90)
        case .bottom: (180, -90)
        }
    }

    /// ⌃⌘1 to ⌃⌘6.
    var shortcut: KeyEquivalent { KeyEquivalent(Character(String(Self.allCases.firstIndex(of: self)! + 1))) }
}

/// One structure the server found in a scan, as listed in the inspector.
struct Organ: Identifiable, Hashable {
    /// The server's label id.
    let id: Int
    let name: String
    /// The structure this is part of (a liver's vessels are part of the liver), if any.
    let parent: Int?
    /// Its volume as the server measured it. Nil when the server didn't say (older servers).
    let millilitres: Double?
    /// Its tissue as the 3D model draws it ("bone", "artery", "liver", …), which picks its group in the list.
    let tissue: String

    /// From the page's description: `{ id, name, parent, millilitres, tissue }`.
    init?(_ object: [String: Any]) {
        guard let id = object["id"] as? Int, let name = object["name"] as? String else { return nil }
        self.id = id
        self.name = name
        parent = object["parent"] as? Int
        millilitres = object["millilitres"] as? Double
        tissue = object["tissue"] as? String ?? "other"
    }
}

/// Owns the WKWebView that runs NiiVue and is the only place that talks to it.
///
/// Swift → JavaScript: `callAsyncJavaScript("window.holo.<function>(…)")`
/// JavaScript → Swift: `window.webkit.messageHandlers.holo.postMessage({...})`
@Observable
final class ViewerController {
    enum Status: Equatable {
        case starting, idle, loading(String), ready, failed(String)
    }

    // Scan
    private(set) var status: Status = .starting
    private(set) var loadedScan: Scan?
    private(set) var locationText = ""
    /// The slice the crosshair is on in each 2D view, and how many there are, by view title.
    private(set) var sliceNumbers: [String: (number: Int, count: Int)] = [:]
    private(set) var windowCenter: Double?
    private(set) var windowWidth: Double?
    private(set) var volumeInfo = ""
    /// The lowest and highest value in the scan, for the brightness and contrast sliders.
    private(set) var valueRange: ClosedRange<Double>?
    /// True when the volume's values look like Hounsfield units, so CT presets make sense.
    private(set) var looksLikeCT = false
    private(set) var layout: SliceLayout = .multiplanar
    private(set) var tool: MouseTool = .crosshair

    /// The lines drawn with the Measure tool, oldest first.
    private(set) var measurements: [Measurement] = []

    // 3D
    private(set) var renderPreset: RenderPreset = .standard
    private(set) var lighting: Double = 0.6
    private(set) var cutaway = false

    // Server result (a finished job, shown instead of a scan)
    private(set) var loadedResult: ServerJob?
    /// The structures in the result's label map, by name.
    private(set) var organs: [Organ] = []
    /// Organs hidden on the slices, and in the 3D model when `hidesOrgansIn3D`.
    private(set) var hiddenOrgans: Set<Int> = []
    /// Whether the server said where each organ is in the 3D model, so hidden organs leave it too
    /// and each organ can be made see-through on its own.
    private(set) var hidesOrgansIn3D = false
    /// How solid each organ is in the 3D model, from 0 to 1. Organs not listed are solid.
    private(set) var organOpacity: [Int: Double] = [:]
    /// The style of the model on screen; nil when the result has no model.
    private(set) var shownMeshStyle: MeshStyle?
    private(set) var labelOpacity = 0.5
    private(set) var meshOpacity = 1.0
    /// The organ picked in the list or clicked in the 3D model, highlighted in the list.
    private(set) var selectedOrganID: Int?
    /// Goes up each time an organ is clicked in the 3D model, so the list scrolls to it (even the same one again).
    private(set) var organClicks = 0

    /// True when the page couldn't start (WebGL can't be used, say). Opening something, or Try Again, starts it again.
    private(set) var startFailed = false

    /// True while a scan or a server result is shown, or being opened.
    var isShowingSomething: Bool { loadedScan != nil || loadedResult != nil }

    /// Called with the files the user drops onto the viewer.
    @ObservationIgnored var onDropFiles: (([URL]) -> Void)? {
        get { webView.onDropFiles }
        set { webView.onDropFiles = newValue }
    }

    @ObservationIgnored let webView: ViewerWebView
    @ObservationIgnored private let fileServer = ViewerSchemeHandler()
    /// What to show once the page is ready (it isn't yet, or is restarting).
    @ObservationIgnored private var pending: Pending?
    private enum Pending {
        case scan(Scan)
        case result(ServerJob)
    }
    /// Number of the newest load. Messages from older loads (replaced or closed) are ignored,
    /// so a slow scan can never show up after the user has moved on.
    @ObservationIgnored private var loadID = 0
    @ObservationIgnored private var navigationGuard: NavigationGuard?
    /// How many times the page was kept from going elsewhere or loading again. The tests wait on it.
    @ObservationIgnored fileprivate(set) var navigationsRefused = 0
    /// True once the viewer page has said it's ready. Until then nothing is sent to it: its
    /// functions don't exist yet. Everything the page needs is sent again when it's ready.
    @ObservationIgnored private var pageReady = false
    /// Counts page (re)loads, so a reply from a page that has since been replaced is ignored.
    @ObservationIgnored private var pageNumber = 0
    /// Shown once the page is back, when it stopped while opening a scan (see `pageProcessEnded`).
    @ObservationIgnored private var errorAfterRestart: String?
    /// True from the moment a scan is sent to the page until the page says it's shown or failed.
    /// Kept apart from `status`: when the page process dies, the pending load call fails (and
    /// sets the status) just before WebKit reports the crash.
    @ObservationIgnored private var loadRunning = false

    /// How long the page may take to say it's ready before the viewer says it couldn't start.
    @ObservationIgnored private let startTimeout: Duration

    init(startTimeout: Duration = .seconds(30)) {
        self.startTimeout = startTimeout
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(fileServer, forURLScheme: ViewerSchemeHandler.scheme)
        webView = ViewerWebView(frame: .zero, configuration: config)
        #if DEBUG
        // Safari ▸ Develop ▸ <this Mac> ▸ HoloRepository gives you the JS console.
        webView.isInspectable = true
        #endif
        // WKWebView copies its configuration, so register on the web view's own copy.
        webView.configuration.userContentController.add(WeakMessageHandler(self), name: "holo")
        navigationGuard = NavigationGuard(self)
        webView.navigationDelegate = navigationGuard
        loadPage()
    }

    /// Loads the viewer page, and says so if it hasn't started after `startTimeout` (an error before it could
    /// tell the app, say). Without this the window would show "Starting viewer…" for ever.
    private func loadPage() {
        webView.load(URLRequest(url: ViewerSchemeHandler.appURL(for: "index.html")))
        let page = pageNumber
        Task { [weak self, startTimeout] in
            try? await Task.sleep(for: startTimeout)
            guard let self, !pageReady, page == pageNumber, !startFailed else { return }
            pageFailedToStart("It didn't start in time.")
        }
    }

    private func pageFailedToStart(_ reason: String) {
        viewerLog.error("Viewer page couldn't start: \(reason, privacy: .public)")
        startFailed = true
        status = .failed("The viewer couldn't start. \(reason) Click Try Again to start it again.")
    }

    /// Starts the page again if it couldn't start. Returns whether it did.
    @discardableResult
    func startAgainIfFailed() -> Bool {
        guard startFailed, !pageReady else { return false }
        startFailed = false
        pageNumber += 1
        status = .starting
        loadPage()
        return true
    }

    // MARK: - Scans

    func load(_ scan: Scan) {
        guard pageReady else {
            pending = .scan(scan) // viewer page not ready yet; load once it is
            errorAfterRestart = nil // the user has moved on from the scan that stopped the page
            startAgainIfFailed()
            return
        }
        loadID += 1
        loadRunning = true
        loadedScan = scan
        clearResult()
        locationText = "" // the old scan's position means nothing for this one
        sliceNumbers = [:]
        status = .loading(scan.format == .dicom ? "Reading \(scan.imageFiles.count) DICOM files…" : "Reading NIfTI file…")
        volumeInfo = ""
        // Publishing replaces the previous load's files, so an older load still running can't read them.
        let urls = fileServer.publish(scan.imageFiles).map(\.absoluteString)
        let names = scan.imageFiles.map(\.lastPathComponent)
        call("return await window.holo.loadScan(id, key, name, format, urls, names)",
             // Keyed by what the files hold too, so other files saved where the scan was are never shown from memory.
             ["id": loadID, "key": "\(scan.id.uuidString)|\(scan.contentID ?? "")", "name": scan.name, "format": scan.format.rawValue,
              "urls": urls, "names": names], load: loadID)
    }

    // MARK: - Server results

    /// Shows a finished job's results: the CT the server read, its organs over it on the slices, and
    /// the 3D model in the 3D view. They are downloaded from the server into memory, never saved.
    func loadResult(_ job: ServerJob) {
        guard pageReady else {
            pending = .result(job)
            errorAfterRestart = nil
            startAgainIfFailed()
            return
        }
        loadID += 1
        loadRunning = true
        loadedScan = nil
        clearResult()
        loadedResult = job
        locationText = ""
        sliceNumbers = [:]
        volumeInfo = ""
        windowCenter = nil
        windowWidth = nil
        valueRange = nil
        guard let ct = job.ctFile else {
            loadRunning = false
            status = .failed("The server didn't list this job's files. It may be a different version of the server.")
            return
        }
        status = .loading("Opening the results…")
        let client = ServerClient(baseURL: job.server)
        // The textured model, or the coloured one for results that only have that.
        let mesh = job.shownMesh
        shownMeshStyle = mesh?.style
        var kinds = ["ct"]
        var sources = [client.fileURL(ct.id)]
        if let labels = job.labelsFile {
            kinds.append("labels")
            sources.append(client.fileURL(labels.id))
            if let table = job.labelTableFile {
                kinds.append("table")
                sources.append(client.fileURL(table.id))
            }
        }
        if let mesh {
            kinds.append("mesh")
            sources.append(client.fileURL(mesh.file.id))
            // Only the textured model has a table of its organs.
            if mesh.style == .textured, let parts = job.meshPartsFile {
                kinds.append("parts")
                sources.append(client.fileURL(parts.id))
            }
        }
        let urls = fileServer.publish(sources).map(\.absoluteString)
        call("return await window.holo.loadResult(id, files, style, options)",
             ["id": loadID, "files": Dictionary(uniqueKeysWithValues: zip(kinds, urls)),
              "style": mesh?.style.rawValue ?? "",
              "options": ["labelOpacity": labelOpacity, "meshOpacity": meshOpacity, "cacheKey": Self.cacheKey(of: job)]],
             load: loadID)
    }

    /// Keeps the shown result's name and details current after it is renamed, without reloading it.
    func updateLoadedResult(_ job: ServerJob) {
        guard loadedResult?.id == job.id else { return }
        loadedResult = job
    }

    /// The slice colours to go back to after Show Without Colours.
    private var colourOpacityBeforeHiding = 0.5

    /// Whether the slices of a result show the organs' colours.
    var showsColours: Bool { labelOpacity > 0 }

    /// Shows the result's slices as the plain scan, or with the organs' colours again.
    func toggleColours() {
        if showsColours {
            colourOpacityBeforeHiding = labelOpacity
            setLabelOpacity(0)
        } else {
            setLabelOpacity(colourOpacityBeforeHiding)
        }
    }

    func setLabelOpacity(_ value: Double) {
        labelOpacity = value
        call("window.holo.setLabelOpacity(value)", ["value": value])
    }

    func setMeshOpacity(_ value: Double) {
        meshOpacity = value
        call("window.holo.setMeshOpacity(value)", ["value": value])
    }

    func setHidden(_ organ: Organ, _ hidden: Bool) {
        setHidden([organ], hidden)
    }

    /// Hides or shows these organs (a group's tick box, or Hide All for what the search shows).
    func setHidden(_ some: [Organ], _ hidden: Bool) {
        let ids = some.map(\.id)
        if hidden { hiddenOrgans.formUnion(ids) } else { hiddenOrgans.subtract(ids) }
        sendHiddenOrgansSoon()
    }

    /// Shows these organs again, fully solid in the 3D model (Show All).
    func show(_ some: [Organ]) {
        let faded = some.filter { opacity(of: $0) < 1 }
        if !faded.isEmpty { setOpacity(faded, 1) }
        setHidden(some, false)
    }

    /// Whether any of these organs is hidden or see-through, so Show All has something to do.
    func canShow(_ some: [Organ]) -> Bool {
        some.contains { hiddenOrgans.contains($0.id) || opacity(of: $0) < 1 }
    }

    /// Hides every organ but these (one organ, or a group).
    func showOnly(_ some: [Organ]) {
        hiddenOrgans = Set(organs.map(\.id)).subtracting(some.map(\.id))
        sendHiddenOrgansSoon()
    }

    // A mixed tick box sets its organs one by one; the page is told once, after the last.
    @ObservationIgnored private var hiddenOrgansSendPending = false
    private func sendHiddenOrgansSoon() {
        guard !hiddenOrgansSendPending else { return }
        hiddenOrgansSendPending = true
        DispatchQueue.main.async { [self] in
            hiddenOrgansSendPending = false
            call("window.holo.setHiddenOrgans(ids)", ["ids": hiddenOrgans.sorted()])
        }
    }

    /// How solid an organ is in the 3D model, from 0 to 1.
    func opacity(of organ: Organ) -> Double {
        organOpacity[organ.id] ?? 1
    }

    /// Makes these organs (one, or every organ in a group) this solid in the 3D model.
    func setOpacity(_ some: [Organ], _ value: Double) {
        let value = min(max(value, 0), 1)
        for organ in some { organOpacity[organ.id] = value < 1 ? value : nil }
        call("window.holo.setOrganOpacity(ids, value)", ["ids": some.map(\.id), "value": value])
    }

    /// Moves the crosshair into the organ, so the slice views show it, and highlights it in the list.
    func goTo(_ organ: Organ) {
        selectedOrganID = organ.id
        call("window.holo.goToOrgan(id)", ["id": organ.id])
    }

    private func clearResult() {
        loadedResult = nil
        organs = []
        hiddenOrgans = []
        organOpacity = [:]
        selectedOrganID = nil
        hidesOrgansIn3D = false
        shownMeshStyle = nil
    }

    /// Takes the previous scan off screen and shows that this one is being opened, while the app
    /// checks its files are still there (which can take a moment on a network drive).
    func showOpening(_ scan: Scan, message: String? = nil) {
        guard pageReady else {
            // Restarting: what the page showed before isn't wanted any more. The caller loads this scan next.
            pending = nil
            errorAfterRestart = nil
            loadedScan = scan
            clearResult()
            return
        }
        loadID += 1 // drops any load still running
        loadRunning = false
        fileServer.unpublish(group: "scan")
        loadedScan = scan
        clearResult()
        status = .loading(message ?? "Opening \(scan.name)…")
        volumeInfo = ""
        windowCenter = nil
        windowWidth = nil
        valueRange = nil
        locationText = ""
        sliceNumbers = [:]
        call("window.holo.clearAll()", [:])
    }

    /// Drops the viewer's in-memory copy of a converted DICOM scan (kept so switching back is quick).
    func forget(_ scan: Scan) {
        forget(scanID: scan.id)
    }

    func forget(scanID: Scan.ID) {
        call("window.holo.forget(key)", ["key": scanID.uuidString])
    }

    /// Drops a result kept in memory (after its job is deleted, say).
    func forget(_ job: ServerJob) {
        call("window.holo.forget(key)", ["key": "result|" + Self.cacheKey(of: job)])
    }

    /// What a result is kept in memory under: its server and job id (the app's own id when it has none).
    private static func cacheKey(of job: ServerJob) -> String {
        "\(job.server.absoluteString)|\(job.serverID ?? job.id.uuidString)"
    }

    /// Updates the scan's details (e.g. after saving it) without reloading the images.
    func updateLoadedScan(_ scan: Scan) {
        guard loadedScan?.id == scan.id else { return }
        loadedScan = scan
    }

    func unload() {
        loadID += 1 // drops any load still running
        loadRunning = false
        pending = nil
        errorAfterRestart = nil
        fileServer.unpublish(group: "scan")
        loadedScan = nil
        clearResult()
        // A page that couldn't start keeps saying so, with Try Again, rather than "Starting viewer…" for ever.
        if pageReady { status = .idle } else if !startFailed { status = .starting }
        volumeInfo = ""
        windowCenter = nil
        windowWidth = nil
        valueRange = nil
        locationText = ""
        sliceNumbers = [:]
        call("window.holo.clearAll()", [:])
    }

    /// "Slice 120 of 240" for the 2D view on screen; in All views, the slice in each view. Empty in 3D.
    var sliceText: String {
        func text(_ view: String) -> String? {
            sliceNumbers[view].map { "\($0.number) of \($0.count)" }
        }
        switch layout {
        case .axial: return text("axial").map { "Slice \($0)" } ?? ""
        case .coronal: return text("coronal").map { "Slice \($0)" } ?? ""
        case .sagittal: return text("sagittal").map { "Slice \($0)" } ?? ""
        case .multiplanar:
            guard let a = text("axial"), let c = text("coronal"), let s = text("sagittal") else { return "" }
            return "Axial \(a) · Coronal \(c) · Sagittal \(s)"
        case .render: return ""
        }
    }

    /// A window level or width as it is worth showing: whole numbers on a CT, decimals for files
    /// that store small values (some go from 0 to 1).
    func windowNumber(_ value: Double) -> String {
        let span = valueRange.map { $0.upperBound - $0.lowerBound } ?? 1000
        let digits = span >= 100 ? 0 : span >= 1 ? 2 : 4
        return value.formatted(.number.precision(.fractionLength(digits)).grouping(.never))
    }

    // MARK: - Measurements

    func deleteMeasurement(_ measurement: Measurement) {
        call("window.holo.deleteMeasurement(id)", ["id": measurement.id])
    }

    func deleteAllMeasurements() {
        call("window.holo.clearMeasurements()", [:])
    }

    /// Moves the crosshair to the measurement, so the slice it was drawn on is shown.
    func goTo(_ measurement: Measurement) {
        call("window.holo.goToMeasurement(id)", ["id": measurement.id])
    }

    // MARK: - View controls

    func setLayout(_ newLayout: SliceLayout) {
        layout = newLayout
        call("window.holo.setLayout(value)", ["value": newLayout.rawValue])
    }

    func setTool(_ newTool: MouseTool) {
        tool = newTool
        call("window.holo.setTool(value)", ["value": newTool.rawValue])
    }

    func applyWindow(center: Double, width: Double) {
        // Bone and Skin fix the 3D view's brightness, so a window picked there would have no
        // visible effect. Go back to Standard so the user sees the window they chose.
        if layout == .render && renderPreset != .standard { setRenderPreset(.standard) }
        call("window.holo.setWindow(center, width)", ["center": center, "width": width])
    }

    /// Resets zoom, position, rotation and brightness, including a Bone or Skin 3D preset.
    func resetView() {
        if renderPreset != .standard { setRenderPreset(.standard) }
        call("window.holo.resetView()", [:])
    }

    func setRenderPreset(_ preset: RenderPreset) {
        setRenderPreset(preset, showIn3D: true)
    }

    /// - Parameter showIn3D: presets only affect the 3D-only view, so picking one switches to it.
    ///   Not when a new scan reapplies the current preset: that must not change the layout.
    private func setRenderPreset(_ preset: RenderPreset, showIn3D: Bool) {
        renderPreset = preset
        if showIn3D && preset != .standard && layout != .render && status == .ready { setLayout(.render) }
        call("window.holo.setRenderPreset(value)", ["value": preset.rawValue])
    }

    func setLighting(_ amount: Double) {
        lighting = amount
        call("window.holo.setLighting(value)", ["value": amount])
    }

    func setCutaway(_ enabled: Bool) {
        cutaway = enabled
        call("window.holo.setCutaway(value)", ["value": enabled])
    }

    /// Turns the 3D view to look from one side. A single slice view has no 3D view, so it switches to 3D.
    func lookFrom(_ view: CameraView) {
        if [.axial, .coronal, .sagittal].contains(layout) { setLayout(.render) }
        call("window.holo.setCamera(azimuth, elevation)", ["azimuth": view.angles.azimuth, "elevation": view.angles.elevation])
    }

    // MARK: - Bridge

    /// Runs a `window.holo` function in the page. Not sent before the page is ready (the state is
    /// sent again then). A failed scan load shows as an error; other failures are only logged, so
    /// a scan that is on screen stays usable.
    ///
    /// - Parameter load: the load this call starts, if it is one.
    private func call(_ script: String, _ arguments: [String: Any], load: Int? = nil) {
        guard pageReady else { return }
        let page = pageNumber
        webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { [weak self] result in
            guard let self, case .failure(let error) = result, page == pageNumber else { return }
            let message = Self.describe(error)
            viewerLog.error("Viewer call failed: \(message, privacy: .public)")
            if let load, load == loadID { status = .failed(message) }
        }
    }

    private static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        return (nsError.userInfo["WKJavaScriptExceptionMessage"] as? String) ?? error.localizedDescription
    }

    /// A message from the page. Not private, so the tests can send messages the page sends only now and then.
    func handle(_ body: [String: Any]) {
        let type = body["type"] as? String
        if ["progress", "loaded", "error"].contains(type), (body["id"] as? Int) != loadID {
            return // from a load that was replaced or closed
        }
        // While the page starts (again), the old page may still send what it saw; only the new page's word counts.
        guard pageReady || ["ready", "startFailed", "log"].contains(type) else { return }
        switch type {
        case "ready":
            if pageReady {
                // The page was loaded again without the app asking (it shouldn't be: see NavigationGuard). What it
                // showed is gone, so it is opened again, as after the page stops.
                viewerLog.error("Viewer page loaded again; reopening what it showed")
                forgetPage(mayBeTheLoad: false)
            }
            pageReady = true
            startFailed = false
            status = .idle
            setLayout(layout)
            setTool(tool)
            setLighting(lighting)
            if let message = errorAfterRestart {
                errorAfterRestart = nil
                status = .failed(message)
            } else if let next = pending {
                pending = nil
                switch next {
                case .scan(let scan): load(scan)
                case .result(let job): loadResult(job)
                }
            }
        case "progress":
            status = .loading(body["message"] as? String ?? "Loading…")
        case "loaded":
            loadRunning = false
            status = .ready
            volumeInfo = body["info"] as? String ?? ""
            looksLikeCT = body["looksLikeCT"] as? Bool ?? false
            if let range = body["valueRange"] as? [Double], range.count == 2, range[0] < range[1] {
                valueRange = range[0]...range[1]
            } else {
                valueRange = nil
            }
            if loadedResult != nil {
                organs = (body["organs"] as? [[String: Any]] ?? []).compactMap(Organ.init)
                hidesOrgansIn3D = body["hidesIn3D"] as? Bool ?? false
            }
            fileServer.unpublish(group: "scan")
            setRenderPreset(renderPreset == .standard || looksLikeCT ? renderPreset : .standard, showIn3D: false)
            setCutaway(cutaway)
        case "error":
            loadRunning = false
            status = .failed(body["message"] as? String ?? "Unknown viewer error")
            fileServer.unpublish(group: "scan")
        case "renderPreset":
            // The page left Bone or Skin itself (the user dragged the brightness in the 3D view).
            renderPreset = RenderPreset(rawValue: body["value"] as? String ?? "") ?? .standard
        case "measurements":
            let items = body["items"] as? [[String: Any]] ?? []
            measurements = items.compactMap { item in
                guard let id = item["id"] as? Int else { return nil }
                return Measurement(id: id, millimetres: item["distance"] as? Double ?? 0, view: item["view"] as? String ?? "")
            }
        case "location":
            locationText = body["text"] as? String ?? ""
            sliceNumbers = [:]
            for (view, value) in body["slices"] as? [String: [Int]] ?? [:] where value.count == 2 {
                sliceNumbers[view] = (value[0], value[1])
            }
        case "organClicked":
            // Clicked in the 3D model: 0 when beside it, which clears the highlight.
            let id = body["id"] as? Int ?? 0
            selectedOrganID = organs.contains { $0.id == id } ? id : nil
            if selectedOrganID != nil { organClicks += 1 }
        case "window":
            windowCenter = body["center"] as? Double
            windowWidth = body["width"] as? Double
        case "contextLost":
            // The page can't draw any more (WebKit's graphics process stopped, say): start it again. Not while it is
            // starting already. Lost again soon after the last restart, what it shows is likely the cause, so it
            // isn't opened again (as for a page that stops while opening), or this would never end.
            guard pageReady else { break }
            let again = lastContextRestart.map { ContinuousClock.now - $0 < Self.contextRestartWindow } ?? false
            viewerLog.error("Viewer page lost its drawing context; reloading it")
            lastContextRestart = .now
            forgetPage(giveUp: again)
            loadPage()
        case "startFailed":
            guard !pageReady else { break }
            pageFailedToStart("(\(body["message"] as? String ?? "Unknown error"))")
        case "log":
            viewerLog.notice("\(String(describing: body["message"] ?? ""), privacy: .public)")
        default:
            break
        }
    }

    // MARK: - Viewer page crashes

    /// When the page last lost its drawing context and was started again.
    @ObservationIgnored private var lastContextRestart: ContinuousClock.Instant?
    /// A second loss within this long of the last restart isn't followed by opening the scan again.
    static let contextRestartWindow: Duration = .seconds(30)

    /// WebKit runs the page in a separate process. If that process stops (for example it ran out
    /// of memory on a very large scan), the view goes blank. Reload the page, and the scan that
    /// was on screen.
    ///
    /// If it stopped while a scan was being opened, that scan is probably what stopped it, and
    /// opening it again would just repeat this forever. So it isn't reopened; the user is told
    /// instead, and can try again.
    fileprivate func pageProcessEnded() {
        viewerLog.error("Viewer page stopped; reloading it")
        forgetPage()
        loadPage()
    }

    /// Forgets everything about the page that was there, and keeps what it showed to open again once the new
    /// page is ready. Unless `mayBeTheLoad` is false, a page that stopped while opening something isn't asked
    /// to open it again (see `pageProcessEnded`).
    /// With `giveUp`, what the page showed isn't opened again either way.
    private func forgetPage(mayBeTheLoad: Bool = true, giveUp: Bool = false) {
        // What was asked for while the page was restarting comes first: it is what the user chose last.
        var next: Pending? = pending ?? loadedScan.map { .scan($0) } ?? loadedResult.map { .result($0) }
        let opening = mayBeTheLoad && loadRunning
        if giveUp || opening, next != nil {
            next = nil
            let results = loadedResult != nil
            if opening {
                errorAfterRestart = results
                    ? "The viewer stopped while opening these results. They may be too large to show on this Mac."
                    : "The viewer stopped while opening this scan. The scan may be too large to show on this Mac."
            } else {
                errorAfterRestart = results
                    ? "The viewer stopped drawing twice in a short time, so these results weren't opened again. They may be too large to show on this Mac."
                    : "The viewer stopped drawing twice in a short time, so this scan wasn't opened again. It may be too large to show on this Mac."
            }
            loadedScan = nil
        }
        loadRunning = false
        pageReady = false
        measurements = []
        pageNumber += 1
        loadID += 1
        fileServer.unpublish(group: "scan")
        let result = loadedResult
        clearResult()
        loadedResult = errorAfterRestart == nil ? nil : result // keeps the title on the error
        status = .starting
        volumeInfo = ""
        windowCenter = nil
        windowWidth = nil
        valueRange = nil
        locationText = ""
        sliceNumbers = [:]
        pending = next
    }
}

/// The viewer's web view. Files dropped onto it go to the app, so dropping works anywhere in
/// the window (WebKit would otherwise take the drop itself and nothing would open).
final class ViewerWebView: WKWebView {
    var onDropFiles: (([URL]) -> Void)?

    private func fileURLs(_ info: any NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        fileURLs(sender).isEmpty ? [] : .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        fileURLs(sender).isEmpty ? [] : .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {}

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        !fileURLs(sender).isEmpty
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = fileURLs(sender)
        guard !urls.isEmpty else { return false }
        onDropFiles?(urls)
        return true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {}
}

/// Keeps the web view on the viewer page and notices when its process stops.
private final class NavigationGuard: NSObject, WKNavigationDelegate {
    weak var controller: ViewerController?
    init(_ controller: ViewerController) { self.controller = controller }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // Only the app's own page may be shown, never a dropped file or a link. Nor loaded again (Reload): that
        // would empty the viewer. The app loads it again itself after the page stops, which isn't a reload.
        let allowed = navigationAction.request.url?.scheme == ViewerSchemeHandler.scheme && navigationAction.navigationType != .reload
        if !allowed { controller?.navigationsRefused += 1 }
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        controller?.pageProcessEnded()
    }
}

/// WKUserContentController retains its handlers strongly; this breaks the cycle.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var controller: ViewerController?
    init(_ controller: ViewerController) { self.controller = controller }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        controller?.handle(body)
    }
}
