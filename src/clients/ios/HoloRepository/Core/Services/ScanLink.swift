//
//  ScanLink.swift
//
//
//  Created by Ng Xin Ning on 08/12/2026.
//

import Foundation

/// A link to one server record, as carried by a QR code or pasted by hand.
///
/// The format isn't agreed with the Windows team yet, so `parse` is the one place that reads links and accepts
/// every reasonable form:
/// - `holorepository://record/<id>?server=<address>` (what this app's QR codes contain)
/// - an http(s) URL with the id after `/record/` or `/records/`, or in a `record` or `id` query item; the server
///   is then that URL's own address, unless a `server` query item says otherwise
/// - a bare record id
struct ScanLink: Equatable, Sendable {
    static let scheme = "holorepository"

    let recordID: String
    /// The server the record is on, e.g. "http://192.168.1.20:8000", when the link says.
    let serverAddress: String?

    /// The link this app puts in its QR codes.
    var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "record"
        components.path = "/" + recordID
        if let serverAddress {
            components.queryItems = [URLQueryItem(name: "server", value: serverAddress)]
        }
        return components.url ?? URL(string: "\(Self.scheme)://record/\(recordID)")!
    }

    /// Reads a scanned or pasted link, or nil if it doesn't name a record.
    static func parse(_ text: String) -> ScanLink? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isValidRecordID(trimmed) {
            return ScanLink(recordID: trimmed, serverAddress: nil)
        }
        guard let components = URLComponents(string: trimmed), let scheme = components.scheme?.lowercased() else {
            return nil
        }
        let query = components.queryItems ?? []
        func queryValue(_ name: String) -> String? {
            query.first { $0.name.lowercased() == name }?.value
        }
        let server = queryValue("server").flatMap(HoloServerSettings.url(from:))?.absoluteString

        switch scheme {
        case Self.scheme:
            // holorepository://record/<id>: "record" is the host, the id the first path component.
            let parts = [components.host ?? ""] + components.path.split(separator: "/").map(String.init)
            guard parts.first?.lowercased() == "record", parts.count >= 2, isValidRecordID(parts[1]) else { return nil }
            return ScanLink(recordID: parts[1], serverAddress: server)
        case "http", "https":
            let parts = components.path.split(separator: "/").map(String.init)
            var id = queryValue("record") ?? queryValue("id")
            if id == nil, let index = parts.firstIndex(where: { ["record", "records"].contains($0.lowercased()) }),
               index + 1 < parts.count {
                id = parts[index + 1]
            }
            guard let id, isValidRecordID(id) else { return nil }
            return ScanLink(recordID: id, serverAddress: server ?? origin(of: components))
        default:
            return nil
        }
    }

    /// Letters, digits, '-' and '_' only (the server's ids are like that), so an id can't reach into a path.
    static func isValidRecordID(_ text: String) -> Bool {
        (1...128).contains(text.count)
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// "http://host:port" of a URL.
    private static func origin(of components: URLComponents) -> String? {
        var origin = URLComponents()
        origin.scheme = components.scheme
        origin.host = components.host
        origin.port = components.port
        guard origin.host?.isEmpty == false else { return nil }
        return origin.url?.absoluteString
    }
}

extension HoloServerClient {
    /// The record with this id, or nil if the server doesn't have it. The API has no `GET /records/{id}`, so this
    /// reads the list.
    func record(id: String) async throws -> APIRecord? {
        try await records().first { $0.id == id }
    }
}
