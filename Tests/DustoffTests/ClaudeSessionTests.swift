import Foundation
import XCTest
@testable import Dustoff

/// 줄 모양은 Claude Code 2.1.330의 실제 출력에서 가져왔다(식별자만 지움).
final class ClaudeSessionTests: XCTestCase {
    func testReadsTheToolsASessionStartedWith() {
        let line = #"{"type":"system","subtype":"init","cwd":"/tmp/x","session_id":"x","tools":["mcp__dustoff__list_candidates","mcp__dustoff__select"],"mcp_servers":[{"name":"dustoff","status":"connected","source":"dynamic"}],"model":"claude-sonnet-5-5","permissionMode":"default","slash_commands":[],"apiKeySource":"none","claude_code_version":"2.1.330","skills":[]}"#
        XCTAssertEqual(ClaudeEvent.parse(line),
                       [.ready(tools: ["mcp__dustoff__list_candidates", "mcp__dustoff__select"], model: "claude-sonnet-5-5")])
    }

    func testStreamsTextAsItArrivesAndIgnoresTheRestOfTheStream() {
        let delta = #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"hello there"}},"session_id":"x","parent_tool_use_id":null,"uuid":"x"}"#
        XCTAssertEqual(ClaudeEvent.parse(delta), [.text("hello there")])
        for quiet in [
            #"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}},"session_id":"x"}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}}}"#,
            #"{"type":"stream_event","event":{"type":"message_stop"},"session_id":"x"}"#,
            #"{"type":"system","subtype":"status","status":"requesting","session_id":"x","uuid":"x"}"#,
            #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","rateLimitType":"five_hour"},"uuid":"x"}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":[{"type":"text","text":"[]"}]}]}}"#,
            "not json at all", "",
        ] {
            XCTAssertEqual(ClaudeEvent.parse(quiet), [], quiet)
        }
    }

    func testAFinishedMessageCarriesItsWholeTextAndItsToolCalls() {
        let line = #"{"type":"assistant","message":{"model":"claude-sonnet-5-5","id":"x","type":"message","role":"assistant","content":[{"type":"text","text":"Mango."},{"type":"tool_use","id":"toolu_1","name":"mcp__dustoff__select","input":{"path_ids":["p1"]}}],"stop_reason":null}}"#
        XCTAssertEqual(ClaudeEvent.parse(line), [.fullText("Mango."), .toolUse("select")])
    }

    func testATurnEndsWithSuccessOrWithTheErrorTheSessionReported() {
        let success = #"{"type":"result","subtype":"success","is_error":false,"result":"Done.","total_cost_usd":0.0059,"num_turns":2,"permission_denials":[]}"#
        XCTAssertEqual(ClaudeEvent.parse(success), [.finished(error: nil)])
        let failure = #"{"type":"result","subtype":"success","is_error":true,"result":"Invalid API key · Please run /login","num_turns":1}"#
        XCTAssertEqual(ClaudeEvent.parse(failure), [.finished(error: "Invalid API key · Please run /login")])
        let silent = #"{"type":"result","subtype":"error_during_execution","is_error":true,"num_turns":1}"#
        XCTAssertEqual(ClaudeEvent.parse(silent), [.finished(error: "error_during_execution")])
    }

    func testOnlyASessionHoldingExactlyOurToolsIsAccepted() {
        let ours = ["list_candidates", "select"]
        XCTAssertTrue(ClaudeSession.holdsOnly(ours, tools: ["mcp__dustoff__select", "mcp__dustoff__list_candidates"]))
        XCTAssertFalse(ClaudeSession.holdsOnly(ours, tools: ["mcp__dustoff__select", "mcp__dustoff__list_candidates", "Bash"]),
                       "기본 도구가 하나라도 섞여 있으면 받아들이지 않는다")
        XCTAssertFalse(ClaudeSession.holdsOnly(ours, tools: ["mcp__dustoff__select"]), "우리 도구가 빠져도 안 된다")
        XCTAssertFalse(ClaudeSession.holdsOnly(ours, tools: ["mcp__other__select", "mcp__dustoff__list_candidates"]))
        XCTAssertFalse(ClaudeSession.holdsOnly(ours, tools: []))
    }

    func testAUserMessageIsOneLineOfJSON() throws {
        let data = ClaudeSession.line(for: "첫 줄\n둘째 줄 \"따옴표\"")
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.hasSuffix("\n"))
        XCTAssertEqual(text.dropLast().filter { $0 == "\n" }.count, 0, "메시지 안의 줄바꿈이 줄을 나누면 안 된다")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "user")
        let message = try XCTUnwrap(object["message"] as? [String: Any])
        XCTAssertEqual(message["role"] as? String, "user")
        XCTAssertEqual((message["content"] as? [[String: Any]])?.first?["text"] as? String, "첫 줄\n둘째 줄 \"따옴표\"")
    }

    /// 가짜 실행 파일로 프로세스를 실제로 띄워 본다. 받은 인자와 환경, 설정 파일을 적어 두고 정해진 줄을 내보낸다.
    @MainActor func testStartsTheToolLockedDownAndReportsWhyItEnded() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let script = root.appendingPathComponent("claude")
        let body = """
            #!/bin/sh
            out="$(dirname "$0")"
            printf '%s\\n' "$@" > "$out/args"
            while [ $# -gt 0 ]; do [ "$1" = "--mcp-config" ] && config="$2"; shift; done
            echo "$config" > "$out/config-path"
            stat -f '%Lp %Sp' "$config" > "$out/mode"
            stat -f '%Lp' "$(dirname "$config")" >> "$out/mode"
            cat "$config" > "$out/config"
            env > "$out/env"
            pwd > "$out/pwd"
            echo '{"type":"system","subtype":"init","tools":["mcp__dustoff__select"],"model":"fake"}'
            read -r line
            printf '%s\\n' "$line" > "$out/input"
            echo '{"type":"result","subtype":"success","is_error":false,"result":"ok"}'
            echo "warming up" >&2
            echo "fatal: no more turns" >&2
            exit 3
            """
        fm.createFile(atPath: script.path, contents: Data(body.utf8), attributes: [.posixPermissions: 0o755])
        func read(_ name: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
        }
        var events: [ClaudeEvent] = []

        let session = try ClaudeSession(executable: script, port: 4242, token: "secret-token", prompt: "PROMPT") { events.append($0) }
        session.send("hello \"there\"")
        for _ in 0..<500 where !events.contains(.closed("fatal: no more turns")) { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(events, [.ready(tools: ["mcp__dustoff__select"], model: "fake"), .finished(error: nil),
                                .closed("fatal: no more turns")])
        XCTAssertTrue(try read("input").contains(#"hello \"there\""#))

        let arguments = try read("args").components(separatedBy: "\n")
        func value(after flag: String) -> String? { arguments.firstIndex(of: flag).map { arguments[$0 + 1] } }
        XCTAssertEqual(value(after: "--tools"), "", "기본 도구를 하나도 주지 않는다")
        XCTAssertEqual(value(after: "--setting-sources"), "", "사용자 설정과 훅, 플러그인을 읽지 않는다")
        XCTAssertEqual(value(after: "--allowedTools"), "mcp__dustoff")
        XCTAssertEqual(value(after: "--system-prompt"), "PROMPT")
        XCTAssertEqual(value(after: "--model"), "sonnet")
        for flag in ["-p", "--restricted", "--strict-mcp-config", "--no-session-persistence", "--disable-slash-commands"] {
            XCTAssertTrue(arguments.contains(flag), flag)
        }
        XCTAssertFalse(arguments.joined().contains("secret-token"), "토큰은 다른 프로세스가 볼 수 있는 인자에 넣지 않는다")

        let environment = try read("env")
        XCTAssertFalse(environment.contains("secret-token"))
        let names = Set(environment.split(separator: "\n").compactMap { $0.split(separator: "=").first.map(String.init) })
        XCTAssertEqual(names.subtracting(["PWD", "SHLVL", "_", "OLDPWD"]), ["HOME", "USER", "PATH", "TMPDIR"],
                       "이 앱이 물려받은 환경변수를 넘기지 않는다")

        let configuration = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try read("config").utf8)) as? [String: Any])
        let server = try XCTUnwrap((configuration["mcpServers"] as? [String: Any])?["dustoff"] as? [String: Any])
        XCTAssertEqual(server["url"] as? String, "http://127.0.0.1:4242/mcp")
        XCTAssertEqual((server["headers"] as? [String: String])?["Authorization"], "Bearer secret-token")
        XCTAssertEqual(try read("mode"), "600 -rw-------\n700\n", "설정 파일과 그 폴더는 이 사용자만 읽을 수 있다")

        let file = try read("config-path").trimmingCharacters(in: .newlines)
        XCTAssertEqual(URL(fileURLWithPath: try read("pwd").trimmingCharacters(in: .newlines)).resolvingSymlinksInPath().path,
                       URL(fileURLWithPath: file).deletingLastPathComponent().resolvingSymlinksInPath().path,
                       "빈 임시 폴더에서 돈다")
        XCTAssertTrue(fm.fileExists(atPath: file))
        session.forgetConfiguration()
        XCTAssertFalse(fm.fileExists(atPath: file))
        session.stop()
        XCTAssertFalse(fm.fileExists(atPath: URL(fileURLWithPath: file).deletingLastPathComponent().path))
    }

    /// 세션은 오래 살아 있고, 그동안 오류 출력에는 아무것도 쓰지 않는 것이 보통이다.
    /// 그 조용한 오류 출력을 기다리느라 답을 읽지 못하면 안 된다.
    @MainActor func testKeepsReadingRepliesWhileTheSessionStaysAlive() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let script = root.appendingPathComponent("claude")
        let body = """
            #!/bin/sh
            echo '{"type":"system","subtype":"init","tools":[],"model":"fake"}'
            while read -r line; do
              sleep 0.2
              echo '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"hi"}}}'
              echo '{"type":"result","subtype":"success","is_error":false,"result":"ok"}'
            done
            """
        fm.createFile(atPath: script.path, contents: Data(body.utf8), attributes: [.posixPermissions: 0o755])
        var events: [ClaudeEvent] = []
        let session = try ClaudeSession(executable: script, port: 1, token: "t", prompt: "p") { events.append($0) }
        defer { session.stop() }

        for turn in 1...2 {
            session.send("turn \(turn)")
            for _ in 0..<300 where events.filter({ $0 == .finished(error: nil) }).count < turn { try await Task.sleep(for: .milliseconds(10)) }
        }

        XCTAssertEqual(events, [.ready(tools: [], model: "fake"), .text("hi"), .finished(error: nil), .text("hi"), .finished(error: nil)])
    }

    @MainActor func testStoppingASessionIsNotReportedAsTheSessionEndingByItself() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let script = root.appendingPathComponent("claude")
        let body = "#!/bin/sh\necho '{\"type\":\"system\",\"subtype\":\"init\",\"tools\":[],\"model\":\"fake\"}'\nwhile read line; do :; done\n"
        fm.createFile(atPath: script.path, contents: Data(body.utf8), attributes: [.posixPermissions: 0o755])
        var events: [ClaudeEvent] = []
        let session = try ClaudeSession(executable: script, port: 1, token: "t", prompt: "p") { events.append($0) }
        for _ in 0..<500 where events.isEmpty { try await Task.sleep(for: .milliseconds(10)) }

        session.stop()
        try await Task.sleep(for: .milliseconds(300))

        XCTAssertEqual(events, [.ready(tools: [], model: "fake")])
    }

    func testAMissingToolFailsToStartAndLeavesNothingBehind() async throws {
        let before = try FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory()).filter { $0.hasPrefix("Dustoff-chat-") }
        let missing = URL(fileURLWithPath: "/nonexistent/claude")

        let failed: Bool = await MainActor.run {
            (try? ClaudeSession(executable: missing, port: 1, token: "t", prompt: "p") { _ in }) == nil
        }

        XCTAssertTrue(failed)
        let after = try FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory()).filter { $0.hasPrefix("Dustoff-chat-") }
        XCTAssertEqual(Set(after), Set(before))
    }

    func testFindsTheFirstInstalledCommandLineTool() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let missing = root.appendingPathComponent("a/claude").path
        let notExecutable = root.appendingPathComponent("b-claude").path
        let installed = root.appendingPathComponent("c-claude").path
        fm.createFile(atPath: notExecutable, contents: Data(), attributes: [.posixPermissions: 0o644])
        fm.createFile(atPath: installed, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])

        XCTAssertEqual(ClaudeSession.locate(in: [missing, notExecutable, installed])?.path, installed)
        XCTAssertNil(ClaudeSession.locate(in: [missing, notExecutable]))
    }
}
