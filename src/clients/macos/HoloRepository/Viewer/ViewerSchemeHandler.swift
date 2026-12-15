import Foundation
import UniformTypeIdentifiers
import WebKit

/// Serves everything the web viewer needs over a private `holo://` URL scheme:
///
/// - `holo://app/<path>`               → files bundled in the app's `WebViewer` folder (NiiVue, HTML, WASM)
/// - `holo://app/_files/<token>/<n>`   → the n-th file of the scan currently being loaded, or of the
///                                       server result: those are passed on from the server as they
///                                       arrive (see `ServerFileRelay`), never saved on this Mac
///
/// Both live under the same host (`app`) on purpose: to WebKit a different host is a
/// different website, and cross-site `fetch` would be blocked (CORS).
///
/// Why not `file://`? WebKit blocks ES modules, Web Workers and `fetch` on `file://` pages.
/// A custom scheme behaves like a normal website, but nothing ever leaves this Mac.
/// Only files Swift explicitly `publish`es can be read, under a random token.
final class ViewerSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "holo"

    static func appURL(for path: String) -> URL {
        URL(string: "\(scheme)://app/\(path)")!
    }

    private let webRoot = Bundle.main.resourceURL!.appending(path: "WebViewer", directoryHint: .isDirectory)
    /// Files the page may read right now, by group (for example "scan"), each under a random token.
    /// File URLs are read from this Mac; http(s) URLs are fetched from the server.
    private var published: [String: (token: String, files: [URL])] = [:]
    private var stoppedTasks = Set<ObjectIdentifier>()
    private let relay = ServerFileRelay()

    /// Makes `files` readable by the web page and returns the URLs to fetch them with.
    /// Publishing again in the same group replaces what was there.
    func publish(_ files: [URL], group: String = "scan") -> [URL] {
        let token = UUID().uuidString
        published[group] = (token, files)
        return files.indices.map { Self.appURL(for: "_files/\(token)/\($0)") }
    }

    func unpublish(group: String) {
        published[group] = nil
    }

    // MARK: WKURLSchemeHandler

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, let fileURL = resolve(url) else {
            Self.respond(urlSchemeTask, status: 404, data: Data("Not found".utf8), mimeType: "text/plain")
            return
        }
        if !fileURL.isFileURL {
            relay.start(fileURL, for: urlSchemeTask)
            return
        }
        let taskID = ObjectIdentifier(urlSchemeTask)
        stoppedTasks.remove(taskID)

        Task { await stream(fileURL, to: urlSchemeTask) }
    }

    /// Sends a file to the page a piece at a time, read on a background thread: big DICOM series don't
    /// freeze the window, and a large scan is never held here in full on top of the viewer's own copy.
    private func stream(_ file: URL, to task: any WKURLSchemeTask) async {
        let taskID = ObjectIdentifier(task)
        // The page may cancel the request at any point; answering it after that would crash.
        defer { stoppedTasks.remove(taskID) }
        let opened = await Task.detached(priority: .userInitiated) { () -> (FileHandle, Int)? in
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            return (handle, size)
        }.value
        guard !stoppedTasks.contains(taskID) else { try? opened?.0.close(); return }
        guard let (handle, size) = opened else {
            let reason = await Task.detached { Self.whyUnreadable(file) }.value
            if !stoppedTasks.contains(taskID) {
                Self.respond(task, status: 404, data: Data(reason.utf8), mimeType: "text/plain")
            }
            return
        }
        let input = handle // read by one background step at a time
        defer { try? input.close() }
        let headers = ["Content-Type": Self.mimeType(for: file), "Content-Length": String(size), "Cache-Control": "no-store"]
        task.didReceive(HTTPURLResponse(url: task.request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
        while true {
            let piece = await Task.detached(priority: .userInitiated) { () -> Result<Data, Error> in
                Result { try input.read(upToCount: 8 << 20) ?? Data() }
            }.value
            guard !stoppedTasks.contains(taskID) else { return }
            switch piece {
            case .success(let data) where data.isEmpty:
                task.didFinish()
                return
            case .success(let data):
                task.didReceive(data)
            case .failure(let error):
                task.didFailWithError(error)
                return
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        if relay.stop(urlSchemeTask) { return }
        stoppedTasks.insert(ObjectIdentifier(urlSchemeTask))
    }

    // MARK: Helpers

    private func resolve(_ url: URL) -> URL? {
        guard url.host() == "app" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        switch parts.first {
        case "_files":
            guard parts.count == 3, let index = Int(parts[2]),
                  let entry = published.values.first(where: { $0.token == parts[1] }),
                  entry.files.indices.contains(index) else { return nil }
            return entry.files[index]
        default:
            let candidate = webRoot.appending(path: parts.joined(separator: "/")).standardizedFileURL
            // Never serve anything outside the WebViewer folder (e.g. "../../").
            guard candidate.path.hasPrefix(webRoot.standardizedFileURL.path + "/") else { return nil }
            return candidate
        }
    }

    fileprivate static func respond(_ task: any WKURLSchemeTask, status: Int, data: Data, mimeType: String) {
        let headers = [
            "Content-Type": mimeType,
            "Content-Length": String(data.count),
            "Cache-Control": "no-store",
        ]
        let response = HTTPURLResponse(url: task.request.url!, statusCode: status,
                                       httpVersion: "HTTP/1.1", headerFields: headers)!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    /// What to tell the page when a scan's file couldn't be read.
    nonisolated private static func whyUnreadable(_ file: URL) -> String {
        if let values = try? file.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
           values.isUbiquitousItem == true, values.ubiquitousItemDownloadingStatus != .current {
            return "This scan is kept in iCloud and isn't downloaded on this Mac. Connect to the internet so it can be downloaded, then try again."
        }
        return "Unreadable"
    }

    private static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "js", "mjs": "text/javascript"
        case "wasm": "application/wasm"
        case "html": "text/html; charset=utf-8"
        case "css": "text/css"
        case "json": "application/json"
        case "dcm": "application/dicom"
        default: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}

/// Passes files from the server on to the page as they arrive, so a result shows without ever
/// being saved on this Mac. The download uses its own session with no cache (the shared one
/// could keep a copy on disk), and stops when the page no longer wants the file.
///
/// Errors reach the page as plain-text messages it can show, with the HTTP status.
@MainActor private final class ServerFileRelay: NSObject, URLSessionDataDelegate {
    private struct Transfer {
        let schemeTask: any WKURLSchemeTask
        let download: URLSessionDataTask
        /// True once the page has had the response headers; after that an error can only end the stream.
        var started = false
        /// The server's error reply, collected to make a message from.
        var errorStatus: Int?
        var errorBody = Data()
    }

    /// By URLSessionTask.taskIdentifier.
    private var transfers: [Int: Transfer] = [:]

    // Callbacks on the main queue, in order, where the scheme task must be answered.
    private lazy var session = URLSession(configuration: Self.configuration, delegate: self, delegateQueue: .main)

    private static var configuration: URLSessionConfiguration {
        let configuration = ServerClient.configuration(.ephemeral)
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30 // between pieces of data, not for the whole file
        return configuration
    }

    func start(_ url: URL, for schemeTask: any WKURLSchemeTask) {
        let task = session.dataTask(with: url)
        transfers[task.taskIdentifier] = Transfer(schemeTask: schemeTask, download: task)
        task.resume()
    }

    /// The page cancelled the request: stop downloading, and never answer it again.
    /// Returns false if it isn't one of the relay's.
    @discardableResult
    func stop(_ schemeTask: any WKURLSchemeTask) -> Bool {
        guard let (id, transfer) = transfers.first(where: { $0.value.schemeTask === schemeTask }) else { return false }
        transfers[id] = nil
        transfer.download.cancel()
        return true
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                                completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let id = dataTask.taskIdentifier
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        // A compressed reply (from a proxy in front of the server, say) arrives uncompressed and
        // longer, so its announced length would be wrong.
        let compressed = !(http?.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased().hasPrefix("identity")
        let length = compressed ? -1 : response.expectedContentLength
        MainActor.assumeIsolated {
            guard var transfer = transfers[id] else { return }
            if (200..<300).contains(status) {
                var headers = ["Content-Type": "application/octet-stream", "Cache-Control": "no-store"]
                if length >= 0 { headers["Content-Length"] = String(length) }
                let reply = HTTPURLResponse(url: transfer.schemeTask.request.url!, statusCode: 200,
                                            httpVersion: "HTTP/1.1", headerFields: headers)!
                transfer.schemeTask.didReceive(reply)
                transfer.started = true
            } else {
                transfer.errorStatus = status
            }
            transfers[id] = transfer
        }
        completionHandler(.allow)
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        MainActor.assumeIsolated {
            guard var transfer = transfers[id] else { return }
            if transfer.started {
                transfer.schemeTask.didReceive(data)
            } else if transfer.errorBody.count < 64_000 {
                transfer.errorBody.append(data)
                transfers[id] = transfer
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let id = task.taskIdentifier
        let server = task.originalRequest?.url
        MainActor.assumeIsolated {
            guard let transfer = transfers.removeValue(forKey: id) else { return }
            let schemeTask = transfer.schemeTask
            if let error {
                if transfer.started {
                    schemeTask.didFailWithError(error)
                } else {
                    let message = (error as? URLError).map { ServerError(describing: $0, address: Self.base(of: server)).message }
                        ?? error.localizedDescription
                    ViewerSchemeHandler.respond(schemeTask, status: 502, data: Data(message.utf8), mimeType: "text/plain")
                }
            } else if let status = transfer.errorStatus {
                let message = status == 404
                    ? "The server no longer has this result. Its data may have been cleared."
                    : ServerError(status: status, body: transfer.errorBody).message
                ViewerSchemeHandler.respond(schemeTask, status: status, data: Data(message.utf8), mimeType: "text/plain")
            } else {
                schemeTask.didFinish()
            }
        }
    }

    /// "http://host:8000" from a file's URL, for messages about the server.
    private static func base(of url: URL?) -> URL {
        guard let url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return URL(string: "http://server")!
        }
        components.path = ""
        components.query = nil
        return components.url ?? url
    }
}
