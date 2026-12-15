//
//  ViewerBridge.swift
//
//
//  Created by Ng Xin Ning on 19/11/2026.
//

import Foundation
import Observation
import WebKit

/// The only way the app talks to the shared web viewer (holo_viewer.html; NiiVue draws structures with meshes).
///
/// Swift → JS: `HoloViewer.loadCase(case)`, `setVisible(ids)`, `resetView()`, `setOpacity(group, value)`,
/// `setStructureOpacity(id, value)`, `loadSlices(slices)`, `setView(view)`, `setSlicePosition(value)`,
/// `highlight(id)`, `setTool(tool)`, `setMeasurements(list)`, `setPins(pins)`, `goTo(mm)`, `setWindow(min, max)`,
/// `setLabelOpacity(value)`, `setCamera(side)`.
/// JS → Swift: `{type: "ready"}`, `{type: "tap", id}` (id is null when tapping empty space),
/// `{type: "loaded", id}`, `{type: "error", message}` (e.g. no mesh, or no WebGL 2),
/// `{type: "slicesLoaded"}`, `{type: "slicesError", message}`, `{type: "slice", value, mm, structure}`,
/// `{type: "measured", measurement}` and `{type: "pinTapped", id}`.
/// Calls made before the page reports "ready" are queued and sent in order once it does.
@Observable
final class ViewerBridge {
    /// Name of the script message handler the page posts to (`window.webkit.messageHandlers.holoViewer`).
    static let messageHandlerName = "holoViewer"

    private(set) var isReady = false
    /// The structure last tapped in the 3D view, or nil after tapping empty space.
    private(set) var tappedStructureID: String?
    /// Goes up with every tap the page reports, so tapping the same structure again is seen too.
    private(set) var tapCount = 0
    /// The id of the case the page last finished loading (from its "loaded" message).
    private(set) var loadedCaseID: String?
    /// Why the page couldn't show the last case's mesh, if it couldn't.
    private(set) var loadError: String?
    /// The CT and label map are loaded for the 2D views.
    private(set) var slicesLoaded = false
    /// Why the page couldn't show the CT, if it couldn't.
    private(set) var slicesError: String?
    /// The 2D view's slice, 0...1 through the scan.
    private(set) var slicePosition = 0.5
    /// Where the 2D views' crosshair is, in the scan's millimetres (RAS), once the CT is loaded.
    private(set) var crosshairMM: [Double]?
    /// The structure under the crosshair in the label map, if any.
    private(set) var crosshairStructureID: String?

    /// Called when a distance is measured on a slice.
    @ObservationIgnored var onMeasured: ((ViewerMeasurement) -> Void)?
    /// Called with a pin's id when its marker is tapped.
    @ObservationIgnored var onPinTapped: ((String) -> Void)?

    @ObservationIgnored private weak var webView: WKWebView?
    @ObservationIgnored private var pendingScripts: [String] = []

    // MARK: Swift → JS

    /// `region` is the study's body part, e.g. "abdomen" (passed to the page; not used for drawing).
    /// `meshNames` gives structures their own mesh (structure id → name in `ServerFileCache`), e.g. a server scan
    /// cut into organs; structures without one are listed but not drawn. `texturedIDs` are the structures whose
    /// mesh holds the textured style's tissue data: the page draws them with the server's tissue textures.
    func loadCase(_ model: StudyModel, region: String, visibleIDs: [String], meshNames: [String: String] = [:],
                  texturedIDs: Set<String> = []) {
        let structures = model.structures.map {
            ViewerStructurePayload(structure: $0, mesh: meshNames[$0.id].map { ViewerSchemeHandler.serverPrefix + $0 },
                                   textured: texturedIDs.contains($0.id) ? true : nil)
        }
        let payload = ViewerCasePayload(id: model.studyId, region: region, structures: structures,
                                        visible: visibleIDs, mesh: nil, meshTextured: nil)
        startLoading()
        send("HoloViewer.loadCase(\(json(payload)))")
    }

    /// Shows a server record's whole textured mesh with the tissue shader. `meshName` is its name in
    /// `ServerFileCache`. The mesh has every organ in one piece, so there are no structures to show, hide or tap.
    func loadServerMesh(caseID: String, meshName: String) {
        let payload = ViewerCasePayload(id: caseID, region: "", structures: [], visible: [],
                                        mesh: ViewerSchemeHandler.serverPrefix + meshName, meshTextured: true)
        startLoading()
        send("HoloViewer.loadCase(\(json(payload)))")
    }

    private func startLoading() {
        tappedStructureID = nil
        loadedCaseID = nil
        loadError = nil
        slicesLoaded = false
        slicesError = nil
        slicePosition = 0.5
        crosshairMM = nil
        crosshairStructureID = nil
    }

    /// Loads the CT (and label map) for the 2D views, after the case's meshes. Names are in `ServerFileCache`.
    /// `labelValues` maps each structure id to its value in the label map, to colour it on the slices.
    func loadSlices(ctName: String, labelsName: String?, labelValues: [String: Int]) {
        slicesLoaded = false
        slicesError = nil
        let payload = ViewerSlicesPayload(ct: ViewerSchemeHandler.serverPrefix + ctName,
                                          labels: labelsName.map { ViewerSchemeHandler.serverPrefix + $0 },
                                          labelValues: labelValues)
        send("HoloViewer.loadSlices(\(json(payload)))")
    }

    /// Shows the meshes in 3D, or one CT slice.
    func setView(_ view: ViewerView) {
        send("HoloViewer.setView(\(json(view.rawValue)))")
    }

    /// Moves the 2D view to a slice, 0...1 through the scan.
    func setSlicePosition(_ value: Double) {
        slicePosition = min(max(value, 0), 1)
        send("HoloViewer.setSlicePosition(\(slicePosition))")
    }

    /// Keeps one structure bright and dims the rest, and moves the 2D views to it. `nil` ends the highlight.
    func highlight(_ id: String?) {
        send("HoloViewer.highlight(\(id.map { json($0) } ?? "null"))")
    }

    /// `.measure`: one finger draws a line on the slice and measures it. `.none`: one finger moves the crosshair.
    func setTool(_ tool: ViewerTool) {
        send("HoloViewer.setTool(\(json(tool.rawValue)))")
    }

    /// The measurements to draw, each on the slice it was made on (replaces any shown).
    func setMeasurements(_ measurements: [ViewerMeasurement]) {
        send("HoloViewer.setMeasurements(\(json(measurements)))")
    }

    /// Numbered markers, shown in 3D and on the slices that pass through them (replaces any shown).
    func setPins(_ pins: [ViewerPin]) {
        send("HoloViewer.setPins(\(json(pins)))")
    }

    /// Moves the 2D views' crosshair to a point (scan millimetres), showing the slices through it.
    func goTo(_ mm: [Double]) {
        send("HoloViewer.goTo(\(json(mm)))")
    }

    func setVisible(_ ids: [String]) {
        send("HoloViewer.setVisible(\(json(ids)))")
    }

    func resetView() {
        send("HoloViewer.resetView()")
    }

    /// Opacity 0...1 for every structure in a group (it replaces their own). The viewer ignores this for lesions.
    func setOpacity(_ group: StructureGroup, _ value: Double) {
        send("HoloViewer.setOpacity(\(json(group.rawValue)), \(min(max(value, 0), 1)))")
    }

    /// Opacity 0...1 for one structure; nil goes back to its group's. The viewer ignores this for lesions.
    func setStructureOpacity(_ id: String, _ value: Double?) {
        send("HoloViewer.setStructureOpacity(\(json(id)), \(value.map { "\(min(max($0, 0), 1))" } ?? "null"))")
    }

    /// The CT's brightness and contrast on the slices.
    func setWindow(_ preset: WindowPreset) {
        send("HoloViewer.setWindow(\(preset.min), \(preset.max))")
    }

    /// How strongly the organs are coloured in on the slices: 0 shows the plain CT, nil the page's default.
    func setLabelOpacity(_ value: Double?) {
        send("HoloViewer.setLabelOpacity(\(value.map { "\(min(max($0, 0), 1))" } ?? "null"))")
    }

    /// Turns the 3D view to look from one side of the patient.
    func setCamera(_ side: CameraSide) {
        send("HoloViewer.setCamera(\(json(side.rawValue)))")
    }

    #if DEBUG
    /// Debug builds: runs a script in the page (after it's ready), e.g. to simulate a gesture the Simulator can't.
    func debugRun(_ script: String) {
        send(script)
    }
    #endif

    // MARK: Web view wiring (used by ModelWebView)

    /// Called from `makeUIView`, i.e. during a view update, so it only touches observed state if needed.
    func attach(_ webView: WKWebView) {
        self.webView = webView
        if isReady { isReady = false }
    }

    /// Handles a message posted by the page.
    func receive(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        switch type {
        case "ready":
            isReady = true
            let scripts = pendingScripts
            pendingScripts.removeAll()
            scripts.forEach(evaluate)
        case "tap":
            tappedStructureID = message["id"] as? String
            tapCount += 1
        case "loaded":
            loadedCaseID = message["id"] as? String
        case "slicesLoaded":
            slicesLoaded = true
        case "slicesError":
            slicesError = message["message"] as? String ?? "The CT couldn't be shown."
        case "slice":
            if let value = message["value"] as? Double { slicePosition = value }
            if let mm = message["mm"] as? [Double], mm.count == 3 { crosshairMM = mm }
            crosshairStructureID = message["structure"] as? String
        case "pinTapped":
            if let id = message["id"] as? String { onPinTapped?(id) }
        case "measured":
            if let object = message["measurement"],
               let data = try? JSONSerialization.data(withJSONObject: object),
               let measurement = try? JSONDecoder().decode(ViewerMeasurement.self, from: data) {
                onMeasured?(measurement)
            }
        case "error":
            let text = message["message"] as? String ?? "viewer error"
            loadError = text
            print("ViewerBridge: \(text)")
        #if DEBUG
        case "log":
            NSLog("ViewerPage: %@", String(describing: message["message"] ?? ""))
        #endif
        default:
            break
        }
    }

    // MARK: Private

    private func send(_ script: String) {
        guard isReady, webView != nil else {
            pendingScripts.append(script)
            return
        }
        evaluate(script)
    }

    private func evaluate(_ script: String) {
        webView?.evaluateJavaScript(script) { _, error in
            if let error {
                print("ViewerBridge: \(script.prefix(40))… failed: \(error)")
            }
        }
    }

    private func json<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// The views the page can show.
enum ViewerView: String, CaseIterable, Identifiable, Hashable, Sendable {
    case axial, coronal, sagittal
    case threeD = "3d"
    /// The three slices and 3D in a 2 x 2 grid.
    case all

    var id: Self { self }

    var displayName: String {
        switch self {
        case .axial: "Axial"
        case .coronal: "Coronal"
        case .sagittal: "Sagittal"
        case .threeD: "3D"
        case .all: "All"
        }
    }

    /// For VoiceOver and the picker's hint.
    var spokenName: String { self == .all ? "All views" : displayName }

    /// One slice (axial, coronal or sagittal): the slider, measuring and pins work on it.
    var isSlice: Bool { self == .axial || self == .coronal || self == .sagittal }

    /// Shows CT slices, so the CT has to be downloaded.
    var needsCT: Bool { self != .threeD }

    /// Shows the 3D model (in 3D, and in the grid's 3D tile).
    var showsModel: Bool { self == .threeD || self == .all }
}

/// CT brightness and contrast presets (Hounsfield units), the same as the macOS app's.
enum WindowPreset: String, CaseIterable, Identifiable, Sendable {
    case softTissue, lung, bone, brain, liver

    var id: Self { self }

    var displayName: String {
        switch self {
        case .softTissue: "Soft tissue"
        case .lung: "Lung"
        case .bone: "Bone"
        case .brain: "Brain"
        case .liver: "Liver"
        }
    }

    /// Window centre and width.
    var level: (center: Double, width: Double) {
        switch self {
        case .softTissue: (40, 400)
        case .lung: (-600, 1500)
        case .bone: (400, 1800)
        case .brain: (40, 80)
        case .liver: (60, 160)
        }
    }

    var min: Double { level.center - level.width / 2 }
    var max: Double { level.center + level.width / 2 }
}

/// The sides the 3D view can look from (the patient's left and right), as in the macOS app.
enum CameraSide: String, CaseIterable, Identifiable, Sendable {
    case front, back, left, right, top, bottom

    var id: Self { self }

    var displayName: String {
        switch self {
        case .front: "Front"
        case .back: "Back"
        case .left: "Left"
        case .right: "Right"
        case .top: "Top"
        case .bottom: "Bottom"
        }
    }

    var spokenName: String {
        switch self {
        case .front: "the front"
        case .back: "the back"
        case .left: "the patient's left"
        case .right: "the patient's right"
        case .top: "above the head"
        case .bottom: "below the feet"
        }
    }

    var systemImage: String {
        switch self {
        case .front: "person"
        case .back: "person.fill"
        case .left: "arrow.left"
        case .right: "arrow.right"
        case .top: "arrow.up"
        case .bottom: "arrow.down"
        }
    }
}

/// What one finger does on a slice.
enum ViewerTool: String, Sendable {
    case none
    case measure
}

/// A distance measured on a slice, as the page (and NiiVue) keep it: the line's ends in the scan's millimetres,
/// its length, and which slice it was drawn on, so it's drawn there again.
struct ViewerMeasurement: Codable, Hashable, Sendable {
    let startMM: [Double]
    let endMM: [Double]
    /// Length in mm, to a tenth.
    let distance: Double
    let sliceType: Int
    let slicePosition: Double
    let sliceIndex: Int
}

/// A pin as the page draws it: a numbered marker at a point in the scan's millimetres.
struct ViewerPin: Encodable, Sendable {
    let id: String
    let number: Int
    let mm: [Double]
}

/// The object passed to `HoloViewer.loadSlices`.
private struct ViewerSlicesPayload: Encodable {
    let ct: String
    let labels: String?
    let labelValues: [String: Int]
}

/// The case object passed to `HoloViewer.loadCase`.
private struct ViewerCasePayload: Encodable {
    let id: String
    let region: String
    let structures: [ViewerStructurePayload]
    let visible: [String]
    /// A whole mesh to show instead of structures, as a path relative to the page (e.g. "server/<name>.mz3").
    let mesh: String?
    /// True when `mesh` is the textured style: drawn with the tissue shader.
    let meshTextured: Bool?
}

/// A structure as the page reads it: the `Structure` fields, plus its mesh path when it has one, and `textured`
/// when that mesh is drawn with the tissue shader.
private struct ViewerStructurePayload: Encodable {
    let structure: Structure
    let mesh: String?
    let textured: Bool?

    private enum CodingKeys: String, CodingKey { case mesh, textured }

    func encode(to encoder: any Encoder) throws {
        try structure.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(mesh, forKey: .mesh)
        try container.encodeIfPresent(textured, forKey: .textured)
    }
}

/// Forwards page messages to the bridge. Separate object with a weak reference, because
/// `WKUserContentController` keeps its handlers alive.
final class ViewerMessageHandler: NSObject, WKScriptMessageHandler {
    weak var bridge: ViewerBridge?

    init(bridge: ViewerBridge) {
        self.bridge = bridge
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        bridge?.receive(message.body)
    }
}
