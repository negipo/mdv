import Foundation

struct HTTPRequest: Equatable {
    let method: String
    let path: String
    let query: [String: String]

    static let maxHeaderBytes = 8192

    enum ParseResult: Equatable {
        case incomplete
        case invalid
        case complete(HTTPRequest)
    }

    static func parse(_ buffer: Data) -> ParseResult {
        let window = Data(buffer.prefix(maxHeaderBytes))
        guard let terminator = window.range(of: Data("\r\n\r\n".utf8)) else {
            return buffer.count >= maxHeaderBytes ? .invalid : .incomplete
        }
        guard let head = String(data: window.subdata(in: window.startIndex..<terminator.lowerBound), encoding: .utf8)
        else { return .invalid }
        let lines = head.components(separatedBy: "\r\n")
        guard hasAcceptableHeaders(lines.dropFirst()) else { return .invalid }
        return parseRequestLine(lines[0])
    }

    private static func hasAcceptableHeaders(_ lines: ArraySlice<String>) -> Bool {
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name == "transfer-encoding" { return false }
            if name == "content-length" && value != "0" { return false }
        }
        return true
    }

    private static func parseRequestLine(_ line: String) -> ParseResult {
        let parts = line.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty,
              parts[1].hasPrefix("/"), parts[2].hasPrefix("HTTP/1.")
        else { return .invalid }
        let target = parts[1]
        let path: String
        let rawQuery: Substring
        if let mark = target.firstIndex(of: "?") {
            path = String(target[..<mark])
            rawQuery = target[target.index(after: mark)...]
        } else {
            path = String(target)
            rawQuery = ""
        }
        guard let query = parseQuery(rawQuery) else { return .invalid }
        return .complete(HTTPRequest(method: String(parts[0]), path: path, query: query))
    }

    private static func parseQuery(_ raw: Substring) -> [String: String]? {
        var result: [String: String] = [:]
        for pair in raw.split(separator: "&") {
            let keyValue = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = decode(keyValue[0]),
                  let value = decode(keyValue.count > 1 ? keyValue[1] : "")
            else { return nil }
            result[key] = value
        }
        return result
    }

    private static func decode(_ component: Substring) -> String? {
        component.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
    }
}

struct HTTPResponse: Equatable {
    let status: Int
    var headers: [String: String]
    let body: Data

    private static let commonHeaders = [
        "Referrer-Policy": "no-referrer",
        "X-Content-Type-Options": "nosniff"
    ]

    private static let reasons = [
        200: "OK",
        301: "Moved Permanently",
        400: "Bad Request",
        404: "Not Found",
        405: "Method Not Allowed",
        503: "Service Unavailable"
    ]

    static let notFound = HTTPResponse(status: 404)

    init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    static func text(_ status: Int, _ body: String) -> HTTPResponse {
        HTTPResponse(
            status: status,
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(body.utf8)
        )
    }

    func serialized() -> Data {
        let forcedNames = ["content-length", "connection"] + HTTPResponse.commonHeaders.keys.map { $0.lowercased() }
        var merged = headers.filter { name, value in
            !forcedNames.contains(name.lowercased()) && HTTPResponse.isSafeHeader(name: name, value: value)
        }
        merged.merge(HTTPResponse.commonHeaders) { _, common in common }
        merged["Content-Length"] = String(body.count)
        merged["Connection"] = "close"
        var data = HTTPResponse.head(status: status, headers: merged)
        data.append(body)
        return data
    }

    static func eventStreamHead() -> Data {
        var headers = commonHeaders
        headers["Content-Type"] = "text/event-stream"
        headers["Cache-Control"] = "no-store"
        return head(status: 200, headers: headers)
    }

    private static func isSafeHeader(name: String, value: String) -> Bool {
        let forbidden = CharacterSet(charactersIn: "\r\n")
        return name.rangeOfCharacter(from: forbidden) == nil && value.rangeOfCharacter(from: forbidden) == nil
    }

    private static func head(status: Int, headers: [String: String]) -> Data {
        var text = "HTTP/1.1 \(status) \(reasons[status] ?? "Unknown")\r\n"
        for key in headers.keys.sorted() {
            text += "\(key): \(headers[key] ?? "")\r\n"
        }
        text += "\r\n"
        return Data(text.utf8)
    }
}
