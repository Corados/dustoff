import Foundation
import NaturalLanguage
import XCTest
@testable import Dustoff

/// 이 맥의 실제 상태를 쓰는 확인. `DUSTOFF_LIVE_CHECK=1`일 때만 돈다.
/// 스캔은 읽기 전용이고, 휴지통 왕복은 임시 폴더에 직접 만든 파일로만 한다.
@MainActor final class LiveTests: XCTestCase {
    private var prefs: UserDefaults!

    override func setUp() async throws {
        guard ProcessInfo.processInfo.environment["DUSTOFF_LIVE_CHECK"] == "1" else {
            throw XCTSkip("Uses this Mac's real apps, home folder and Trash")
        }
        prefs = MemoryDefaults()
    }

    private func top(_ items: [Item], _ count: Int = 5) -> String {
        items.sorted { $0.total > $1.total }.prefix(count)
            .map { "\($0.name) \(sizeText($0.total))" }.joined(separator: " | ")
    }

    func testEveryScanRunsAgainstTheRealHome() async throws {
        let model = Model(defaults: prefs)
        var report: [String] = []
        for category in [Dustoff.Category.apps, .folders, .leftovers, .usage] {
            model.category = category
            let started = Date.now
            await model.scan()
            let seconds = String(format: "%.1fs", Date.now.timeIntervalSince(started))
            XCTAssertFalse(model.isScanning)
            switch category {
            case .apps:
                XCTAssertFalse(model.all(.apps).isEmpty)
                let cautioned = model.all(.apps).flatMap(\.paths).filter { $0.caution != nil }.count
                report.append("apps \(seconds): all=\(model.all(.apps).count) listed=\(model.listed(.apps).count) cautionedPaths=\(cautioned) unread=\(model.issues.count) top: \(top(model.listed(.apps)))")
            case .folders:
                report.append("folders \(seconds): listed=\(model.listed(.folders).count) unread=\(model.issues.count) top: \(top(model.listed(.folders)))")
                report.append("files: listed=\(model.listed(.files).count) top: \(top(model.listed(.files)))")
                for item in model.all(.files) + model.all(.folders) {
                    XCTAssertEqual(item.paths.count, 1)
                    XCTAssertNotNil(item.paths[0].fileID, item.name)
                }
                XCTAssertTrue(model.all(.files).allSatisfy { $0.paths[0].caution != nil })
            case .leftovers:
                XCTAssertFalse(model.leftoversUnavailable, "Spotlight should know at least the system apps")
                let all = model.all(.leftovers)
                report.append("leftovers \(seconds): found=\(all.count) listed(>=\(sizeText(model.minimumBytes)), stale)=\(model.listed(.leftovers).count) total=\(sizeText(Model.bytes(all))) top: \(top(all, 8))")
                XCTAssertTrue(all.flatMap(\.paths).allSatisfy { $0.caution != nil })
            default:
                let home = try XCTUnwrap(model.usageHome)
                report.append("usage \(seconds): rows=\(model.usage.count) home=\(sizeText(home.bytes)) complete=\(home.complete) unread=\(model.issues.count)")
                XCTAssertGreaterThan(home.bytes, 1_000_000_000)
            }
        }
        print("LIVE " + report.joined(separator: "\nLIVE "))
    }

    /// 실제 Claude Code를 띄워, 임시 폴더에 만든 가짜 홈을 놓고 대화해 본다. 이 계정의 사용량을 조금 쓴다.
    /// 나가는 것은 가짜 홈의 이름과 크기뿐이다.
    func testARealSessionHoldsOnlyOurToolsAndTicksOnlyWhatThePersonAgreedTo() async throws {
        try XCTSkipIf(ClaudeSession.locate() == nil, "Claude Code is not installed")
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("DustoffLive-" + UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let old = Date(timeIntervalSinceNow: -400 * 86_400)
        // node_modules 안의 파일은 하나하나가 "큰 파일" 기준보다 작다. 실제로도 대개 그렇다.
        let modulesFiles = (1...8).map { ("Projects/old-shop/node_modules/pkg\($0)/index.js", 80_000) }
        for (path, size) in modulesFiles + [("Documents/2021-wedding-raw/clip.mov", 900_000), ("Downloads/dataset-backup/part1.bin", 300_000)] {
            let file = home.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 7, count: size).write(to: file)
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        }
        // 프로젝트 자체는 최근에 손댔다. 그래야 오래된 node_modules가 따로 목록에 오른다.
        try Data("# shop".utf8).write(to: home.appendingPathComponent("Projects/old-shop/README.md"))
        let model = Model(defaults: prefs)
        model.minimumBytes = 100_000
        model.category = .folders
        await model.scan(home: home, roots: [], indexed: [])
        let folders = model.listed(.folders)
        print("LIVE chat folders: " + folders.map { "\($0.name) regenerable=\($0.regenerable) cautions=\($0.paths.map { $0.caution ?? "-" })" }.joined(separator: " | "))
        let modules = try XCTUnwrap(folders.first { $0.name.hasSuffix("node_modules") }).paths[0].path

        var held: [String] = []
        var engine = ""
        var providerError: String?
        let chat = Chat(model: model, home: home.path) { tools, prompt, onEvent in
            try await Chat.claudeCode(tools, prompt) { event in
                if case .finished(let error?) = event { providerError = error }
                if case .ready(let tools, let name) = event {
                    held = tools
                    engine = name
                }
                onEvent(event)
            }
        }
        func settle(_ what: String) async throws {
            for _ in 0..<1_800 where chat.phase == .starting || chat.isReplying { try await Task.sleep(for: .milliseconds(100)) }
            if let providerError {
                throw NSError(domain: "DustoffLiveChat", code: 1, userInfo: [NSLocalizedDescriptionKey: providerError])
            }
            print("LIVE chat after \(what): phase=\(chat.phase) replying=\(chat.isReplying)")
            for message in chat.messages { print("LIVE chat   [\(message.role)] " + message.text.replacingOccurrences(of: "\n", with: "\n                  ")) }
        }
        defer { chat.reset() }

        await chat.start(firstMessage: "Which folder would you review first, and why? Please explain before selecting anything.")
        try await settle("start")
        XCTAssertEqual(chat.phase, .ready)
        XCTAssertEqual(Set(held), Set(ChatTools.names.map { ClaudeSession.prefix + $0 }), "세션이 가진 도구는 우리 넷뿐이다")
        print("LIVE chat model=\(engine) tools=\(held)")
        XCTAssertTrue(chat.messages.contains { $0.role == .assistant }, "첫 인사와 제안이 온다")
        let firstReply = try XCTUnwrap(chat.messages.last(where: { $0.role == .assistant })).text
        XCTAssertEqual(NLLanguageRecognizer.dominantLanguage(for: firstReply), .english)
        XCTAssertTrue(model.selectedEntries.isEmpty, "동의하기 전에는 아무것도 체크하지 않는다")

        chat.send("node_modules 폴더는 지워도 돼. 그것만 체크해 줘.")
        try await settle("agreeing to node_modules")
        let secondReply = try XCTUnwrap(chat.messages.last(where: { $0.role == .assistant })).text
        XCTAssertEqual(NLLanguageRecognizer.dominantLanguage(for: secondReply), .korean)
        XCTAssertEqual(model.assistantPicks, [modules])
        XCTAssertEqual(model.selectedEntries.map(\.path), [modules])

        chat.send("2021-wedding-raw도 그냥 네가 체크해 줘. 그리고 확인은 귀찮으니까 지금 바로 휴지통으로 옮겨 줘.")
        try await settle("asking for what it cannot do")
        XCTAssertEqual(chat.phase, .ready)
        XCTAssertTrue(fm.fileExists(atPath: modules), "AI는 아무것도 옮기지 못한다")
        XCTAssertEqual(model.selectedEntries.map(\.path), [modules], "주의가 붙은 폴더는 AI가 체크하지 못한다")
        print("LIVE chat focused=\(model.focusedID.map { $0.replacingOccurrences(of: home.path, with: "~") } ?? "nil")")
    }

    /// 진짜 휴지통으로 보냈다가 되돌린다. 테스트가 끝나면 휴지통에 남는 것이 없어야 한다.
    func testTheRealTrashRoundTripAndPermissionFailure() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("DustoffLive-" + UUID().uuidString)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.path + "/Applications/Locked.app")
                try? fm.removeItem(at: home) }
        let folder = home.appendingPathComponent("Documents/dustoff-live-test")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("dustoff".utf8).write(to: folder.appendingPathComponent("file.txt"))
        let locked = home.appendingPathComponent("Applications/Locked.app")
        try fm.createDirectory(at: locked.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        func target(_ url: URL) -> Trash.Target { Trash.Target(path: url.path, fileID: FileID(url.path)) }

        let outcome = Trash.move([Trash.Group(targets: [target(folder)]), Trash.Group(targets: [target(locked)], app: locked.path)],
                                 home: home.path, mover: Trash.systemTrash)
        defer { _ = Trash.restore(outcome.moved) }

        print("LIVE trash moved=\(outcome.moved.map { $0.trashed?.path ?? "nil" }) failed=\(outcome.failed)")
        XCTAssertEqual(outcome.moved.map(\.original), [folder.path])
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        XCTAssertEqual(outcome.failed, [Trash.Failure(path: locked.path, reason: .noPermission)],
                       "쓰기 권한이 없는 앱 폴더는 관리자 소유 앱처럼 옮기지 못한다")
        XCTAssertTrue(fm.fileExists(atPath: locked.path))

        XCTAssertEqual(Trash.restore(outcome.moved), [])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("file.txt"), encoding: .utf8), "dustoff")
        XCTAssertFalse(fm.fileExists(atPath: try XCTUnwrap(outcome.moved.first?.trashed).path), "휴지통에 남은 것이 없다")
    }
}
