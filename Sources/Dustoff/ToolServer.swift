import Foundation
import Network
import os

/// 도구가 AI에게 돌려주는 결과. 글자로만 준다.
struct ToolOutput {
    var text: String
    var isError = false
}

/// AI 세션에 내주는 도구 하나. 실행은 언제나 앱 안에서 한다.
struct ChatTool {
    let name: String
    let description: String
    let inputSchema: [String: Any]
    let run: @MainActor ([String: Any]) async -> ToolOutput
}

/// MCP(JSON-RPC) 요청 하나에 답한다. 소켓과 무관해서 따로 시험할 수 있다.
enum MCP {
    /// 알림(id 없음)에는 nil을 돌려준다. `armed`가 false면 도구를 실행하지 않는다.
    static func respond(to body: Data, tools: [ChatTool], armed: Bool) async -> Data? {
        guard let message = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let method = message["method"] as? String
        else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let id = message["id"] else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        func failure(_ code: Int, _ text: String) -> Data? {
            encode(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": text]])
        }

        let result: [String: Any]
        switch method {
        case "initialize":
            result = [
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-11-25",
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "dustoff", "version": "1"],
            ]
        case "ping":
            result = [:]
        case "tools/list":
            result = ["tools": tools.map { ["name": $0.name, "description": $0.description, "inputSchema": $0.inputSchema] }]
        case "tools/call":
            guard armed else { return failure(-32002, "Session not verified") }
            guard let name = params["name"] as? String, let tool = tools.first(where: { $0.name == name }) else {
                return failure(-32602, "Unknown tool")
            }
            let output = await tool.run(params["arguments"] as? [String: Any] ?? [:])
            result = ["content": [["type": "text", "text": output.text]], "isError": output.isError]
        default:
            return failure(-32601, "Method not found")
        }
        return encode(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func encode(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

struct HTTPRequest {
    var method: String
    var path: String
    /// 이름을 소문자로 바꾼 머리말.
    var headers: [String: String]
    var body: Data

    struct Malformed: Error {}

    private static let headLimit = 16_384
    private static let bodyLimit = 1_048_576

    /// 버퍼 앞에서 요청 하나를 꺼낸다. 아직 덜 왔으면 nil을 돌려주고 버퍼는 그대로 둔다.
    /// 형식이 틀리거나 너무 크면 던진다.
    static func take(from buffer: inout Data) throws -> HTTPRequest? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            if buffer.count > headLimit { throw Malformed() }
            return nil
        }
        guard end.lowerBound - buffer.startIndex <= headLimit,
              let head = String(data: buffer[buffer.startIndex..<end.lowerBound], encoding: .utf8)
        else { throw Malformed() }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ")
        guard start.count == 3, start[2].hasPrefix("HTTP/1.") else { throw Malformed() }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { throw Malformed() }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        // 길이를 미리 알려 주는 요청만 받는다.
        guard headers["transfer-encoding"] == nil else { throw Malformed() }
        var length = 0
        if let text = headers["content-length"] {
            guard let value = Int(text), (0...bodyLimit).contains(value) else { throw Malformed() }
            length = value
        }
        guard buffer.endIndex - end.upperBound >= length else { return nil }
        let body = Data(buffer[end.upperBound..<end.upperBound + length])
        buffer = Data(buffer[(end.upperBound + length)...])
        return HTTPRequest(method: String(start[0]), path: String(start[1]), headers: headers, body: body)
    }
}

struct HTTPResponse {
    var status: Int
    var body = Data()

    var data: Data {
        let reasons = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                       404: "Not Found", 405: "Method Not Allowed"]
        var head = "HTTP/1.1 \(status) \(reasons[status] ?? "Error")\r\nContent-Length: \(body.count)\r\n"
        if !body.isEmpty { head += "Content-Type: application/json\r\n" }
        if status == 405 { head += "Allow: POST\r\n" }
        return Data((head + "\r\n").utf8) + body
    }
}

/// 이 맥 안에서만(127.0.0.1) 듣는 아주 작은 HTTP 서버. 앱이 띄운 AI 세션이 도구를 부르는 통로다.
/// AI는 여기 등록된 도구 말고는 이 컴퓨터에 아무것도 할 수 없다.
final class ToolServer: @unchecked Sendable {
    /// 세션마다 새로 만드는 무작위 값. 이 값을 아는 세션만 도구를 부를 수 있다.
    let token: String = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()

    /// 세션이 우리 도구만 가졌는지 확인한 뒤에 켠다. 꺼져 있는 동안에는 도구가 실행되지 않는다.
    var armed: Bool {
        get { gate.withLock { $0 } }
        set { gate.withLock { $0 = newValue } }
    }

    private let gate = OSAllocatedUnfairLock(initialState: false)
    private let tools: [ChatTool]
    private let queue = DispatchQueue(label: "io.github.dustoff.toolserver")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var port: UInt16 = 0

    init(tools: [ChatTool]) {
        self.tools = tools
    }

    /// 요청 한 건에 답한다. 소켓 없이도 시험할 수 있게 떼어 놓았다.
    func response(for request: HTTPRequest, port: UInt16) async -> HTTPResponse {
        // 다른 이름으로 이 주소에 닿게 만든 요청과 브라우저에서 온 요청을 막는다.
        guard let host = request.headers["host"], host == "127.0.0.1:\(port)" || host == "localhost:\(port)",
              request.headers["origin"] == nil
        else { return HTTPResponse(status: 403) }
        guard request.headers["authorization"] == "Bearer " + token else { return HTTPResponse(status: 401) }
        guard request.path == "/mcp" else { return HTTPResponse(status: 404) }
        guard request.method == "POST" else { return HTTPResponse(status: 405) }
        guard let body = await MCP.respond(to: request.body, tools: tools, armed: armed) else {
            return HTTPResponse(status: 202)
        }
        return HTTPResponse(status: 200, body: body)
    }

    /// 듣기 시작하고, 시스템이 정해 준 포트를 돌려준다.
    func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        return try await withCheckedThrowingContinuation { continuation in
            // 첫 결과만 돌려주고 나면 더 듣지 않는다(멈출 때 오는 .cancelled로 두 번 답하지 않게).
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.port = listener.port?.rawValue ?? 0
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    continuation.resume(throwing: error)
                case .cancelled:
                    continuation.resume(throwing: CancellationError())
                default:
                    return
                }
                listener.stateUpdateHandler = nil
            }
            listener.start(queue: queue)
        }
    }

    /// 세션이 끝나면 부른다. 듣기를 멈추고, 열려 있던 연결과 도구 실행 권한을 함께 거둔다.
    func stop() {
        armed = false
        listener?.cancel()
        listener = nil
        queue.async {
            self.connections.values.forEach { $0.cancel() }
            self.connections = [:]
        }
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < 8 else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.connections[id] = nil
            default: break
            }
        }
        connection.start(queue: queue)
        pump(connection, Data())
    }

    /// 버퍼에 온전한 요청이 있으면 답하고, 없으면 더 받는다. 한 연결로 요청이 이어서 와도 된다.
    private func pump(_ connection: NWConnection, _ received: Data) {
        var buffer = received
        do {
            guard let request = try HTTPRequest.take(from: &buffer) else {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, error in
                    guard let self, error == nil, let data, !data.isEmpty else {
                        connection.cancel()
                        return
                    }
                    self.pump(connection, buffer + data)
                }
                return
            }
            let rest = buffer
            let port = port
            Task {
                let response = await self.response(for: request, port: port)
                connection.send(content: response.data, completion: .contentProcessed { error in
                    guard error == nil else {
                        connection.cancel()
                        return
                    }
                    self.queue.async { self.pump(connection, rest) }
                })
            }
        } catch {
            connection.send(content: HTTPResponse(status: 400).data, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
