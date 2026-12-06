import Foundation
import XCTest
@testable import Dustoff

/// 대화의 상태 관리를 가짜 세션으로 시험한다. 실제 Claude Code는 띄우지 않는다.
@MainActor final class ChatTests: XCTestCase {
    private let fm = FileManager.default
    private var home: URL!
    private var model: Model!
    private var chat: Chat!
    // 가짜 세션이 받은 것.
    private var sent: [String] = []
    private var accepted = 0
    private var stopped = 0
    private var offered: [ChatTool] = []
    private var prompt = ""
    private var emit: (ClaudeEvent) -> Void = { _ in }
    private var launchError: Error?
    private let ours = ChatTools.names.map { ClaudeSession.prefix + $0 }

    override func setUp() async throws {
        home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString).appendingPathComponent("home")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        model = Model(defaults: MemoryDefaults())
        model.minimumBytes = 4_096
        model.thresholdDays = 0
        sent = []
        accepted = 0
        stopped = 0
        offered = []
        launchError = nil
        chat = Chat(model: model, home: home.path) { [unowned self] tools, prompt, onEvent in
            if let launchError { throw launchError }
            offered = tools
            self.prompt = prompt
            emit = onEvent
            return Chat.Connection(send: { self.sent.append($0) }, accept: { self.accepted += 1 }, stop: { self.stopped += 1 })
        }
    }

    override func tearDown() async throws {
        try fm.removeItem(at: home.deletingLastPathComponent())
    }

    /// 세션이 확인되고 첫 인사까지 끝난 상태로 만든다.
    private func ready(_ firstMessage: String = "") async {
        await chat.start(firstMessage: firstMessage)
        emit(.ready(tools: ours, model: "m"))
        emit(.finished(error: nil))
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "기다려도 일어나지 않았다")
    }

    private var texts: [String] { chat.messages.map(\.text) }

    func testFirstQuestionAndLanguageSwitchReachTheSameSession() async {
        await chat.start(firstMessage: "  Where should I start? ")
        XCTAssertEqual(sent, ["Where should I start?"])
        XCTAssertEqual(chat.messages.first?.text, sent.first)
        emit(.ready(tools: ours, model: "m"))
        emit(.finished(error: nil))
        chat.send("이 폴더는 왜 후보인가요?")
        XCTAssertEqual(sent, ["Where should I start?", "이 폴더는 왜 후보인가요?"])
        XCTAssertEqual(accepted, 1)
    }

    func testStartsWithOurToolsAndLetsThemRunOnlyAfterCheckingTheSession() async {
        XCTAssertEqual(chat.phase, .idle)
        model.category = .folders

        await chat.start()

        XCTAssertEqual(offered.map(\.name), ChatTools.names)
        XCTAssertFalse(prompt.isEmpty)
        XCTAssertEqual(chat.phase, .starting)
        XCTAssertEqual(chat.status, "Claude Code에 연결하는 중…")
        XCTAssertEqual(sent, ["[앱 알림] 사용자가 대화를 시작했습니다. 지금 보고 있는 목록: 폴더."],
                       "첫 메시지를 보내야 세션이 도구 목록을 알려 온다")
        XCTAssertEqual(accepted, 0, "확인 전에는 도구가 실행되지 않는다")

        emit(.ready(tools: ours.reversed(), model: "m"))

        XCTAssertEqual(accepted, 1)
        XCTAssertEqual(chat.phase, .ready)
        XCTAssertTrue(chat.isReplying)
        emit(.ready(tools: ours, model: "m"))
        XCTAssertEqual(accepted, 1, "차례마다 다시 확인하지만 한 번만 연다")
    }

    func testRefusesASessionThatHoldsAnyOtherTool() async {
        await chat.start()

        emit(.ready(tools: ours + ["Bash"], model: "m"))

        XCTAssertEqual(accepted, 0)
        XCTAssertEqual(stopped, 1)
        guard case .failed(let reason) = chat.phase else { return XCTFail("\(chat.phase)") }
        XCTAssertTrue(reason.contains("도구"), reason)
        emit(.text("무시돼야 하는 글"))
        XCTAssertTrue(chat.messages.isEmpty)
    }

    func testASessionThatChangesItsToolsLaterIsStopped() async {
        await ready()
        chat.send("안녕")

        emit(.ready(tools: ours + ["Write"], model: "m"))

        XCTAssertEqual(stopped, 1)
        guard case .failed = chat.phase else { return XCTFail("\(chat.phase)") }
        XCTAssertEqual(texts, ["안녕"], "지금까지의 대화는 남겨 둔다")
    }

    func testAnythingSaidBeforeTheSessionWasCheckedStopsIt() async {
        await chat.start()

        emit(.text("확인도 전에 온 글"))

        XCTAssertEqual(stopped, 1)
        XCTAssertEqual(accepted, 0)
        guard case .failed = chat.phase else { return XCTFail("\(chat.phase)") }
        XCTAssertTrue(chat.messages.isEmpty)
    }

    func testStreamsAReplyIntoOneMessageAndStartsANewOneAfterAToolCall() async {
        await chat.start()
        emit(.ready(tools: ours, model: "m"))
        XCTAssertEqual(chat.status, "생각하는 중…")

        emit(.text("폴더 목록을 "))
        emit(.text("볼게요."))
        XCTAssertEqual(texts, ["폴더 목록을 볼게요."])
        XCTAssertNil(chat.status, "글이 오는 동안에는 글이 곧 진행 표시다")
        emit(.fullText("폴더 목록을 볼게요."))
        XCTAssertEqual(texts, ["폴더 목록을 볼게요."], "조각으로 받은 글을 다시 넣지 않는다")

        emit(.toolUse("list_candidates"))
        XCTAssertEqual(chat.status, "목록을 읽는 중…")
        emit(.text("가장 큰 것은 archive입니다."))
        XCTAssertEqual(texts, ["폴더 목록을 볼게요.", "가장 큰 것은 archive입니다."])
        XCTAssertEqual(chat.messages.map(\.role), [.assistant, .assistant])

        emit(.finished(error: nil))
        XCTAssertFalse(chat.isReplying)
        XCTAssertNil(chat.status)
    }

    func testAReplyThatArrivesWholeIsShownOnce() async {
        await ready()
        chat.send("안녕")

        emit(.fullText("안녕하세요."))
        emit(.toolUse("get_selection"))
        emit(.fullText("지금 체크된 것은 없습니다."))
        emit(.finished(error: nil))

        XCTAssertEqual(texts, ["안녕", "안녕하세요.", "지금 체크된 것은 없습니다."])
    }

    func testWhatThePersonSaysDuringAReplyIsSentWhenTheReplyEnds() async {
        await chat.start()
        chat.send("아직 확인 전")
        XCTAssertTrue(chat.messages.isEmpty, "세션이 확인되기 전에는 보내지 않는다")
        emit(.ready(tools: ours, model: "m"))

        chat.send("  하나  ")
        chat.send("둘")
        chat.send("   ")

        XCTAssertEqual(sent.count, 1, "답이 오는 중에는 보내지 않고 모아 둔다")
        XCTAssertEqual(texts, ["하나", "둘"])
        XCTAssertEqual(chat.messages.map(\.role), [.person, .person])

        emit(.finished(error: nil))

        XCTAssertEqual(sent.last, "하나\n\n둘")
        XCTAssertTrue(chat.isReplying)
        emit(.finished(error: nil))
        XCTAssertFalse(chat.isReplying)
        chat.send("셋")
        XCTAssertEqual(sent.last, "셋")
        XCTAssertEqual(sent.count, 3)
    }

    func testTellsTheAssistantWhenAScanItAskedForFinishes() async throws {
        let file = home.appendingPathComponent("Documents/archive/video.mov")
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 4, count: 8_192).write(to: file)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -200 * 86_400)], ofItemAtPath: file.path)
        await ready("폴더 전체 조사해줘")
        let list = try XCTUnwrap(offered.first { $0.name == "list_candidates" })

        let reply = await list.run(["category": "folders"])
        XCTAssertTrue(reply.text.contains("scan_required"), reply.text)
        XCTAssertEqual(sent.count, 1)

        await model.scan(home: home, roots: [], indexed: [], destination: .folders)
        try await eventually { self.sent.count == 2 }

        XCTAssertEqual(sent.last, "[앱 알림] 폴더 목록 스캔이 끝났습니다. 항목 1개.")
        XCTAssertEqual(chat.messages.last?.role, .notice)
        XCTAssertEqual(chat.messages.last?.text, "폴더 목록 스캔이 끝났습니다. 항목 1개.")
        XCTAssertTrue(chat.isReplying)

        // 이미 알린 스캔을 다시 알리지 않는다.
        model.thresholdDays = 30
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(sent.count, 2)
    }

    func testReportsAMoveToTheAssistantAsCountsOnly() async {
        await ready()
        model.lastMove = Model.MoveResult(
            moved: [Trash.Moved(original: home.path + "/Documents/secret-plan", trashed: nil),
                    Trash.Moved(original: home.path + "/Movies/a.mov", trashed: nil)],
            failed: [Trash.Failure(path: home.path + "/Movies/b.mov", reason: .changed)], bytes: 1_500_000_000)

        chat.noteMove()

        XCTAssertEqual(sent.last, "[앱 알림] 사용자가 경로 2개(1.5GB)를 휴지통으로 옮겼습니다. 옮기지 못한 경로 1개.")
        XCTAssertFalse(sent.joined().contains("secret-plan"), "무엇을 옮겼는지는 알리지 않는다")
        XCTAssertEqual(chat.messages.last?.role, .notice)
    }

    func testAnErrorInOneTurnIsShownAndTheConversationGoesOn() async {
        await ready()
        chat.send("안녕")

        emit(.finished(error: "Claude usage limit reached"))

        XCTAssertEqual(chat.phase, .ready)
        XCTAssertFalse(chat.isReplying)
        XCTAssertEqual(chat.messages.last?.role, .notice)
        XCTAssertTrue(chat.messages.last?.text.contains("Claude usage limit reached") == true)
        chat.send("다시")
        XCTAssertEqual(sent.last, "다시")
    }

    func testAnErrorBeforeTheSessionWasCheckedIsTheReasonItDidNotStart() async {
        await chat.start()

        emit(.finished(error: "Invalid API key · Please run /login"))

        XCTAssertEqual(stopped, 1)
        guard case .failed(let reason) = chat.phase else { return XCTFail("\(chat.phase)") }
        XCTAssertTrue(reason.contains("Please run /login"), reason)
    }

    func testASessionThatEndsByItselfSaysWhy() async {
        await ready()

        emit(.closed("error: unknown option '--restricted'"))

        XCTAssertEqual(stopped, 1)
        guard case .failed(let reason) = chat.phase else { return XCTFail("\(chat.phase)") }
        XCTAssertTrue(reason.contains("unknown option"), reason)
        chat.send("들리나요")
        XCTAssertTrue(chat.messages.isEmpty)
    }

    func testAFailedLaunchIsShownWithItsReason() async {
        launchError = Chat.Failure(message: "Claude Code를 찾지 못했습니다.")

        await chat.start()

        XCTAssertEqual(chat.phase, .failed("Claude Code를 찾지 못했습니다."))
        XCTAssertTrue(sent.isEmpty)

        launchError = nil
        await chat.start()
        XCTAssertEqual(chat.phase, .starting, "실패한 뒤에는 다시 시작할 수 있다")
    }

    func testResetEndsTheSessionAndIgnoresWhatArrivesLate() async throws {
        let file = home.appendingPathComponent("Documents/archive/video.mov")
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 4, count: 8_192).write(to: file)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -200 * 86_400)], ofItemAtPath: file.path)
        model.category = .folders
        await model.scan(home: home, roots: [], indexed: [])
        await ready()
        chat.send("안녕")
        let late = emit
        let list = try XCTUnwrap(offered.first { $0.name == "list_candidates" })
        let select = try XCTUnwrap(offered.first { $0.name == "select" })
        let listed = await list.run(["category": "folders"])
        XCTAssertTrue(listed.text.contains("\"p1\""), listed.text)

        chat.reset()

        XCTAssertEqual(stopped, 1)
        XCTAssertEqual(chat.phase, .idle)
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertFalse(chat.isReplying)
        late(.text("늦게 온 글"))
        late(.closed(nil))
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertEqual(chat.phase, .idle)
        // 끝난 대화의 도구 요청이 늦게 도착해도 체크는 바뀌지 않는다.
        let refused = await select.run(["path_ids": ["p1"], "ticked": true])
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(model.selectedEntries.isEmpty)
    }
}
