//
//  ViewerSchemeHandler.swift
//
//
//  Created by Ng Xin Ning on 03/12/2026.
//

import Foundation
import UniformTypeIdentifiers
import WebKit

/// Serves files to the viewer page under `holo-viewer://app/…`: the bundled page and NiiVue, and meshes downloaded
/// from the HoloRepository server as `server/<name>` (from `ServerFileCache`).
///
/// The page is loaded from this scheme rather than a file URL because WKWebView doesn't let a file page `fetch`
/// other files, and NiiVue fetches each mesh. Only those two places are served; the page never uses the network.
final class ViewerSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "holo-viewer"
    static let pageURL = URL(string: "\(scheme)://app/holo_viewer.html")!
    /// Path prefix, relative to the page, for files in `ServerFileCache`.
    static let serverPrefix = "server/"

    /// The file for a request path: "/server/<name>" from the server file cache, anything else from the bundle.
    static func fileURL(forPath path: String) -> URL? {
        let relative = path.hasPrefix("/") ? String(path.dropFirst()) : path
        if relative.hasPrefix(serverPrefix) {
            return ServerFileCache.url(forName: String(relative.dropFirst(serverPrefix.count)))
        }
        return bundleURL(forPath: relative)
    }

    /// The app bundle keeps resources side by side, so "meshes/liver.mz3" is found as "liver.mz3".
    static func bundleURL(forPath path: String, in bundle: Bundle = .main) -> URL? {
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty, !name.hasPrefix(".") else { return nil }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        return bundle.url(forResource: base, withExtension: ext)
            ?? bundle.url(forResource: base, withExtension: ext, subdirectory: "Viewer")
    }

    /// Tasks still wanted by the page; a stopped task gets nothing more.
    private var activeTasks: Set<ObjectIdentifier> = []
    private static let chunkSize = 8 << 20

    /// Files are read and sent in chunks off the main thread, so a CT of hundreds of MB is never in memory whole
    /// on the app's side.
    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let file = Self.fileURL(forPath: url.path),
              let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int,
              let handle = try? FileHandle(forReadingFrom: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let mimeType = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        // An HTTP response with status 200: NiiVue treats a response without a status as a failed download.
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": mimeType, "Content-Length": "\(size)"])!
        task.didReceive(response)

        let key = ObjectIdentifier(task)
        activeTasks.insert(key)
        let sendable = UncheckedTask(task: task)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { try? handle.close() }
            while true {
                let chunk = (try? handle.read(upToCount: Self.chunkSize)) ?? Data()
                let keepGoing = DispatchQueue.main.sync {
                    MainActor.assumeIsolated { () -> Bool in
                        guard let self, self.activeTasks.contains(key) else { return false }
                        if chunk.isEmpty {
                            self.activeTasks.remove(key)
                            sendable.task.didFinish()
                            return false
                        }
                        sendable.task.didReceive(chunk)
                        return true
                    }
                }
                if !keepGoing { return }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        activeTasks.remove(ObjectIdentifier(task))
    }
}

/// Carries a scheme task to the reading queue; it is only used on the main thread.
private struct UncheckedTask: @unchecked Sendable {
    let task: any WKURLSchemeTask
}
