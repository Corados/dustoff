import Foundation

/// Claude Code가 한 줄씩 내보내는 이벤트 가운데 대화 화면에 필요한 것만 추린다.
enum ClaudeEvent: Equatable {
    /// 세션이나 한 차례가 시작됐다. 세션이 어떤 도구를 들고 있는지가 들어 있다.
    case codexHostReady
    case ready(tools: [String], model: String)
    /// 답의 글자 조각.
    case text(String)
    /// 한 메시지의 전체 글. 조각으로 이미 받았다면 화면은 무시한다.
    case fullText(String)
    /// 우리 도구를 부르기 시작했다. 접두사를 뗀 이름이다.
    case toolUse(String)
    /// 한 차례가 끝났다. 오류로 끝났으면 그 내용.
    case finished(error: String?)
    /// 세션이 스스로 끝났다. 오류 출력이 있었으면 그 마지막 줄.
    case closed(String?)

    static func parse(_ line: String) -> [ClaudeEvent] {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return [] }
        switch object["type"] as? String {
        case "system" where object["subtype"] as? String == "init":
            return [.ready(tools: object["tools"] as? [String] ?? [], model: object["model"] as? String ?? "")]
        case "stream_event":
            let event = object["event"] as? [String: Any]
            let delta = event?["delta"] as? [String: Any]
            guard event?["type"] as? String == "content_block_delta", delta?["type"] as? String == "text_delta",
                  let text = delta?["text"] as? String
            else { return [] }
            return [.text(text)]
        case "assistant":
            let blocks = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            return blocks.compactMap { block in
                switch block["type"] as? String {
                case "text":
                    (block["text"] as? String).map { .fullText($0) }
                case "tool_use":
                    (block["name"] as? String).map { .toolUse($0.replacingOccurrences(of: ClaudeSession.prefix, with: "")) }
                default:
                    nil
                }
            }
        case "result":
            let subtype = object["subtype"] as? String ?? "success"
            guard object["is_error"] as? Bool == true || subtype != "success" else { return [.finished(error: nil)] }
            let text = object["result"] as? String ?? ""
            return [.finished(error: text.isEmpty ? subtype : text)]
        default:
            return []
        }
    }
}

/// 앱이 뒤에서 띄우는 Claude Code 세션. 명령 실행이나 파일 편집 같은 기본 도구를 전부 뺀 채,
/// 앱의 도구 서버 하나만 연결한다. 사용자의 설정·플러그인·훅·다른 MCP 서버도 읽지 않는다.
@MainActor final class ClaudeSession {
    nonisolated static let prefix = "mcp__dustoff__"

    /// 세션이 든 도구가 정확히 우리 도구뿐인지. 하나라도 다르면 대화를 시작하지 않는다.
    nonisolated static func holdsOnly(_ ours: [String], tools: [String]) -> Bool {
        !ours.isEmpty && Set(tools) == Set(ours.map { prefix + $0 })
    }

    /// 사용자 메시지를 세션이 읽는 한 줄짜리 JSON으로 만든다.
    nonisolated static func line(for text: String) -> Data {
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": [["type": "text", "text": text]]]]
        return (try? JSONSerialization.data(withJSONObject: message)).map { $0 + Data("\n".utf8) } ?? Data()
    }

    /// Claude Code가 흔히 설치되는 곳.
    nonisolated static var usualLocations: [String] {
        let home = NSHomeDirectory()
        return [home + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", home + "/.claude/local/claude"]
    }

    nonisolated static func locate(in candidates: [String] = usualLocations) -> URL? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    private let process = Process()
    private let input = Pipe()
    private let directory: URL
    private var stopped = false

    /// `port`와 `token`은 도구 서버의 것이다. 같은 계정의 다른 프로세스가 `ps`로 볼 수 없도록,
    /// 인자나 환경변수가 아니라 이 세션만 읽을 수 있는 파일로 넘긴다.
    init(executable: URL, port: UInt16, token: String, prompt: String,
         onEvent: @escaping @MainActor (ClaudeEvent) -> Void) throws {
        let fm = FileManager.default
        directory = fm.temporaryDirectory.appendingPathComponent("Dustoff-chat-" + UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let server: [String: Any] = ["type": "http", "url": "http://127.0.0.1:\(port)/mcp",
                                     "headers": ["Authorization": "Bearer " + token]]
        let configuration = try JSONSerialization.data(withJSONObject: ["mcpServers": ["dustoff": server]])
        let file = directory.appendingPathComponent("tools.json")
        guard fm.createFile(atPath: file.path, contents: configuration, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }

        process.executableURL = executable
        process.arguments = [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
            // 기본 도구 없음, 사용자 설정·플러그인·훅 없음, 우리 도구 서버만.
            "--restricted", "--tools", "", "--setting-sources", "", "--strict-mcp-config", "--mcp-config", file.path,
            "--allowedTools", "mcp__dustoff", "--permission-prompts", "none",
            "--no-session-persistence", "--disable-slash-commands", "--system-prompt", prompt,
            // 목록을 읽고 짧게 답하는 일이라 가벼운 모델로 충분하다. 계정의 사용량도 덜 쓴다.
            "--model", ChatModel.sonnet.rawValue,
        ]
        process.currentDirectoryURL = directory
        process.environment = ["HOME": NSHomeDirectory(), "USER": NSUserName(),
                               "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": NSTemporaryDirectory()]
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        do {
            // 오류 출력은 파일로 받아 두었다가, 세션이 스스로 끝났을 때 마지막 줄을 이유로 보여준다.
            fm.createFile(atPath: errors.path, contents: nil, attributes: [.posixPermissions: 0o600])
            process.standardError = try FileHandle(forWritingTo: errors)
            try process.run()
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }

        // `FileHandle.bytes`는 쓰지 않는다. 그 읽기는 앱 전체가 한 줄로 서서 기다리기 때문에,
        // 조용한 파이프 하나가 다른 세션의 답까지 막는다.
        let chunks = AsyncStream<Data> { continuation in
            output.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    continuation.finish()
                } else {
                    continuation.yield(data)
                }
            }
        }
        Task.detached { [weak self] in
            var buffer = Data()
            for await chunk in chunks {
                buffer.append(chunk)
                while let end = buffer.firstIndex(of: 0x0A) {
                    let events = ClaudeEvent.parse(String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self))
                    buffer.removeSubrange(buffer.startIndex...end)
                    if !events.isEmpty { await MainActor.run { events.forEach(onEvent) } }
                }
            }
            await self?.ended(onEvent)
        }
    }

    private var errors: URL { directory.appendingPathComponent("errors.log") }

    /// 출력이 끊겼다. 우리가 멈춘 것이 아니라면 세션이 스스로 끝난 것이다.
    private func ended(_ onEvent: @MainActor (ClaudeEvent) -> Void) {
        guard !stopped else { return }
        let log = try? String(contentsOf: errors, encoding: .utf8)
        onEvent(.closed(log?.split(separator: "\n").last.map(String.init)))
    }

    /// 세션이 도구 서버에 연결된 뒤에는 설정 파일이 필요 없다. 토큰이 든 파일을 바로 지운다.
    func forgetConfiguration() {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("tools.json"))
    }

    func send(_ text: String) {
        try? input.fileHandleForWriting.write(contentsOf: Self.line(for: text))
    }

    func stop() {
        stopped = true
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        try? FileManager.default.removeItem(at: directory)
    }
}
