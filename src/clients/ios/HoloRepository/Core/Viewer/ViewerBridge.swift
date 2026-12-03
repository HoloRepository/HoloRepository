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
/// Swift → JS: `HoloViewer.loadCase(case)`, `setVisible(ids)`, `resetView()`, `setOpacity(group, value)`.
/// JS → Swift: `{type: "ready"}`, `{type: "tap", id}` (id is null when tapping empty space),
/// `{type: "loaded", id, renderer}` ("meshes" or "placeholder") and `{type: "error", message}`.
/// Calls made before the page reports "ready" are queued and sent in order once it does.
@Observable
final class ViewerBridge {
    /// Name of the script message handler the page posts to (`window.webkit.messageHandlers.holoViewer`).
    static let messageHandlerName = "holoViewer"

    private(set) var isReady = false
    /// The structure last tapped in the 3D view, or nil after tapping empty space.
    private(set) var tappedStructureID: String?
    /// The id of the case the page last finished loading (from its "loaded" message).
    private(set) var loadedCaseID: String?
    /// True when the page drew the last case with the placeholder shapes (no mesh, or no WebGL 2),
    /// so screens can label it as an example rather than the patient's scan.
    private(set) var isShowingPlaceholder = false
    /// Why the page couldn't show the last case's mesh, if it couldn't.
    private(set) var loadError: String?

    @ObservationIgnored private weak var webView: WKWebView?
    @ObservationIgnored private var pendingScripts: [String] = []

    // MARK: Swift → JS

    /// `region` is the study's body part, e.g. "abdomen" (the placeholder viewer uses it to lay out structures).
    /// `meshNames` gives structures their own mesh (structure id → name in `ServerFileCache`), e.g. a server scan
    /// split into organs; structures without one are drawn by the placeholder.
    func loadCase(_ model: StudyModel, region: String, visibleIDs: [String], meshNames: [String: String] = [:]) {
        let structures = model.structures.map {
            ViewerStructurePayload(structure: $0, mesh: meshNames[$0.id].map { ViewerSchemeHandler.serverPrefix + $0 })
        }
        let payload = ViewerCasePayload(id: model.studyId, region: region, structures: structures,
                                        visible: visibleIDs, mesh: nil)
        startLoading()
        send("HoloViewer.loadCase(\(json(payload)))")
    }

    /// Shows one whole mesh, e.g. a server record's coloured mesh. `meshName` is its name in `ServerFileCache`.
    /// The server's mesh has every organ in one piece, so there are no structures to show, hide or tap.
    func loadServerMesh(caseID: String, meshName: String) {
        let payload = ViewerCasePayload(id: caseID, region: "", structures: [], visible: [],
                                        mesh: ViewerSchemeHandler.serverPrefix + meshName)
        startLoading()
        send("HoloViewer.loadCase(\(json(payload)))")
    }

    private func startLoading() {
        tappedStructureID = nil
        loadedCaseID = nil
        isShowingPlaceholder = false
        loadError = nil
    }

    func setVisible(_ ids: [String]) {
        send("HoloViewer.setVisible(\(json(ids)))")
    }

    func resetView() {
        send("HoloViewer.resetView()")
    }

    /// Opacity 0...1 for every structure in a group. The viewer ignores this for lesions.
    func setOpacity(_ group: StructureGroup, _ value: Double) {
        send("HoloViewer.setOpacity(\(json(group.rawValue)), \(min(max(value, 0), 1)))")
    }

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
        case "loaded":
            loadedCaseID = message["id"] as? String
            isShowingPlaceholder = message["renderer"] as? String == "placeholder"
        case "error":
            // For a study the page falls back to the placeholder by itself; a server mesh has no fallback.
            let text = message["message"] as? String ?? "viewer error"
            loadError = text
            print("ViewerBridge: \(text)")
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

/// The case object passed to `HoloViewer.loadCase`.
private struct ViewerCasePayload: Encodable {
    let id: String
    let region: String
    let structures: [ViewerStructurePayload]
    let visible: [String]
    /// A whole mesh to show instead of structures, as a path relative to the page (e.g. "server/<name>.mz3").
    let mesh: String?
}

/// A structure as the page reads it: the `Structure` fields, plus its mesh path when it has one.
private struct ViewerStructurePayload: Encodable {
    let structure: Structure
    let mesh: String?

    private enum CodingKeys: String, CodingKey { case mesh }

    func encode(to encoder: any Encoder) throws {
        try structure.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(mesh, forKey: .mesh)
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
