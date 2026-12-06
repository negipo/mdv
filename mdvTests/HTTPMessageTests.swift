import XCTest
@testable import mdv

final class HTTPMessageTests: XCTestCase {
    private func parse(_ raw: String) -> HTTPRequest.ParseResult {
        HTTPRequest.parse(Data(raw.utf8))
    }

    private func string(_ data: Data) -> String {
        String(bytes: data, encoding: .utf8) ?? ""
    }

    // クエリは+を空白に戻してからパーセントエンコードを戻す
    func testParsesFormEncodedQuery() {
        let raw = "GET /share?path=%2FUsers%2Fa+b%2F%E8%A8%88%E7%94%BB%2B1.md HTTP/1.1\r\nHost: localhost\r\n\r\n"
        guard case .complete(let request) = parse(raw) else { return XCTFail("not complete") }
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.path, "/share")
        XCTAssertEqual(request.query["path"], "/Users/a b/計画+1.md")
    }

    // クエリがない要求はpathをそのまま返しqueryが空になる
    func testParsesPathWithoutQuery() {
        guard case .complete(let request) = parse("GET /d/abc/doc HTTP/1.1\r\n\r\n") else {
            return XCTFail("not complete")
        }
        XCTAssertEqual(request.path, "/d/abc/doc")
        XCTAssertTrue(request.query.isEmpty)
    }

    // pathのパーセントエンコードは戻さない
    func testKeepsPercentEncodingInPath() {
        guard case .complete(let request) = parse("GET /d/%2e%2e/x HTTP/1.1\r\n\r\n") else {
            return XCTFail("not complete")
        }
        XCTAssertEqual(request.path, "/d/%2e%2e/x")
    }

    // 値のないクエリは空文字列になる
    func testQueryKeyWithoutValue() {
        guard case .complete(let request) = parse("GET /x?flag&a=1 HTTP/1.1\r\n\r\n") else {
            return XCTFail("not complete")
        }
        XCTAssertEqual(request.query["flag"], "")
        XCTAssertEqual(request.query["a"], "1")
    }

    // 戻せないパーセントエンコードを含むクエリはinvalid
    func testInvalidPercentEncodingInQueryIsInvalid() {
        XCTAssertEqual(parse("GET /x?a=%ZZ HTTP/1.1\r\n\r\n"), .invalid)
        XCTAssertEqual(parse("GET /x?a=%FF HTTP/1.1\r\n\r\n"), .invalid)
    }

    // 終端がなく上限未満ならincomplete
    func testMissingTerminatorIsIncomplete() {
        XCTAssertEqual(parse("GET /d/abc/doc HTTP/1.1\r\nHost: x"), .incomplete)
        XCTAssertEqual(parse(""), .incomplete)
    }

    // 終端がなく上限以上ならinvalid
    func testOversizedHeaderIsInvalid() {
        XCTAssertEqual(parse(String(repeating: "a", count: HTTPRequest.maxHeaderBytes)), .invalid)
        XCTAssertEqual(parse(String(repeating: "a", count: HTTPRequest.maxHeaderBytes - 1)), .incomplete)
    }

    // 本文のある要求とTransfer-Encodingはinvalid
    func testBodyAndTransferEncodingAreInvalid() {
        XCTAssertEqual(parse("POST /x HTTP/1.1\r\nContent-Length: 3\r\n\r\nabc"), .invalid)
        XCTAssertEqual(parse("GET /x HTTP/1.1\r\ncontent-length: 3\r\n\r\n"), .invalid)
        XCTAssertEqual(parse("GET /x HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"), .invalid)
        XCTAssertEqual(parse("GET /x HTTP/1.1\r\ntransfer-encoding: chunked\r\n\r\n"), .invalid)
    }

    // Content-Lengthが0なら受け付ける
    func testZeroContentLengthIsAccepted() {
        guard case .complete = parse("GET /x HTTP/1.1\r\nContent-Length: 0\r\n\r\n") else {
            return XCTFail("not complete")
        }
    }

    // 要求行が正しくないものはinvalid
    func testMalformedRequestLineIsInvalid() {
        XCTAssertEqual(parse("GET x HTTP/1.1\r\n\r\n"), .invalid)
        XCTAssertEqual(parse("GET /x\r\n\r\n"), .invalid)
        XCTAssertEqual(parse("GET /x HTTP/2\r\n\r\n"), .invalid)
        XCTAssertEqual(parse("GET /x HTTP/1.1 extra\r\n\r\n"), .invalid)
        XCTAssertEqual(parse("\r\n\r\n"), .invalid)
    }

    // UTF-8でない並びはinvalid
    func testNonUTF8IsInvalid() {
        var data = Data("GET /x HTTP/1.1\r\nX-Bad: ".utf8)
        data.append(contentsOf: [0xFF, 0xFE])
        data.append(Data("\r\n\r\n".utf8))
        XCTAssertEqual(HTTPRequest.parse(data), .invalid)
    }

    // 応答は状態行と共通ヘッダと本文を持ち、CORSヘッダを持たない
    func testSerializesTextResponse() {
        let text = string(HTTPResponse.text(200, "hi").serialized())
        XCTAssertTrue(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertTrue(text.contains("Content-Length: 2\r\n"))
        XCTAssertTrue(text.contains("Connection: close\r\n"))
        XCTAssertTrue(text.contains("Referrer-Policy: no-referrer\r\n"))
        XCTAssertTrue(text.contains("X-Content-Type-Options: nosniff\r\n"))
        XCTAssertFalse(text.contains("Access-Control-Allow-Origin"))
        XCTAssertTrue(text.hasSuffix("\r\n\r\nhi"))
    }

    // 状態行の理由句が状態番号に対応する
    func testStatusLines() {
        let expected = [
            200: "OK", 301: "Moved Permanently", 400: "Bad Request", 404: "Not Found",
            405: "Method Not Allowed", 503: "Service Unavailable"
        ]
        for (status, reason) in expected {
            let text = string(HTTPResponse(status: status).serialized())
            XCTAssertTrue(text.hasPrefix("HTTP/1.1 \(status) \(reason)\r\n"), text)
        }
    }

    // 追加のヘッダが出力され、Content-Lengthは本文の長さで決まる
    func testSerializesCustomHeadersAndByteLength() {
        let response = HTTPResponse(
            status: 301,
            headers: ["Location": "/a", "Content-Length": "99"],
            body: Data("計".utf8)
        )
        let text = string(response.serialized())
        XCTAssertTrue(text.contains("Location: /a\r\n"))
        XCTAssertTrue(text.contains("Content-Length: 3\r\n"))
        XCTAssertFalse(text.contains("Content-Length: 99"))
    }

    // 同じ応答は同じ並びで出力される
    func testSerializationIsDeterministic() {
        let response = HTTPResponse(status: 200, headers: ["B": "1", "A": "2", "C": "3"])
        XCTAssertEqual(response.serialized(), response.serialized())
    }

    // notFoundは404で本文がない
    func testNotFound() {
        XCTAssertEqual(HTTPResponse.notFound.status, 404)
        XCTAssertTrue(HTTPResponse.notFound.body.isEmpty)
    }

    // イベントストリームの頭はContent-Lengthを持たない
    func testEventStreamHead() {
        let text = string(HTTPResponse.eventStreamHead())
        XCTAssertTrue(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertTrue(text.contains("Content-Type: text/event-stream\r\n"))
        XCTAssertTrue(text.contains("Cache-Control: no-store\r\n"))
        XCTAssertTrue(text.contains("Referrer-Policy: no-referrer\r\n"))
        XCTAssertTrue(text.contains("X-Content-Type-Options: nosniff\r\n"))
        XCTAssertFalse(text.contains("Content-Length"))
        XCTAssertTrue(text.hasSuffix("\r\n\r\n"))
    }
}
