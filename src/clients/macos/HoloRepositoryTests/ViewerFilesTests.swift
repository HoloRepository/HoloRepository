import Foundation
import Testing
import WebKit
@testable import HoloRepository

/// How the viewer page gets its files (`holo://app/…`): the page's own files, a scan's files while it opens, and
/// a result's files passed on from the server. A web view of its own asks for them, as the page does.
@MainActor
@Suite(.serialized)
final class ViewerFilesTests {
    let folder: TestFolder
    let files = ViewerSchemeHandler()
    let webView: WKWebView

    init() async throws {
        folder = try TestFolder()
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(files, forURLScheme: ViewerSchemeHandler.scheme)
        webView = WKWebView(frame: .zero, configuration: configuration)
        // A small page of the app's own, so what it fetches comes from the same place.
        webView.load(URLRequest(url: ViewerSchemeHandler.appURL(for: "index.html")))
        #expect(await waitUntil(20) { !self.webView.isLoading && self.webView.url != nil })
    }

    private struct Reply {
        let status: Int
        let type: String
        let text: String
        let size: Int
    }

    /// Fetches `url` from the page, as the viewer does.
    private func fetch(_ url: URL) async throws -> Reply {
        try await fetch(url.absoluteString)
    }

    private func fetch(_ url: String) async throws -> Reply {
        let result = try await webView.callAsyncJavaScript("""
            const response = await fetch(url)
            const buffer = await response.arrayBuffer()
            const text = buffer.byteLength < 100000 ? new TextDecoder().decode(buffer) : ''
            return [response.status, response.headers.get('Content-Type') ?? '', text, buffer.byteLength]
            """, arguments: ["url": url], in: nil, contentWorld: .page)
        let list = try #require(result as? [Any])
        return Reply(status: list[0] as? Int ?? 0, type: list[1] as? String ?? "", text: list[2] as? String ?? "", size: list[3] as? Int ?? -1)
    }

    // MARK: - The page's own files

    @Test func thePagesOwnFilesAreServedWithTheirTypes() async throws {
        #expect(try await fetch(ViewerSchemeHandler.appURL(for: "index.html")).type == "text/html; charset=utf-8")
        #expect(try await fetch(ViewerSchemeHandler.appURL(for: "viewer.js")).type == "text/javascript")
        #expect(try await fetch(ViewerSchemeHandler.appURL(for: "textures/liver.jpg")).type == "image/jpeg")
        #expect(try await fetch(ViewerSchemeHandler.appURL(for: "missing.js")).status == 404)
    }

    @Test func labelsJsonIsNotShipped() async throws {
        // The names come from each result's own label table, so the app carries no copy.
        let folder = try #require(Bundle.main.resourceURL).appendingPathComponent("WebViewer")
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("viewer.js").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("labels.json").path))
        #expect(try await fetch(ViewerSchemeHandler.appURL(for: "labels.json")).status == 404)
    }

    @Test func nothingOutsideTheViewersFolderIsServed() async throws {
        // WebKit tidies "../" away itself, but not when the slashes are written as %2F.
        let escaped = try await fetch("holo://app/x%2F..%2F..%2F..%2FInfo.plist") // the app's own Info.plist
        #expect(escaped.status == 404)
        #expect(escaped.text == "Not found")
        #expect(try await fetch("holo://app/../../../Info.plist").status == 404)
    }

    // MARK: - A scan's files

    @Test func aScansFilesAreServedUntilTheScanIsOpen() async throws {
        let dicom = try folder.write(Data.pattern(3000), to: "1.dcm")
        let nifti = try folder.write(Data.pattern(9_000_000, seed: 3), to: "scan.nii.gz") // read in more than one piece
        let urls = files.publish([dicom, nifti])
        let first = try await fetch(urls[0])
        #expect(first.status == 200 && first.type == "application/dicom" && first.size == 3000)
        let second = try await fetch(urls[1])
        #expect(second.status == 200 && second.size == 9_000_000)

        files.unpublish(group: "scan")
        #expect(try await fetch(urls[0]).status == 404)
    }

    @Test func onlyTheLatestScansFilesAreServed() async throws {
        let old = files.publish([try folder.write(Data.pattern(10), to: "old.dcm")])
        let result = files.publish([try folder.write(Data.pattern(10), to: "result.nii")], group: "result")
        let new = files.publish([try folder.write(Data.pattern(10), to: "new.dcm")])
        #expect(try await fetch(old[0]).status == 404)
        #expect(try await fetch(new[0]).status == 200)
        #expect(try await fetch(result[0]).status == 200) // another group is left alone
        let token = new[0].deletingLastPathComponent().lastPathComponent
        #expect(try await fetch("holo://app/_files/\(token)/1").status == 404) // past the last file
        #expect(try await fetch("holo://app/_files/not-a-token/0").status == 404)
    }

    @Test func aFileThatIsGoneIsReportedAsUnreadable() async throws {
        let file = try folder.write(Data.pattern(10), to: "gone.dcm")
        let urls = files.publish([file])
        try FileManager.default.removeItem(at: file)
        let reply = try await fetch(urls[0])
        #expect(reply.status == 404)
        #expect(reply.text == "Unreadable")
    }

    @Test func aDownloadTheViewerStopsIsLeftAlone() async throws {
        let urls = files.publish([try folder.write(Data.pattern(9_000_000), to: "big.nii")])
        let stopped = try await webView.callAsyncJavaScript("""
            const stop = new AbortController()
            const download = fetch(url, { signal: stop.signal }).then((r) => r.arrayBuffer())
            stop.abort()
            try { await download; return false } catch { return true }
            """, arguments: ["url": urls[0].absoluteString], in: nil, contentWorld: .page)
        #expect(stopped as? Bool == true)
        #expect(try await fetch(urls[0]).size == 9_000_000) // still served to a new request
    }

    // MARK: - A result's files, from the server

    @Test func aResultsFilesArePassedOnFromTheServer() async throws {
        try await PretendServer.run({ request in
            switch request.url.path {
            case "/files/ct1": .file(Data.pattern(200_000))
            case "/files/gone": .notFound
            case "/files/broken": .json(#"{"detail": "The disk is full."}"#, status: 500)
            default: .json("[]")
            }
        }) {
            let client = ServerClient(baseURL: PretendServer.address)
            let urls = files.publish([client.fileURL("ct1"), client.fileURL("gone"), client.fileURL("broken")])
            let ct = try await fetch(urls[0])
            #expect(ct.status == 200 && ct.type == "application/octet-stream" && ct.size == 200_000)
            let gone = try await fetch(urls[1])
            #expect(gone.status == 404)
            #expect(gone.text == "The server no longer has this result. Its data may have been cleared.")
            let broken = try await fetch(urls[2])
            #expect(broken.status == 500 && broken.text == "The disk is full.")
        }
    }

    @Test func aResultFromAServerThatIsOffSaysSo() async throws {
        let urls = files.publish([ServerClient(baseURL: URL(string: "http://127.0.0.1:59998")!).fileURL("ct1")])
        let reply = try await fetch(urls[0])
        #expect(reply.status == 502)
        #expect(reply.text.hasPrefix("Can't reach the server at http://127.0.0.1:59998"))
    }

    @Test func aResultDownloadTheViewerStopsIsStoppedAtTheServerToo() async throws {
        try await PretendServer.run({ _ in .file(Data.pattern(1000), status: 200) }) {
            let urls = files.publish([ServerClient(baseURL: PretendServer.address).fileURL("slow")])
            let stopped = try await webView.callAsyncJavaScript("""
                const stop = new AbortController()
                const download = fetch(url, { signal: stop.signal })
                stop.abort()
                try { await download; return false } catch { return true }
                """, arguments: ["url": urls[0].absoluteString], in: nil, contentWorld: .page)
            #expect(stopped as? Bool == true)
            #expect(try await fetch(urls[0]).size == 1000)
        }
    }
}
