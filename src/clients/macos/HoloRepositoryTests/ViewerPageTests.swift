import AppKit
import Foundation
import Testing
@testable import HoloRepository

private typealias Reply = PretendServer.Reply

/// The viewer: the app's side of it, and the page (`WebViewer/viewer.js`, with NiiVue) running in a real web view,
/// driven the way the app drives it. Server results come from the pretend server.
@MainActor
@Suite(.serialized)
final class ViewerPageTests {
    let folder: TestFolder
    /// The last test's windows, closed when the next test starts (on the main thread, as windows must be).
    private static var windows: [NSWindow] = []

    init() throws {
        Self.windows.removeAll()
        folder = try TestFolder()
    }

    /// A viewer whose page is ready, drawing into a window as in the app (never shown).
    private func makeViewer(waitForPage: Bool = true, startTimeout: Duration = .seconds(30)) async -> ViewerController {
        let viewer = ViewerController(startTimeout: startTimeout)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentView = viewer.webView
        Self.windows.append(window)
        if waitForPage { #expect(await waitUntil(20) { viewer.status == .idle }) }
        return viewer
    }

    private func loaded(_ viewer: ViewerController) async -> Bool {
        await waitUntil(20) { viewer.status == .ready }
    }

    /// Why the load failed, once it has.
    private func failure(_ viewer: ViewerController) async -> String? {
        _ = await waitUntil(20) { if case .failed = viewer.status { true } else { false } }
        if case .failed(let message) = viewer.status { return message }
        return nil
    }

    private func niftiScan(_ name: String = "ct", _ data: Data = TestNifti.ct) throws -> Scan {
        let file = try folder.write(data, to: "\(name).nii")
        return Scan(name: name, format: .nifti, modality: "", summary: "", imageFiles: [file], contentID: ScanContent.id(nifti: file))
    }

    private func dicomSeries(_ path: String = "series") throws -> Scan {
        let files = try TestDicom.ctSeries().enumerated().map { try folder.write($0.element, to: "\(path)/\($0.offset + 1).dcm") }
        return Scan(name: "CT · Chest", format: .dicom, modality: "CT", summary: "8 slices", imageFiles: files,
                    contentID: ScanContent.id(dicomSeries: "9.9", fileCount: 8))
    }

    // MARK: - Scans

    @Test func aNiftiScanOpensWithItsDetails() async throws {
        let viewer = await makeViewer()
        let scan = try niftiScan()
        viewer.load(scan)
        #expect(viewer.status == .loading("Reading NIfTI file…"))
        #expect(viewer.isShowingSomething)
        #expect(await loaded(viewer))
        #expect(viewer.loadedScan?.id == scan.id)
        #expect(viewer.looksLikeCT)
        #expect(viewer.valueRange == -900...700)
        #expect(viewer.volumeInfo.hasPrefix("16×16×16 voxels · 1.00×1.00×1.00 mm · loaded in "))
        #expect(await waitUntil { viewer.windowCenter != nil && !viewer.locationText.isEmpty })
        #expect(viewer.locationText.hasSuffix(" HU"))
        #expect(viewer.sliceText.hasPrefix("Axial ") && viewer.sliceText.contains(" of 16 · Coronal "))
    }

    @Test func aDicomSeriesIsBuiltIntoAVolume() async throws {
        let viewer = await makeViewer()
        viewer.load(try dicomSeries())
        #expect(viewer.status == .loading("Reading 8 DICOM files…"))
        #expect(await loaded(viewer))
        #expect(viewer.volumeInfo.hasPrefix("16×16×8 voxels · 1.00×1.00×1.00 mm"))
        #expect(viewer.looksLikeCT)
    }

    @Test func aConvertedSeriesIsKeptInMemoryUntilForgotten() async throws {
        let viewer = await makeViewer()
        let series = try dicomSeries()
        viewer.load(series)
        #expect(await loaded(viewer))
        viewer.load(try niftiScan())
        #expect(await waitUntil(20) { viewer.status == .ready && viewer.loadedScan?.format == .nifti })

        // Shown again from memory: its files aren't read.
        try FileManager.default.removeItem(at: folder.url.appending(path: "series"))
        viewer.load(series)
        #expect(await waitUntil(20) { viewer.status == .ready && viewer.loadedScan?.format == .dicom })

        viewer.forget(series)
        viewer.unload()
        viewer.load(series)
        #expect(await failure(viewer) != nil)
    }

    @Test func aFileThatIsNotAScanFailsWithAReason() async throws {
        let viewer = await makeViewer()
        viewer.load(try niftiScan("broken", Data("not a scan".utf8)))
        let message = try #require(await failure(viewer))
        #expect(!message.isEmpty)
    }

    @Test func aScanAskedForBeforeThePageIsReadyOpensOnceItIs() async throws {
        let viewer = await makeViewer(waitForPage: false)
        let scan = try niftiScan()
        #expect(viewer.status == .starting)
        viewer.load(scan)
        #expect(await loaded(viewer))
        #expect(viewer.loadedScan?.id == scan.id)
    }

    @Test func whileAScanOpensTheOldOneIsTakenAway() async throws {
        let viewer = await makeViewer()
        let first = try niftiScan()
        viewer.load(first)
        #expect(await loaded(viewer))
        let second = try niftiScan("second")
        viewer.showOpening(second)
        #expect(viewer.status == .loading("Opening second…"))
        #expect(viewer.loadedScan?.id == second.id)
        #expect(viewer.volumeInfo.isEmpty && viewer.windowCenter == nil && viewer.sliceText.isEmpty)
        viewer.showOpening(second, message: "Downloading second from iCloud…")
        #expect(viewer.status == .loading("Downloading second from iCloud…"))

        var renamed = second
        renamed.name = "Renamed"
        viewer.updateLoadedScan(renamed)
        #expect(viewer.loadedScan?.name == "Renamed")
        viewer.updateLoadedScan(first) // not the one shown: ignored
        #expect(viewer.loadedScan?.id == second.id)
    }

    @Test func closingTheScanEmptiesTheViewer() async throws {
        let viewer = await makeViewer()
        viewer.load(try niftiScan())
        #expect(await loaded(viewer))
        viewer.unload()
        #expect(viewer.status == .idle)
        #expect(viewer.loadedScan == nil && !viewer.isShowingSomething)
        #expect(viewer.volumeInfo.isEmpty && viewer.locationText.isEmpty && viewer.valueRange == nil)
    }

    // MARK: - View controls

    @Test func viewControlsChangeWhatIsShown() async throws {
        let viewer = await makeViewer()
        viewer.load(try niftiScan())
        #expect(await loaded(viewer))
        #expect(await waitUntil { !viewer.sliceText.isEmpty })

        viewer.setLayout(.axial)
        #expect(viewer.layout == .axial)
        #expect(viewer.sliceText.hasPrefix("Slice ") && viewer.sliceText.hasSuffix(" of 16"))
        viewer.setLayout(.coronal)
        #expect(viewer.sliceText.hasPrefix("Slice "))
        viewer.setLayout(.sagittal)
        #expect(viewer.sliceText.hasPrefix("Slice "))
        viewer.setLayout(.render)
        #expect(viewer.sliceText.isEmpty)

        viewer.setTool(.measurement)
        #expect(viewer.tool == .measurement)

        // Bone and Skin show in 3D; picking a window there goes back to Standard, so the window shows.
        viewer.setLayout(.multiplanar)
        viewer.setRenderPreset(.bone)
        #expect(viewer.renderPreset == .bone)
        #expect(viewer.layout == .render)
        viewer.applyWindow(center: 400, width: 1800)
        #expect(viewer.renderPreset == .standard)
        #expect(await waitUntil { viewer.windowCenter == 400 && viewer.windowWidth == 1800 })

        viewer.setRenderPreset(.skin)
        viewer.resetView()
        #expect(viewer.renderPreset == .standard)

        viewer.setLighting(0.3)
        #expect(viewer.lighting == 0.3)
        viewer.setCutaway(true)
        #expect(viewer.cutaway)

        viewer.setLayout(.axial)
        viewer.lookFrom(.left) // only the 3D view turns
        #expect(viewer.layout == .render)

        viewer.deleteAllMeasurements()
        viewer.deleteMeasurement(Measurement(id: 1, millimetres: 10, view: "Axial"))
        viewer.goTo(Measurement(id: 1, millimetres: 10, view: "Axial"))
        try await Task.sleep(for: .milliseconds(100))
        #expect(viewer.status == .ready) // the page took every change without an error
    }

    /// Drags from the middle of the canvas by `dx`, `dy` CSS pixels, as the mouse would, and returns where the 3D view is moved to.
    private func dragAcrossTheMiddle(_ viewer: ViewerController, dx: Double, dy: Double) async throws -> [Double] {
        let script = """
            const canvas = document.getElementById('gl')
            const rect = canvas.getBoundingClientRect()
            const x = rect.left + rect.width / 2, y = rect.top + rect.height / 2
            canvas.dispatchEvent(new MouseEvent('mousedown', { clientX: x, clientY: y, button: 0, buttons: 1, bubbles: true, cancelable: true }))
            window.dispatchEvent(new MouseEvent('mousemove', { clientX: x + dx, clientY: y + dy, bubbles: true }))
            window.dispatchEvent(new MouseEvent('mouseup', { clientX: x + dx, clientY: y + dy, button: 0, bubbles: true }))
            return window.holo.modelOffset()
            """
        let offset = try await viewer.webView.callAsyncJavaScript(script, arguments: ["dx": dx, "dy": dy], in: nil, contentWorld: .page)
        return (offset as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
    }

    @Test func panMovesThe3DViewAndResetPutsItBack() async throws {
        let viewer = await makeViewer()
        viewer.load(try niftiScan())
        #expect(await loaded(viewer))
        viewer.setLayout(.render)

        viewer.setTool(.crosshair) // Point turns the model instead
        #expect(try await dragAcrossTheMiddle(viewer, dx: 40, dy: 0) == [0, 0, 0])

        viewer.setTool(.pan)
        let moved = try await dragAcrossTheMiddle(viewer, dx: 40, dy: 20)
        #expect(moved.count == 3)
        #expect(moved[0] < 0 && moved[1] < 0 && moved[2] == 0) // right and down (NiiVue mirrors x)

        viewer.resetView()
        try await Task.sleep(for: .milliseconds(50))
        let offset = try await viewer.webView.callAsyncJavaScript("return window.holo.modelOffset()", arguments: [:], in: nil, contentWorld: .page)
        #expect((offset as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } == [0, 0, 0])
        #expect(viewer.status == .ready)
    }

    @Test func panKeepsMovingTheModelWhenTheDragLeavesThe3DView() async throws {
        try await PretendServer.run(Self.result()) {
            let viewer = await makeViewer()
            viewer.loadResult(job())
            #expect(await loaded(viewer))
            viewer.setLayout(.multiplanar)
            viewer.setTool(.pan)
            // Starts in the middle of the 3D view, then goes left out of the window, further, and back.
            let script = """
                const wait = (ms) => new Promise((done) => setTimeout(done, ms))
                let view = null
                for (let i = 0; i < 30 && !view; i++) { await wait(100); view = window.holo.modelViewport() }
                if (!view) return null
                const canvas = document.getElementById('gl')
                const rect = canvas.getBoundingClientRect()
                const x = rect.left + (view[0] + view[2] / 2) * rect.width / canvas.width
                const y = rect.top + (canvas.height - 1 - (view[1] + view[3] / 2)) * rect.height / canvas.height
                const across = []
                const move = (clientX) => {
                  window.dispatchEvent(new MouseEvent('mousemove', { clientX, clientY: y, bubbles: true }))
                  across.push(window.holo.modelOffset()[0])
                }
                canvas.dispatchEvent(new MouseEvent('mousedown', { clientX: x, clientY: y, button: 0, buttons: 1, bubbles: true, cancelable: true }))
                move(-20)
                move(-60)
                move(x)
                window.dispatchEvent(new MouseEvent('mouseup', { clientX: x, clientY: y, button: 0, bubbles: true }))
                return across
                """
            let result = try await viewer.webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
            let across = try #require((result as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue })
            try #require(across.count == 3)
            // Left moves the model left, which NiiVue keeps as a larger x; it keeps up outside the window, and comes back.
            #expect(across[0] > 0)
            #expect(across[1] > across[0])
            #expect(abs(across[2]) < 0.001)
        }
    }

    @Test func windowNumbersHaveAsManyDecimalsAsTheScanNeeds() async throws {
        let viewer = await makeViewer()
        #expect(viewer.windowNumber(40.4) == "40") // no scan: as for CT
        viewer.load(try niftiScan("small", TestNifti.file { x, _, _ in Int16(x * 3) })) // 0 to 45
        #expect(await loaded(viewer))
        #expect(viewer.windowNumber(12.5) == "12.50")
        viewer.load(try niftiScan())
        #expect(await waitUntil(20) { viewer.status == .ready && viewer.valueRange?.lowerBound == -900 })
        #expect(viewer.windowNumber(-1234.4) == "-1234")
    }

    // MARK: - Server results

    /// A finished job's files: the CT, its label map (liver, spleen and aorta), their names and volumes,
    /// and a textured model with the table of which faces are which organ.
    nonisolated static func result(files: [String: PretendServer.Reply] = [:]) -> @Sendable (PretendServer.Request) -> PretendServer.Reply {
        let labels = TestNifti.file { x, y, z in
            guard (2..<14).contains(z) else { return 0 }
            if (3..<6).contains(x) && (3..<13).contains(y) { return 1 }
            if (10..<13).contains(x) && (3..<13).contains(y) { return 3 }
            return (6..<10).contains(x) && (6..<10).contains(y) ? 6 : 0
        }
        let mesh = TestMesh.organs([1, 3, 6])
        let standard: [String: PretendServer.Reply] = [
            "/files/ct1": .file(TestNifti.ct),
            "/files/lab1": .file(labels),
            "/files/tab1": .json(#"{"1": {"name": "liver", "ml": 1520.5, "tissue": "liver"}, "3": {"name": "spleen", "ml": 210, "tissue": "spleen"}, "6": {"name": "aorta", "tissue": "artery"}}"#),
            "/files/mesh1": .file(mesh.model),
            "/files/abc-mesh_parts": .json(mesh.parts),
        ]
        let replies = standard.merging(files) { _, new in new }
        return { request in replies[request.url.path] ?? .notFound }
    }

    private func job(_ files: [(id: String, type: String, style: String?)] = [("ct1", "nifti", nil), ("lab1", "nifti_segmented", nil),
                                                                             ("tab1", "label_table", nil), ("mesh1", "mz3", "textured"),
                                                                             ("abc-mesh_parts", "mesh_parts", nil)],
                     server: URL = PretendServer.address) -> ServerJob {
        var job = ServerJob.make(serverID: "srv1", state: .done, server: server)
        job.resultFiles = files.map { ServerClient.FileRecord(id: $0.id, fileType: $0.type, meshStyle: $0.style) }
        return job
    }

    @Test func organsAreGroupedByTheirTissue() async throws {
        let job = job()
        let table = #"{"1": {"name": "aorta", "tissue": "artery"}, "3": {"name": "right rib 5", "tissue": "bone"}, "6": {"name": "left kidney cyst", "tissue": "other"}}"#
        try await PretendServer.run(Self.result(files: ["/files/tab1": .json(table)])) {
            let viewer = await makeViewer()
            viewer.loadResult(job)
            #expect(await loaded(viewer))
            let groups = OrganGroup.grouping(viewer.organs)
            #expect(groups.map(\.name) == ["Blood Vessels", "Bones", "Other Structures"])
            #expect(groups.map { $0.allOrgans.map(\.name) } == [["Aorta"], ["Right rib 5"], ["Left kidney cyst"]])
        }
    }

    @Test func anUnknownOrMissingTissueIsListedUnderOtherStructures() async throws {
        let job = job()
        let table = #"{"1": {"name": "liver", "tissue": "cartilage"}, "3": {"name": "spleen"}, "6": {"name": "aorta", "tissue": "artery"}}"#
        try await PretendServer.run(Self.result(files: ["/files/tab1": .json(table)])) {
            let viewer = await makeViewer()
            viewer.loadResult(job)
            #expect(await loaded(viewer))
            #expect(viewer.organs.map(\.tissue) == ["artery", "other", "other"])
            #expect(OrganGroup.grouping(viewer.organs).map(\.name) == ["Blood Vessels", "Other Structures"])
        }
    }

    @Test func meshPartsComeFromTheRecordsFile() async throws {
        let requests = try await PretendServer.run(Self.result()) {
            let viewer = await makeViewer()
            viewer.loadResult(job())
            #expect(await loaded(viewer))
            #expect(viewer.hidesOrgansIn3D)
        }
        #expect(requests.contains { $0.url.path == "/files/abc-mesh_parts" })
        #expect(!requests.contains { $0.url.path.hasPrefix("/viewer/mesh-parts") })
    }

    @Test func noMeshPartsFileMeansNoParts() async throws {
        let requests = try await PretendServer.run(Self.result()) {
            let viewer = await makeViewer()
            viewer.loadResult(job([("ct1", "nifti", nil), ("lab1", "nifti_segmented", nil), ("tab1", "label_table", nil), ("mesh1", "mz3", "textured")]))
            #expect(await loaded(viewer))
            #expect(viewer.showsMesh)
            #expect(!viewer.hidesOrgansIn3D)
        }
        #expect(requests.contains { $0.url.path == "/files/mesh1" })
        #expect(!requests.contains { $0.url.path == "/files/abc-mesh_parts" || $0.url.path.hasPrefix("/viewer/mesh-parts") })
    }

    @Test func badMeshPartsLeaveTheMeshShown() async throws {
        for reply in [PretendServer.Reply.notFound, .json("not json")] {
            try await PretendServer.run(Self.result(files: ["/files/abc-mesh_parts": reply])) {
                let viewer = await makeViewer()
                viewer.loadResult(job())
                #expect(await loaded(viewer))
                #expect(viewer.showsMesh)
                #expect(!viewer.hidesOrgansIn3D) // organs can't be hidden one by one in 3D
                #expect(viewer.organs.count == 3)
            }
        }
    }

    @Test func aResultShowsTheOrgansTheServerFound() async throws {
        let job = job()
        let requests = try await PretendServer.run(Self.result()) {
            let viewer = await makeViewer()
            viewer.loadResult(job)
            #expect(viewer.status == .loading("Opening the results…"))
            #expect(viewer.loadedResult?.id == job.id && viewer.isShowingSomething)
            #expect(await loaded(viewer))
            #expect(viewer.organs.map(\.name) == ["Aorta", "Liver", "Spleen"])
            #expect(viewer.organs.map(\.tissue) == ["artery", "liver", "spleen"])
            #expect(viewer.organs.map(\.millilitres) == [nil, 1520.5, 210])
            #expect(viewer.hidesOrgansIn3D)
            #expect(viewer.showsMesh)
            #expect(viewer.looksLikeCT)
            #expect(viewer.loadedScan == nil)

            let aorta = viewer.organs[0], liver = viewer.organs[1], spleen = viewer.organs[2]
            viewer.setHidden(liver, true)
            #expect(viewer.hiddenOrgans == [liver.id])
            viewer.showOnly([liver])
            #expect(viewer.hiddenOrgans == [aorta.id, spleen.id])
            viewer.show(viewer.organs)
            #expect(viewer.hiddenOrgans.isEmpty && !viewer.canShow(viewer.organs))

            viewer.setOpacity([liver, spleen], 0.4)
            #expect(viewer.opacity(of: liver) == 0.4 && viewer.opacity(of: aorta) == 1)
            viewer.setOpacity([liver], 1.5)
            #expect(viewer.opacity(of: liver) == 1)

            // Show All makes organs solid again as well as showing them, but only the ones it is given.
            viewer.setOpacity([liver, aorta], 0)
            viewer.setHidden(liver, true)
            viewer.show([liver])
            #expect(viewer.opacity(of: liver) == 1 && viewer.hiddenOrgans.isEmpty)
            #expect(viewer.opacity(of: aorta) == 0 && viewer.canShow(viewer.organs))
            viewer.show(viewer.organs)
            #expect(viewer.organs.allSatisfy { viewer.opacity(of: $0) == 1 })

            let before = viewer.locationText
            viewer.goTo(liver)
            #expect(viewer.selectedOrganID == liver.id)
            #expect(await waitUntil { viewer.locationText != before })

            #expect(viewer.showsColours)
            viewer.toggleColours()
            #expect(!viewer.showsColours && viewer.labelOpacity == 0)
            viewer.toggleColours()
            #expect(viewer.labelOpacity == 0.5)
            viewer.setMeshOpacity(0.5)
            #expect(viewer.meshOpacity == 0.5)
            try await Task.sleep(for: .milliseconds(100))
            #expect(viewer.status == .ready)

            var renamed = job
            renamed.name = "Liver check"
            viewer.updateLoadedResult(renamed)
            #expect(viewer.loadedResult?.displayName == "Liver check")
        }
        #expect(Set(requests.map(\.url.path)).isSuperset(of: ["/files/ct1", "/files/lab1", "/files/tab1", "/files/mesh1", "/files/abc-mesh_parts"]))
        #expect(!requests.contains { $0.url.path.hasPrefix("/viewer/mesh-parts") })
    }

    /// How many loaded files NiiVue still keeps a note of, with the whole file in it.
    private func imagesKept(_ viewer: ViewerController) async throws -> Int {
        let count = try await viewer.webView.callAsyncJavaScript("return window.holo.imagesKept()", arguments: [:], in: nil, contentWorld: .page)
        return (count as? NSNumber)?.intValue ?? -1
    }

    @Test func openingOneThingAfterAnotherDoesNotKeepTheOldFiles() async throws {
        let job = job()
        _ = try await PretendServer.run(Self.result()) {
            let viewer = await makeViewer()
            for _ in 0..<3 {
                viewer.load(try niftiScan())
                #expect(await waitUntil(20) { viewer.status == .ready && viewer.loadedScan != nil })
                #expect(try await imagesKept(viewer) == 1) // the scan shown, nothing from before
                viewer.loadResult(job)
                #expect(await waitUntil(20) { viewer.status == .ready && viewer.loadedResult != nil })
                #expect(try await imagesKept(viewer) == 2) // its CT and label map
            }
            viewer.unload()
            #expect(await waitUntil { viewer.status == .idle })
            try await Task.sleep(for: .milliseconds(100))
            #expect(try await imagesKept(viewer) == 0)
        }
    }

    @Test func aResultSeenAMomentAgoIsShownFromMemory() async throws {
        let job = job()
        let requests = try await PretendServer.run(Self.result()) {
            let viewer = await makeViewer()
            viewer.loadResult(job)
            #expect(await loaded(viewer))
            viewer.load(try niftiScan())
            #expect(await waitUntil(20) { viewer.status == .ready && viewer.loadedScan != nil })
            viewer.loadResult(job)
            #expect(await waitUntil(20) { viewer.status == .ready && viewer.loadedResult != nil })
            #expect(PretendServer.requests.filter { $0.url.path == "/files/ct1" }.count == 1)

            viewer.forget(job)
            viewer.unload()
            viewer.loadResult(job)
            #expect(await waitUntil(20) { viewer.status == .ready && viewer.loadedResult != nil })
        }
        #expect(requests.filter { $0.url.path == "/files/ct1" }.count == 2)
    }

    @Test func organNamesComeOnlyFromTheResultsTable() async throws {
        // The app has no names of its own: a label the table doesn't list is only a number.
        let table = #"{"1": {"name": "liver", "tissue": "liver"}, "3": {"name": "spleen", "tissue": "spleen"}}"#
        try await PretendServer.run(Self.result(files: ["/files/tab1": .json(table)])) {
            let viewer = await makeViewer()
            viewer.loadResult(job([("ct1", "nifti", nil), ("lab1", "nifti_segmented", nil), ("tab1", "label_table", nil)]))
            #expect(await loaded(viewer))
            #expect(viewer.organs.map(\.name) == ["Liver", "Spleen", "Structure 6"])
            #expect(viewer.organs.map(\.tissue) == ["liver", "spleen", "other"])
            #expect(!viewer.hidesOrgansIn3D)
            #expect(!viewer.showsMesh)
        }
    }

    @Test func aResultWithoutATableNamesEveryLabelByItsNumber() async throws {
        try await PretendServer.run(Self.result()) {
            let viewer = await makeViewer()
            viewer.loadResult(job([("ct1", "nifti", nil), ("lab1", "nifti_segmented", nil)]))
            #expect(await loaded(viewer))
            #expect(viewer.organs.map(\.name) == ["Structure 1", "Structure 3", "Structure 6"])
            #expect(viewer.organs.allSatisfy { $0.millilitres == nil })
        }
    }

    @Test func aModelThatDoesNotMatchItsTableStillShows() async throws {
        let wrongTable: [String: PretendServer.Reply] = ["/files/abc-mesh_parts": .json(#"[{"label": 1, "first_face": 0, "face_count": 2}]"#)]
        let requests = try await PretendServer.run(Self.result(files: wrongTable)) {
            let viewer = await makeViewer()
            viewer.loadResult(job())
            #expect(await loaded(viewer))
            #expect(viewer.showsMesh)
            #expect(!viewer.hidesOrgansIn3D) // organs can't be hidden one by one in 3D
            #expect(viewer.organs.count == 3)
        }
        #expect(requests.contains { $0.url.path == "/files/abc-mesh_parts" }) // the table was read, and didn't match
    }

    @Test func aRecordWithOnlyAColouredMeshShowsNoMesh() async throws {
        let requests = try await PretendServer.run(Self.result()) {
            let viewer = await makeViewer()
            viewer.loadResult(job([("ct1", "nifti", nil), ("lab1", "nifti_segmented", nil), ("tab1", "label_table", nil),
                                   ("mesh1", "mz3", "coloured"), ("abc-mesh_parts", "mesh_parts", nil)]))
            #expect(await loaded(viewer))
            #expect(!viewer.showsMesh)
            #expect(!viewer.hidesOrgansIn3D)
            #expect(viewer.organs.count == 3) // the slices are shown
            #expect(viewer.status == .ready)
        }
        #expect(!requests.contains { $0.url.path == "/files/mesh1" || $0.url.path == "/files/abc-mesh_parts" })
    }

    @Test func aResultTheServerNoLongerHasFails() async throws {
        try await PretendServer.run(Self.result(files: ["/files/ct1": .notFound])) {
            let viewer = await makeViewer()
            viewer.loadResult(job())
            #expect(await failure(viewer) == "The server no longer has this result. Its data may have been cleared.")
            #expect(viewer.loadedResult != nil) // its title stays with the message
        }
    }

    @Test func aResultFromAServerThatIsOffFails() async throws {
        let viewer = await makeViewer()
        viewer.loadResult(job(server: URL(string: "http://127.0.0.1:59998")!))
        let message = await failure(viewer)
        #expect(message?.hasPrefix("Can't reach the server at http://127.0.0.1:59998") == true)
    }

    @Test func aResultWithoutFilesCanNotBeShown() async throws {
        let viewer = await makeViewer()
        viewer.loadResult(job([]))
        #expect(viewer.status == .failed("The server didn't list this job's files. It may be a different version of the server."))
    }

    @Test func aResultAskedForBeforeThePageIsReadyOpensOnceItIs() async throws {
        try await PretendServer.run(Self.result()) {
            let viewer = await makeViewer(waitForPage: false)
            viewer.loadResult(job())
            #expect(await loaded(viewer))
            #expect(viewer.organs.count == 3)
        }
    }

    // MARK: - What the page reports

    /// Posts a message to the app as the page does.
    private func pageSays(_ viewer: ViewerController, _ message: String) async throws {
        _ = try await viewer.webView.callAsyncJavaScript("window.webkit.messageHandlers.holo.postMessage(\(message))",
                                                         arguments: [:], in: nil, contentWorld: .page)
    }

    /// The organs found by pointing all over the 3D view.
    private func organsFoundIn3D(_ viewer: ViewerController) async throws -> Set<Int> {
        let script = """
            const found = new Set()
            for (let i = 0; i <= 60; i++) for (let j = 0; j <= 60; j++) found.add(window.holo.organIn3DAt(i / 60, j / 60))
            found.delete(0)
            return [...found]
            """
        let labels = try await viewer.webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        return Set((labels as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue } ?? [])
    }

    @Test func pointingAtTheModelFindsEachOrgan() async throws {
        try await PretendServer.run(Self.result()) {
            let viewer = await makeViewer()
            viewer.loadResult(job())
            #expect(await loaded(viewer))
            viewer.setLayout(.render)
            var found: Set<Int> = []
            for _ in 0..<50 where found.count < 3 {
                try await Task.sleep(for: .milliseconds(100))
                found = try await organsFoundIn3D(viewer)
            }
            #expect(found == [1, 3, 6]) // liver, spleen and aorta, and nothing that isn't an organ
        }
    }

    /// Rests the pointer on an organ in the 3D model, as the mouse would, and returns the name shown; nil if none is.
    private func pointAtAnOrganIn3D(_ viewer: ViewerController) async throws -> String? {
        let script = """
            const canvas = document.getElementById('gl')
            const tip = document.getElementById('organ-name')
            const rect = canvas.getBoundingClientRect()
            const wait = (ms) => new Promise((done) => setTimeout(done, ms))
            for (let i = 1; i < 30; i++) for (let j = 1; j < 30; j++) {
              const label = window.holo.organIn3DAt(i / 30, j / 30)
              if (!label) continue
              const view = window.holo.modelViewport()
              const x = view[0] + i / 30 * view[2], y = canvas.height - 1 - (view[1] + j / 30 * view[3])
              const clientX = rect.left + x * rect.width / canvas.width, clientY = rect.top + y * rect.height / canvas.height
              canvas.dispatchEvent(new PointerEvent('pointermove', { clientX, clientY, pointerType: 'mouse', bubbles: true }))
              await wait(200) // the name comes once the pointer rests
              return tip.hidden ? null : tip.textContent
            }
            return null
            """
        return try await viewer.webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page) as? String
    }

    private func organNameShown(_ viewer: ViewerController) async throws -> Bool {
        try await Task.sleep(for: .milliseconds(150)) // the page has been told
        let hidden = try await viewer.webView.callAsyncJavaScript("return document.getElementById('organ-name').hidden",
                                                                  arguments: [:], in: nil, contentWorld: .page)
        return (hidden as? Bool) == false
    }

    @Test func anOrgansNameGoesWhenTheViewChangesUnderThePointer() async throws {
        try await PretendServer.run(Self.result()) {
            let viewer = await makeViewer()
            viewer.loadResult(job())
            #expect(await loaded(viewer))
            let changes: [(String, () -> Void)] = [
                ("Reset", { viewer.resetView() }),
                ("Look from", { viewer.lookFrom(.left) }),
                ("a layout", { viewer.setLayout(.multiplanar) }),
                ("hiding organs", { viewer.setHidden(viewer.organs, true) }),
                ("going to an organ", { if let liver = viewer.organs.first { viewer.goTo(liver) } }),
                ("fading organs", { viewer.setOpacity(viewer.organs, 0.3) }),
            ]
            for (change, make) in changes {
                viewer.setHidden(viewer.organs, false)
                viewer.setLayout(.render)
                var name: String?
                for _ in 0..<30 where name == nil { // until the model is drawn
                    try await Task.sleep(for: .milliseconds(100))
                    name = try await pointAtAnOrganIn3D(viewer)
                }
                #expect(name != nil, "no organ's name shown before \(change)")
                make()
                #expect(try await !organNameShown(viewer), "the name stayed after \(change)")
            }
        }
    }

    @Test func theAppFollowsWhatThePageReports() async throws {
        try await PretendServer.run(Self.result()) {
            let viewer = await makeViewer()
            viewer.loadResult(job())
            #expect(await loaded(viewer))
            let liver = try #require(viewer.organs.first { $0.name == "Liver" })

            // An organ clicked in the 3D model; then beside the model.
            try await pageSays(viewer, "{ type: 'organClicked', id: \(liver.id) }")
            #expect(await waitUntil { viewer.selectedOrganID == liver.id })
            #expect(viewer.organClicks == 1)
            try await pageSays(viewer, "{ type: 'organClicked', id: 0 }")
            #expect(await waitUntil { viewer.selectedOrganID == nil })
            #expect(viewer.organClicks == 1)

            // Lines drawn with the Measure tool (one without an id is left out).
            try await pageSays(viewer, "{ type: 'measurements', items: [{ id: 4, distance: 12.34, view: 'Axial' }, { distance: 3 }] }")
            #expect(await waitUntil { !viewer.measurements.isEmpty })
            #expect(viewer.measurements.map(\.title) == ["12.3 mm"])
            #expect(viewer.measurements.first?.view == "Axial")

            // The page leaving Bone for Standard itself (the brightness was dragged in the 3D view).
            viewer.setRenderPreset(.bone)
            try await pageSays(viewer, "{ type: 'renderPreset', value: 'standard' }")
            #expect(await waitUntil { viewer.renderPreset == .standard })

            // Reports from a load that was replaced are ignored.
            let info = viewer.volumeInfo
            try await pageSays(viewer, "{ type: 'loaded', id: 9999, info: 'old' }")
            try await pageSays(viewer, "{ type: 'log', message: 'Only written to the log' }")
            try await pageSays(viewer, "{ type: 'something new' }")
            try await Task.sleep(for: .milliseconds(100))
            #expect(viewer.volumeInfo == info)
            #expect(viewer.status == .ready)
        }
    }

    @Test func filesDroppedOnTheViewerAreHandedToTheApp() async throws {
        let viewer = await makeViewer()
        var dropped: [URL] = []
        viewer.onDropFiles = { dropped = $0 }
        #expect(viewer.onDropFiles != nil)
        let file = try folder.write(TestNifti.ct, to: "dropped.nii")

        let drag = FakeDrag(files: [file])
        let view = viewer.webView
        #expect(view.draggingEntered(drag) == .copy)
        #expect(view.draggingUpdated(drag) == .copy)
        #expect(view.prepareForDragOperation(drag))
        #expect(view.performDragOperation(drag))
        view.concludeDragOperation(drag)
        #expect(dropped.map(\.lastPathComponent) == ["dropped.nii"])

        // Text, not files: not taken.
        let text = FakeDrag(text: "hello")
        #expect(view.draggingEntered(text) == [])
        #expect(view.draggingUpdated(text) == [])
        #expect(!view.prepareForDragOperation(text))
        #expect(!view.performDragOperation(text))
        view.draggingExited(text)
    }

    // MARK: - When the page stops

    /// What WebKit does when the page's process ends (it ran out of memory, say).
    private func pageStopped(_ viewer: ViewerController) {
        viewer.webView.navigationDelegate?.webViewWebContentProcessDidTerminate?(viewer.webView)
    }

    @Test func afterThePageStopsTheScanIsShownAgain() async throws {
        let viewer = await makeViewer()
        let scan = try niftiScan()
        viewer.load(scan)
        #expect(await loaded(viewer))
        pageStopped(viewer)
        #expect(viewer.status == .starting)
        #expect(viewer.volumeInfo.isEmpty && viewer.measurements.isEmpty)
        #expect(await loaded(viewer))
        #expect(viewer.loadedScan?.id == scan.id)
    }

    @Test func thePageIsNeverReloaded() async throws {
        let viewer = await makeViewer()
        let scan = try niftiScan()
        viewer.load(scan)
        #expect(await loaded(viewer))
        // A mark left in the page, which a page loaded again wouldn't have.
        _ = try await viewer.webView.callAsyncJavaScript("window.marked = true", arguments: [:], in: nil, contentWorld: .page)
        let refused = viewer.navigationsRefused
        viewer.webView.reload() // as the page's Reload menu item would
        #expect(await waitUntil { viewer.navigationsRefused == refused + 1 })
        let marked = try await viewer.webView.callAsyncJavaScript("return window.marked === true", arguments: [:], in: nil, contentWorld: .page)
        #expect(marked as? Bool == true)
        #expect(viewer.status == .ready)
        #expect(viewer.loadedScan?.id == scan.id)
    }

    @Test func aPageThatStartsAgainShowsTheScanAgain() async throws {
        let viewer = await makeViewer()
        let scan = try niftiScan()
        viewer.load(scan)
        #expect(await loaded(viewer))
        try await pageSays(viewer, "{ type: 'ready' }") // as a page that was loaded again says
        #expect(await waitUntil { viewer.status != .ready })
        #expect(await loaded(viewer))
        #expect(viewer.loadedScan?.id == scan.id)
    }

    @Test func aPageThatCanNoLongerDrawIsLoadedAgain() async throws {
        let viewer = await makeViewer()
        let scan = try niftiScan()
        viewer.load(scan)
        #expect(await loaded(viewer))
        try await pageSays(viewer, "{ type: 'contextLost' }")
        #expect(await waitUntil { viewer.status == .starting })
        #expect(viewer.volumeInfo.isEmpty)
        #expect(await loaded(viewer))
        #expect(viewer.loadedScan?.id == scan.id)
    }

    @Test func aPageThatKeepsLosingItsDrawingIsNotReloadedForEver() async throws {
        let viewer = await makeViewer()
        viewer.load(try niftiScan())
        #expect(await loaded(viewer))
        try await pageSays(viewer, "{ type: 'contextLost' }")
        #expect(await waitUntil { viewer.status == .starting })
        #expect(await loaded(viewer))
        // Lost again right after: the scan is likely the cause, so it isn't opened a third time.
        try await pageSays(viewer, "{ type: 'contextLost' }")
        #expect(await failure(viewer) == "The viewer stopped drawing twice in a short time, so this scan wasn't opened again. It may be too large to show on this Mac.")
        #expect(viewer.loadedScan == nil)
    }

    @Test func whatTheOldPageSaysWhileTheNewOneStartsIsIgnored() async throws {
        let viewer = await makeViewer()
        viewer.load(try niftiScan())
        #expect(await loaded(viewer))
        pageStopped(viewer)
        viewer.handle(["type": "window", "center": 40.0, "width": 400.0])
        viewer.handle(["type": "location", "text": "old"])
        viewer.handle(["type": "measurements", "items": [["id": 1, "distance": 5.0, "view": "Axial"]]])
        viewer.handle(["type": "renderPreset", "value": "bone"])
        #expect(viewer.windowCenter == nil && viewer.windowWidth == nil)
        #expect(viewer.locationText.isEmpty)
        #expect(viewer.measurements.isEmpty)
        #expect(viewer.renderPreset == .standard)
    }

    @Test func anotherScanChosenWhileThePageRestartsIsTheOneShown() async throws {
        let viewer = await makeViewer()
        let first = try niftiScan("first")
        let second = try niftiScan("second")
        viewer.load(first)
        #expect(await loaded(viewer))
        pageStopped(viewer)
        viewer.showOpening(second) // chosen meanwhile; its files are still being checked
        #expect(await waitUntil(20) { viewer.status == .idle })
        try await Task.sleep(for: .milliseconds(300))
        #expect(viewer.status == .idle) // the first one isn't opened behind the user's back
        #expect(viewer.loadedScan?.id == second.id)
        viewer.load(second)
        #expect(await loaded(viewer))
        #expect(viewer.loadedScan?.id == second.id)
    }

    @Test func aScanAskedForWhileThePageRestartsIsKeptIfItStopsAgain() async throws {
        let viewer = await makeViewer()
        let first = try niftiScan("first")
        let second = try niftiScan("second")
        viewer.load(first)
        #expect(await loaded(viewer))
        pageStopped(viewer)
        viewer.load(second) // waits for the page
        pageStopped(viewer)
        #expect(await loaded(viewer))
        #expect(viewer.loadedScan?.id == second.id)
    }

    @Test func aPageThatCanNotStartSaysWhyAndStartsAgainWhenAsked() async throws {
        let viewer = await makeViewer(waitForPage: false)
        viewer.handle(["type": "startFailed", "message": "Unable to initialize WebGL2"])
        #expect(viewer.status == .failed("The viewer couldn't start. (Unable to initialize WebGL2) Click Try Again to start it again."))
        #expect(viewer.startFailed)
        viewer.load(try niftiScan()) // starts it again
        #expect(!viewer.startFailed)
        #expect(await loaded(viewer))
    }

    @Test func closingTheScanKeepsSayingThePageCouldNotStart() async throws {
        let viewer = await makeViewer(waitForPage: false, startTimeout: .zero)
        #expect(await failure(viewer) != nil)
        viewer.unload() // the user picked nothing, or another sidebar row
        #expect(viewer.startFailed)
        if case .failed = viewer.status {} else { Issue.record("Expected failed, got \(viewer.status)") }
    }

    @Test func aPageThatNeverSaysItIsReadyIsNotWaitedForForEver() async throws {
        let viewer = await makeViewer(waitForPage: false, startTimeout: .zero)
        #expect(await failure(viewer) == "The viewer couldn't start. It didn't start in time. Click Try Again to start it again.")
        #expect(viewer.startAgainIfFailed())
        #expect(viewer.status == .starting)
        #expect(await waitUntil(20) { viewer.status == .idle || viewer.startFailed })
    }

    @Test func aScanThatStopsThePageWhileOpeningIsNotOpenedAgain() async throws {
        let viewer = await makeViewer()
        viewer.load(try dicomSeries())
        pageStopped(viewer) // while it is still being read
        #expect(await failure(viewer) == "The viewer stopped while opening this scan. The scan may be too large to show on this Mac.")
        #expect(viewer.loadedScan == nil)

        // Opening another scan meanwhile clears the message.
        let viewer2 = await makeViewer()
        viewer2.load(try dicomSeries("other"))
        pageStopped(viewer2)
        viewer2.load(try niftiScan())
        #expect(await loaded(viewer2))
    }

    @Test func resultsThatStopThePageWhileOpeningSaySo() async throws {
        try await PretendServer.run(Self.result(files: ["/files/ct1": Reply(status: 200, body: TestNifti.ct, delay: 1, contentType: "application/octet-stream")])) {
            let viewer = await makeViewer()
            let job = job()
            viewer.loadResult(job)
            pageStopped(viewer)
            #expect(await failure(viewer) == "The viewer stopped while opening these results. They may be too large to show on this Mac.")
            #expect(viewer.loadedResult?.id == job.id) // its title stays with the message
        }
    }

    // MARK: - Names and numbers

    @Test func layoutsToolsAndCameraSidesAreInScreenOrder() {
        #expect(SliceLayout.allCases.map(\.title) == ["Axial", "Coronal", "Sagittal", "3D", "All views"])
        #expect(SliceLayout.allCases.map(\.shortcut) == ["1", "2", "3", "4", "5"])
        #expect(SliceLayout.allCases.allSatisfy { !$0.help.isEmpty && !$0.symbol.isEmpty && $0.id == $0.rawValue })
        #expect(MouseTool.allCases.map(\.title) == ["Point", "Pan", "Measure"])
        #expect(MouseTool.allCases.map(\.shortcut) == ["1", "2", "3"])
        #expect(MouseTool.allCases.allSatisfy { !$0.help.isEmpty && !$0.symbol.isEmpty && $0.id == $0.rawValue })
        #expect(CameraView.allCases.map(\.shortcut) == ["1", "2", "3", "4", "5", "6"])
        #expect(CameraView.allCases.allSatisfy { !$0.title.isEmpty && !$0.help.isEmpty && $0.id == $0.rawValue })
        #expect(RenderPreset.allCases.map(\.title) == ["Standard", "Bone", "Skin"])
        #expect(RenderPreset.allCases.allSatisfy { !$0.help.isEmpty && $0.id == $0.rawValue })
    }

    @Test func theCameraLooksFromThePatientsOwnSides() {
        #expect(CameraView.front.angles == (180, 0))
        #expect(CameraView.back.angles == (0, 0))
        #expect(CameraView.left.angles == (90, 0)) // the patient's left
        #expect(CameraView.right.angles == (270, 0))
        #expect(CameraView.top.angles.elevation == 90)
        #expect(CameraView.bottom.angles.elevation == -90)
    }

    @Test func ctWindowPresetsAndMeasurements() {
        #expect(WindowPreset.ct.map(\.name) == ["Soft tissue", "Lung", "Bone", "Brain", "Liver"])
        #expect(WindowPreset.ct.first { $0.id == "Lung" }.map { ($0.center, $0.width) } ?? (0, 0) == (-600, 1500))
        #expect(Measurement(id: 1, millimetres: 12.345, view: "Axial").title == "12.3 mm")
    }
}

/// A drag onto the viewer, of files or of something else.
@MainActor
private final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()

    init(files: [URL] = [], text: String? = nil) {
        super.init()
        draggingPasteboard.clearContents()
        if !files.isEmpty { draggingPasteboard.writeObjects(files as [NSURL]) }
        if let text { draggingPasteboard.setString(text, forType: .string) }
    }

    deinit { MainActor.assumeIsolated { draggingPasteboard.releaseGlobally() } }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
