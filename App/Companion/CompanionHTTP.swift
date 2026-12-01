import Foundation

/// One parsed HTTP/1.1 request — the small subset the bridge serves.
struct CompanionHTTPRequest: Equatable, Sendable {
    var method: String
    /// The path without its query string.
    var path: String
    /// Header names lower-cased; the last occurrence wins.
    var headers: [String: String]
    var body: Data

    func header(_ name: String) -> String? { headers[name.lowercased()] }

    /// The token from `Authorization: Bearer <token>`, if present.
    var bearerToken: String? {
        guard let value = header("authorization") else { return nil }
        let parts = value.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        let token = parts[1].trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }
}

/// A hand-written parser with hard limits. Anything it does not understand is
/// refused, not guessed at: the bridge is reachable by every device on the
/// network, and a lenient parser is where request smuggling starts.
enum CompanionHTTPParser {
    static let maxHeaderBytes = 8 * 1024
    static let maxBodyBytes = 64 * 1024

    enum Result: Equatable {
        /// More bytes needed.
        case incomplete
        case complete(CompanionHTTPRequest)
        /// Refuse with this status and close.
        case invalid(Int)
    }

    static func parse(_ buffer: Data) -> Result {
        let separator = Data("\r\n\r\n".utf8)
        guard let end = buffer.range(of: separator) else {
            return buffer.count > maxHeaderBytes ? .invalid(431) : .incomplete
        }
        let headerData = buffer[buffer.startIndex..<end.lowerBound]
        guard headerData.count <= maxHeaderBytes else { return .invalid(431) }
        guard let head = String(data: headerData, encoding: .utf8) else { return .invalid(400) }
        var lines = head.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return .invalid(400) }
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3,
              requestLine[2] == "HTTP/1.1" || requestLine[2] == "HTTP/1.0",
              !requestLine[0].isEmpty,
              requestLine[0].allSatisfy({ $0.isUppercase && $0.isASCII }),
              requestLine[1].hasPrefix("/")
        else { return .invalid(400) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .invalid(400) }
            let name = line[..<colon].lowercased()
            // Whitespace before the colon is how obsolete line folding and
            // smuggling tricks look; RFC 9112 says reject.
            guard !name.isEmpty, !name.contains(" "), !name.contains("\t") else { return .invalid(400) }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        // No chunked uploads: nothing the companion sends needs one.
        if headers["transfer-encoding"] != nil { return .invalid(501) }
        var length = 0
        if let raw = headers["content-length"] {
            guard let value = Int(raw), value >= 0 else { return .invalid(400) }
            guard value <= maxBodyBytes else { return .invalid(413) }
            length = value
        }
        let bodyStart = end.upperBound
        let available = buffer.distance(from: bodyStart, to: buffer.endIndex)
        guard available >= length else { return .incomplete }
        let body = Data(buffer[bodyStart..<buffer.index(bodyStart, offsetBy: length)])
        let target = String(requestLine[1])
        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
        return .complete(CompanionHTTPRequest(
            method: String(requestLine[0]),
            path: path,
            headers: headers,
            body: body
        ))
    }
}

/// A complete response, serialised with `Connection: close`.
struct CompanionHTTPResponse: Equatable, Sendable {
    var status: Int
    var headers: [(String, String)] = []
    var body: Data = Data()

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.status == rhs.status && lhs.body == rhs.body
            && lhs.headers.map { "\($0.0):\($0.1)" } == rhs.headers.map { "\($0.0):\($0.1)" }
    }

    static func json<T: Encodable>(_ status: Int, _ value: T) -> CompanionHTTPResponse {
        let body = (try? CompanionWire.makeEncoder().encode(value)) ?? Data("{}".utf8)
        return CompanionHTTPResponse(
            status: status,
            headers: [("Content-Type", "application/json; charset=utf-8")],
            body: body
        )
    }

    static func error(_ status: Int, _ message: String) -> CompanionHTTPResponse {
        var response = json(status, CompanionErrorBody(error: message))
        if status == 401 { response.headers.append(("WWW-Authenticate", "Bearer")) }
        return response
    }

    func serialized() -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    /// The head of a `text/event-stream` response; the body never ends.
    static func eventStreamHead(macID: String? = nil) -> Data {
        var identity = ""
        if let macID { identity = "\(CompanionWire.macIDHeader): \(macID)\r\n" }
        return Data((
            "HTTP/1.1 200 OK\r\n"
            + identity
            + "Content-Type: text/event-stream; charset=utf-8\r\n"
            + "Cache-Control: no-store\r\n"
            + "Connection: keep-alive\r\n"
            + "X-Accel-Buffering: no\r\n\r\n"
        ).utf8)
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 410: "Gone"
        case 413: "Content Too Large"
        case 429: "Too Many Requests"
        case 431: "Request Header Fields Too Large"
        case 501: "Not Implemented"
        case 503: "Service Unavailable"
        default: "Error"
        }
    }
}
