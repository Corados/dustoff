import Foundation
import XCTest
@testable import Dustoff

/// AI 세션이 도구를 부르는 통로(로컬 HTTP + MCP)를 본다. 실제 Claude는 띄우지 않는다.
final class ToolServerTests: XCTestCase {
    private var calls: [[String: Any]] = []

    private var tools: [ChatTool] {
        [
            ChatTool(name: "echo", description: "Echo the text back.",
                     inputSchema: ["type": "object", "properties": ["text": ["type": "string"]], "required": ["text"]]) { arguments in
                self.calls.append(arguments)
                return ToolOutput(text: "you said " + (arguments["text"] as? String ?? "?"))
            },
            ChatTool(name: "refuse", description: "Always fails.", inputSchema: ["type": "object"]) { _ in
                ToolOutput(text: "not allowed", isError: true)
            },
        ]
    }

    private func rpc(_ object: [String: Any], armed: Bool = true) async throws -> [String: Any]? {
        let body = try JSONSerialization.data(withJSONObject: object)
        guard let data = await MCP.respond(to: body, tools: tools, armed: armed) else { return nil }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: MCP

    func testInitializeAnswersWithTheVersionTheClientAskedFor() async throws {
        let reply = try await rpc(["jsonrpc": "2.0", "id": 0, "method": "initialize",
                                   "params": ["protocolVersion": "2025-11-25", "capabilities": [:]]])
        let result = try XCTUnwrap(reply?["result"] as? [String: Any])
        XCTAssertEqual(reply?["id"] as? Int, 0)
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-11-25")
        XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])
        XCTAssertEqual((result["serverInfo"] as? [String: Any])?["name"] as? String, "dustoff")
    }

    func testListsEveryToolWithItsSchema() async throws {
        let reply = try await rpc(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
        let listed = try XCTUnwrap((reply?["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(listed.map { $0["name"] as? String }, ["echo", "refuse"])
        XCTAssertEqual(listed[0]["description"] as? String, "Echo the text back.")
        XCTAssertEqual((listed[0]["inputSchema"] as? [String: Any])?["required"] as? [String], ["text"])
    }

    func testCallsAToolWithItsArgumentsAndReturnsItsText() async throws {
        let reply = try await rpc(["jsonrpc": "2.0", "id": "a", "method": "tools/call",
                                   "params": ["name": "echo", "arguments": ["text": "hi"], "_meta": ["progressToken": 2]]])
        let result = try XCTUnwrap(reply?["result"] as? [String: Any])
        XCTAssertEqual(reply?["id"] as? String, "a")
        XCTAssertEqual((result["content"] as? [[String: Any]])?.first?["text"] as? String, "you said hi")
        XCTAssertEqual(result["isError"] as? Bool, false)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?["text"] as? String, "hi")
    }

    func testAToolFailureIsATextResultMarkedAsError() async throws {
        let reply = try await rpc(["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "refuse"]])
        let result = try XCTUnwrap(reply?["result"] as? [String: Any])
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertEqual((result["content"] as? [[String: Any]])?.first?["text"] as? String, "not allowed")
    }

    func testUnknownToolsAndMethodsAreErrorsAndNothingRuns() async throws {
        let unknownTool = try await rpc(["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "rm"]])
        XCTAssertEqual((unknownTool?["error"] as? [String: Any])?["code"] as? Int, -32602)
        let discover = try await rpc(["jsonrpc": "2.0", "id": "probe", "method": "server/discover"])
        XCTAssertEqual((discover?["error"] as? [String: Any])?["code"] as? Int, -32601)
        XCTAssertEqual(discover?["id"] as? String, "probe")
        XCTAssertTrue(calls.isEmpty)
    }

    func testToolsDoNotRunUntilTheSessionHasBeenVerified() async throws {
        let call: [String: Any] = ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "echo", "arguments": ["text": "hi"]]]
        let reply = try await rpc(call, armed: false)
        XCTAssertNotNil(reply?["error"], "세션의 도구 목록을 확인하기 전에는 실제 자료를 내주지 않는다")
        XCTAssertTrue(calls.isEmpty)
        let listed = try await rpc(["jsonrpc": "2.0", "id": 5, "method": "tools/list"], armed: false)
        XCTAssertNotNil(listed?["result"], "도구 이름과 설명은 시작할 때 필요하다")
    }

    func testNotificationsGetNoBodyAndGarbageGetsAParseError() async throws {
        let notification = try await rpc(["jsonrpc": "2.0", "method": "notifications/initialized"])
        XCTAssertNil(notification)
        let garbage = await MCP.respond(to: Data("not json".utf8), tools: tools, armed: true)
        let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(garbage)) as? [String: Any])
        XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? Int, -32700)
    }

    // MARK: HTTP

    func testParsesARequestOnlyOnceAllOfItHasArrived() throws {
        let text = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:4000\r\nContent-Type: application/json\r\ncontent-length: 7\r\n\r\n{\"a\":1}"
        let all = Data(text.utf8)
        var partial = all.prefix(all.count - 3)
        XCTAssertNil(try HTTPRequest.take(from: &partial), "본문이 덜 왔으면 기다린다")
        XCTAssertEqual(partial.count, all.count - 3, "기다리는 동안 버퍼를 건드리지 않는다")

        var buffer = all + Data("GET /next HTTP/1.1\r\n\r\n".utf8)
        let first = try XCTUnwrap(try HTTPRequest.take(from: &buffer))
        XCTAssertEqual(first.method, "POST")
        XCTAssertEqual(first.path, "/mcp")
        XCTAssertEqual(first.headers["host"], "127.0.0.1:4000")
        XCTAssertEqual(first.body, Data("{\"a\":1}".utf8))
        let second = try XCTUnwrap(try HTTPRequest.take(from: &buffer))
        XCTAssertEqual(second.method, "GET")
        XCTAssertEqual(second.path, "/next")
        XCTAssertTrue(buffer.isEmpty)
    }

    func testRejectsMalformedOrOversizedRequests() {
        for text in ["nonsense\r\n\r\n", "POST /mcp HTTP/1.1\r\nContent-Length: abc\r\n\r\n",
                     "POST /mcp HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n",
                     "POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"] {
            var buffer = Data(text.utf8)
            XCTAssertThrowsError(try HTTPRequest.take(from: &buffer), text)
        }
        var endless = Data(repeating: UInt8(ascii: "a"), count: 70_000)
        XCTAssertThrowsError(try HTTPRequest.take(from: &endless), "머리말이 끝없이 길면 끊는다")
    }

    private func request(_ method: String = "POST", path: String = "/mcp", headers: [String: String] = [:],
                         body: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/list"]) throws -> HTTPRequest {
        HTTPRequest(method: method, path: path, headers: headers, body: try JSONSerialization.data(withJSONObject: body))
    }

    func testOnlyTheSessionThatHoldsTheTokenCanCallTools() async throws {
        let server = ToolServer(tools: tools)
        let good = ["host": "127.0.0.1:4000", "authorization": "Bearer " + server.token]

        let ok = await server.response(for: try request(headers: good), port: 4000)
        XCTAssertEqual(ok.status, 200)
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: ok.body) as? [String: Any])

        let cases: [(String, HTTPRequest, Int)] = [
            ("토큰 없음", try request(headers: ["host": "127.0.0.1:4000"]), 401),
            ("틀린 토큰", try request(headers: ["host": "127.0.0.1:4000", "authorization": "Bearer nope"]), 401),
            ("다른 호스트 이름으로 들어온 요청", try request(headers: good.merging(["host": "evil.example:4000"]) { $1 }), 403),
            ("브라우저에서 온 요청", try request(headers: good.merging(["origin": "http://evil.example"]) { $1 }), 403),
            ("다른 경로", try request(path: "/other", headers: good), 404),
            ("GET", try request("GET", headers: good), 405),
        ]
        for (name, request, status) in cases {
            let response = await server.response(for: request, port: 4000)
            XCTAssertEqual(response.status, status, name)
        }
        XCTAssertEqual(server.token.count, 64, "추측할 수 없을 만큼 긴 무작위 값")
        XCTAssertNotEqual(server.token, ToolServer(tools: tools).token)

        let notification = await server.response(
            for: try request(headers: good, body: ["jsonrpc": "2.0", "method": "notifications/initialized"]), port: 4000)
        XCTAssertEqual(notification.status, 202)
        XCTAssertTrue(notification.body.isEmpty)
    }

    func testServesARealConnectionOnLoopback() async throws {
        let server = ToolServer(tools: tools)
        server.armed = true
        let port = try await server.start()
        defer { server.stop() }
        var request = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/mcp")))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": "echo", "arguments": ["text": "socket"]],
        ])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let (_, denied) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((denied as? HTTPURLResponse)?.statusCode, 401)

        request.setValue("Bearer " + server.token, forHTTPHeaderField: "Authorization")
        for _ in 0..<2 {
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let content = (reply["result"] as? [String: Any])?["content"] as? [[String: Any]]
            XCTAssertEqual(content?.first?["text"] as? String, "you said socket")
        }
        XCTAssertEqual(calls.count, 2, "같은 연결로 이어서 보낸 요청도 처리한다")
    }
}
