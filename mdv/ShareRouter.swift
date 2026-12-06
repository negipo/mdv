import Foundation

struct ShareAssets {
    let directory: URL

    static let pageName = "share.html"
    static let fixedNames: Set<String> = ["share.js", "share.css", "style.css", "katex.min.css"]

    static func isAllowedName(_ name: String) -> Bool {
        fixedNames.contains(name) || name.wholeMatch(of: #/KaTeX_[A-Za-z0-9_-]+\.woff2/#) != nil
    }

    static func contentType(forName name: String) -> String {
        switch (name as NSString).pathExtension {
        case "js": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "woff2": return "font/woff2"
        default: return "application/octet-stream"
        }
    }

    func data(named name: String) -> Data? {
        try? Data(contentsOf: directory.appendingPathComponent(name, isDirectory: false))
    }
}

enum ShareRoute: Equatable {
    case response(HTTPResponse)
    case events(token: String)
}

struct ShareRouter {
    static let pageContentSecurityPolicy =
        "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; " +
        "img-src https: http: data:; font-src 'self'"
    static let assetCacheControl = "private, max-age=86400"

    let registry: ShareRegistry
    let assets: ShareAssets

    func route(_ request: HTTPRequest) -> ShareRoute {
        guard request.method == "GET" else {
            return .response(HTTPResponse(status: 405, headers: ["Allow": "GET"]))
        }
        guard request.path.hasPrefix("/d/") else { return .response(.notFound) }
        let segments = request.path.dropFirst(3).split(separator: "/", omittingEmptySubsequences: false)
        guard let entry = registry.entry(forToken: String(segments[0])) else { return .response(.notFound) }
        switch segments.count {
        case 1:
            return .response(HTTPResponse(status: 301, headers: ["Location": "/d/\(entry.token)/"]))
        case 2:
            return route(resource: String(segments[1]), entry: entry)
        default:
            return .response(.notFound)
        }
    }

    private func route(resource: String, entry: ShareRegistry.Entry) -> ShareRoute {
        switch resource {
        case "":
            return .response(page())
        case "doc":
            return .response(document(entry))
        case "events":
            return .events(token: entry.token)
        default:
            return .response(asset(named: resource))
        }
    }

    private func page() -> HTTPResponse {
        guard let body = assets.data(named: ShareAssets.pageName) else { return .notFound }
        return HTTPResponse(
            status: 200,
            headers: [
                "Content-Type": "text/html; charset=utf-8",
                "Content-Security-Policy": ShareRouter.pageContentSecurityPolicy,
                "Cache-Control": "no-store"
            ],
            body: body)
    }

    private func document(_ entry: ShareRegistry.Entry) -> HTTPResponse {
        let unavailable = HTTPResponse(status: 503, headers: ["Cache-Control": "no-store"])
        guard let data = SharedDocumentReader.read(path: entry.path, canonicalPath: entry.canonicalPath),
              let markdown = String(data: data, encoding: .utf8) else { return unavailable }
        let payload = ["name": (entry.path as NSString).lastPathComponent, "markdown": markdown]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return unavailable }
        return HTTPResponse(
            status: 200,
            headers: ["Content-Type": "application/json", "Cache-Control": "no-store"],
            body: body)
    }

    private func asset(named name: String) -> HTTPResponse {
        guard ShareAssets.isAllowedName(name) else { return .notFound }
        var headers = [
            "Content-Type": ShareAssets.contentType(forName: name),
            "Cache-Control": ShareRouter.assetCacheControl
        ]
        if let compressed = assets.data(named: name + ".gz") {
            headers["Content-Encoding"] = "gzip"
            return HTTPResponse(status: 200, headers: headers, body: compressed)
        }
        guard let body = assets.data(named: name) else { return .notFound }
        return HTTPResponse(status: 200, headers: headers, body: body)
    }
}
