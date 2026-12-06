import Foundation
import XCTest
@testable import Dustoff

/// AI에게 내주는 도구를, 임시 폴더의 가짜 홈을 실제로 스캔한 결과 위에서 불러 본다.
@MainActor final class ChatToolsTests: XCTestCase {
    private let fm = FileManager.default
    private var home: URL!
    private var model: Model!
    private var tools: ChatTools!
    private var asked: [Dustoff.Category] = []
    private let old = Date(timeIntervalSinceNow: -200 * 86_400)

    override func setUp() async throws {
        home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString).appendingPathComponent("home")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        model = Model(defaults: MemoryDefaults())
        model.minimumBytes = 4_096
        model.thresholdDays = 0
        tools = ChatTools(model: model, home: home.path)
        tools.onScanNeeded = { [unowned self] in asked.append($0) }
        asked = []
    }

    override func tearDown() async throws {
        try fm.removeItem(at: home.deletingLastPathComponent())
    }

    @discardableResult private func write(_ relative: String, size: Int = 8_192) throws -> String {
        let file = home.appendingPathComponent(relative)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 4, count: size).write(to: file)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        return file.path
    }

    @discardableResult private func makeApp(_ name: String, id: String) throws -> String {
        let app = home.appendingPathComponent("Applications/\(name).app")
        try fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        try Data(repeating: 1, count: 8_192).write(to: app.appendingPathComponent("Contents/binary"))
        return app.path
    }

    private func scan(_ category: Dustoff.Category) async {
        model.category = category
        await model.scan(home: home, roots: [home.appendingPathComponent("Applications")], indexed: ["com.other.app"])
    }

    private func call(_ name: String, _ arguments: [String: Any] = [:]) async throws -> [String: Any] {
        let tool = try XCTUnwrap(tools.tools.first { $0.name == name })
        let output = await tool.run(arguments)
        XCTAssertFalse(output.text.contains(home.path), "홈 폴더의 절대 경로는 밖으로 나가지 않는다: \(output.text)")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.text.utf8)) as? [String: Any])
    }

    private func items(_ reply: [String: Any]) -> [[String: Any]] { reply["items"] as? [[String: Any]] ?? [] }
    private func paths(_ item: [String: Any]) -> [[String: Any]] { item["paths"] as? [[String: Any]] ?? [] }

    func testOffersExactlyTheFourToolsTheSessionIsCheckedAgainst() {
        XCTAssertEqual(tools.tools.map(\.name), ChatTools.names)
        XCTAssertEqual(ChatTools.names, ["list_candidates", "select", "show", "get_selection"])
        for tool in tools.tools {
            XCTAssertEqual(tool.inputSchema["type"] as? String, "object", tool.name)
            XCTAssertFalse(tool.description.isEmpty)
        }
    }

    func testAnUnscannedListWaitsWithoutChangingTheScreen() async throws {
        try write("Documents/archive/video.mov")
        model.category = .apps

        let waiting = try await call("list_candidates", ["category": "folders"])

        XCTAssertEqual(waiting["status"] as? String, "scan_required")
        XCTAssertEqual(waiting["button"] as? String, "조사")
        XCTAssertEqual(waiting["tab"] as? String, "폴더")
        XCTAssertFalse(model.isScanning)
        XCTAssertNil(waiting["items"])
        XCTAssertEqual(model.category, .apps)
        XCTAssertEqual(asked, [.folders])

        await scan(.folders)
        let ready = try await call("list_candidates", ["category": "folders"])
        XCTAssertEqual(ready["status"] as? String, "ready")
        XCTAssertEqual(items(ready).map { $0["name"] as? String }, ["~/Documents/archive"])
        XCTAssertEqual(asked, [.folders], "끝난 스캔은 다시 요청하지 않는다")
    }

    func testChatIdentifiesFolderAccessSetupBeforeTheFirstFileScan() async throws {
        model = Model(defaults: MemoryDefaults(), preparingLaunch: true)
        tools = ChatTools(model: model, home: home.path)
        let waiting = try await call("list_candidates", ["category": "files", "query": "scene"])
        XCTAssertEqual(waiting["status"] as? String, "access_required")
        XCTAssertEqual(waiting["button"] as? String, "폴더 함께 허용…")
        XCTAssertNil(waiting["items"])
        model.folderAccess.useCurrentPermissions()
        let queued = try await call("list_candidates", ["category": "files"])
        XCTAssertEqual(queued["status"] as? String, "scanning")
    }

    func testFileSearchSpansMacAndExternalDriveAndCanBeScoped() async throws {
        try write("Documents/scene.mp4")
        try write("CARD/scene.mp4", size: 30)
        let cardURL = home.deletingLastPathComponent().appendingPathComponent("CARD")
        try fm.moveItem(at: home.appendingPathComponent("CARD"), to: cardURL)
        model.updateVolumes([try XCTUnwrap(StorageVolume(url: cardURL))])
        await scan(.files)

        let external = cardURL.appendingPathComponent("scene.mp4").path
        let all = try await call("list_candidates", ["category": "files", "query": "scene"])
        XCTAssertEqual(all["external_drives"] as? [String], [cardURL.path])
        XCTAssertEqual(Set(items(all).compactMap { $0["name"] as? String }), ["~/Documents/scene.mp4", external])

        let scoped = try await call("list_candidates", ["category": "files", "folder_path": cardURL.path])
        let item = try XCTUnwrap(items(scoped).first)
        XCTAssertEqual(items(scoped).count, 1)
        XCTAssertEqual(item["name"] as? String, external)
        XCTAssertEqual(paths(item).first?["you_can_tick"] as? Bool, false)
    }

    func testFinishedFileIndexIsAvailableToChatWhileAppScanIsStillRunning() async throws {
        try write("Movies/scene.mp4")
        let appScan = Model.ScanActivity()
        model.activeScans[.apps] = appScan
        await model.scanAll(home: home, roots: [], indexed: ["com.other.app"])

        let pending = try await call("list_candidates", ["category": "apps"])
        XCTAssertEqual(pending["status"] as? String, "scanning")
        XCTAssertNil(pending["button"])
        XCTAssertTrue(model.activeScans[.apps] === appScan)
        let ready = try await call("list_candidates", ["category": "files", "query": "scene", "media_type": "video"])
        XCTAssertEqual(ready["status"] as? String, "ready")
        XCTAssertEqual(items(ready).map { $0["name"] as? String }, ["~/Movies/scene.mp4"])
        XCTAssertEqual(asked, [.apps])
        XCTAssertTrue(model.selectedEntries.isEmpty)
    }

    func testScopedResultsAndInstantReturnToCombinedInventory() async throws {
        model.minimumBytes = 20_000
        let file = try write("Downloads/invoice.txt", size: 60)
        try write("Documents/invoice.txt", size: 60)
        try write("Documents/archive/main.mov", size: 40_000)
        XCTAssertEqual(model.category, .overview)
        await model.scanAll(home: home, roots: [], indexed: ["com.other.app"])
        for category in ChatTools.lists { XCTAssertTrue(model.isScanned(category)) }
        let original = Set(model.visible.map(\.id))
        XCTAssertGreaterThan(original.count, 1)
        XCTAssertFalse(original.contains(file))
        tools.hasUserRequest = false
        let idle = try await call("list_candidates", ["category": "folders"])
        XCTAssertNotNil(idle["error"])
        tools.hasUserRequest = true
        let reply = try await call("list_candidates", ["category": "files", "folder_path": "~/Downloads/", "query": "invoice"])
        XCTAssertEqual(items(reply).count, 1)
        XCTAssertEqual(model.visible.map(\.id), [file])
        model.addRowsToReview([file])
        let late = try write("Downloads/new.mov", size: 40_000)
        model.showOverview()
        XCTAssertEqual(Set(model.visible.map(\.id)), original)
        XCTAssertFalse(model.visible.contains { $0.id == late })
        XCTAssertEqual(model.selectedEntries.map(\.path), [file])
        XCTAssertTrue(asked.isEmpty)
    }

    func testMixedChatResultsReplaceEarlierFilterWithoutMarkingAnythingForRemoval() async throws {
        try write("Documents/archive/main.mov")
        try write("Movies/other.mov")
        await model.scanAll(home: home, roots: [], indexed: ["com.other.app"])
        let all = Set(model.visible.map(\.id))
        let folders = try await call("list_candidates", ["category": "folders"])
        let files = try await call("list_candidates", ["category": "files"])
        let folder = try XCTUnwrap(items(folders).first?["id"] as? String)
        let file = try XCTUnwrap(items(files).first?["id"] as? String)
        _ = try await call("show", ["item_ids": [folder, file]])
        XCTAssertEqual(Set(model.visible.map(\.category)), [.folders, .files])
        XCTAssertEqual(model.visible.count, 2)
        XCTAssertTrue(model.reviewEntries.isEmpty)
        XCTAssertEqual(model.visibleCheckState, .none)
        model.toggleVisibleChecks()
        XCTAssertEqual(model.visibleCheckState, .all)
        let outside = try XCTUnwrap(model.visible.first { $0.category == .folders }?.id)
        _ = try await call("show", ["item_id": file])
        model.toggleVisibleChecks()
        XCTAssertEqual(model.visibleCheckState, .none)
        XCTAssertEqual(model.selectedEntries.map(\.path), [outside])
        XCTAssertEqual(model.visible.count, 1)
        _ = try await call("show", ["item_ids": [String]()])
        XCTAssertTrue(model.visible.isEmpty)
        XCTAssertNotNil(model.resultIDs)
        model.showOverview()
        XCTAssertEqual(Set(model.visible.map(\.id)), all)
        XCTAssertEqual(model.visibleCheckState, .partial)
    }

    func testSmallRequestedFilesAppearForReviewAndOnlyTheCheckedFileMoves() async throws {
        model.minimumBytes = 100_000
        let first = try write("Documents/work/one.txt", size: 1_000)
        let second = try write("Documents/work/two.txt", size: 1_000)
        let anchor = try write("Documents/work/archive.bin", size: 180_000)
        _ = try write("Downloads/one.txt", size: 1_000)
        _ = try write("Library/Caches/one.txt", size: 1_000)
        await scan(.folders)
        XCTAssertEqual(model.all(.files).map(\.id), [anchor])
        let folders = try await call("list_candidates", ["category": "folders"])
        let folder = try XCTUnwrap(items(folders).first?["id"] as? String)
        let reply = try await call("list_candidates", ["category": "files", "folder_id": folder, "query": ".txt"])
        let rows = items(reply)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(model.category, .files)
        XCTAssertEqual(Set(model.visible.map(\.id)), [first, second])
        _ = try await call("show", ["item_ids": rows.compactMap { $0["id"] as? String }, "for_review": true])
        XCTAssertEqual(Set(model.pendingFiles.map(\.id)), [first, second])
        XCTAssertTrue(model.selectedEntries.isEmpty)
        model.category = .folders
        _ = try await call("select", ["ticked": true, "path_ids": rows.flatMap(paths).compactMap { $0["id"] as? String }])
        XCTAssertEqual(model.category, .files)
        XCTAssertTrue(model.selectedEntries.isEmpty)
        model.personSet(first, in: first, to: true)
        XCTAssertEqual(model.pendingFiles.map(\.id), [second])
        XCTAssertEqual(model.selectedEntries.map(\.path), [first])
        let destination = home.deletingLastPathComponent().appendingPathComponent("mock-trash-one.txt")
        XCTAssertTrue(model.trashSelected(expecting: [first], home: home.path) { url in
            XCTAssertEqual(url.path, first)
            try self.fm.moveItem(at: url, to: destination)
            return destination
        })
        XCTAssertTrue(fm.fileExists(atPath: second))
        XCTAssertTrue(fm.fileExists(atPath: anchor))
        XCTAssertTrue(fm.fileExists(atPath: destination.path))
        XCTAssertEqual(model.pendingFiles.map(\.id), [second])
        let next = try await call("list_candidates", ["category": "files", "query": "one.txt"])
        XCTAssertEqual(items(next).compactMap { $0["name"] as? String }, ["~/Downloads/one.txt"])
    }

    func testKoreanTopicFindsVideosUnderRomanizedFoldersBeforeHundredsOfSidecars() async throws {
        model.minimumBytes = 100_000
        for index in 0..<205 { try write("Documents/윤가놈/analysis/\(index).vtt", size: 80) }
        try write("Documents/윤가놈/analysis/captions.json", size: 120_000)
        let movie = try write("Projects/yunganom/edits/final.MOV", size: 800)
        let clip = try write("Projects/yunganom/Video/excerpt.mp4", size: 400)
        try write("Movies/unrelated.mp4", size: 200_000)
        await scan(.folders)
        let late = try write("Projects/yunganom/Video/new.mp4", size: 900)
        let topic = try await call("list_candidates", ["category": "files", "query": "윤가놈"])
        XCTAssertEqual(items(topic).prefix(2).compactMap { $0["file_kind"] as? String }, ["video", "video"])
        let videos = try await call("list_candidates", ["category": "files", "query": "윤가놈", "media_type": "video"])
        XCTAssertEqual(items(videos).count, 2)
        XCTAssertEqual(Set(model.visible.map(\.id)), [movie, clip])
        XCTAssertFalse(model.visible.contains { $0.id == late }, "Search uses the completed inventory until refresh")
        XCTAssertTrue(model.reviewEntries.isEmpty)
        await model.scan(home: home, destination: .folders, force: true)
        _ = try await call("list_candidates", ["category": "files", "query": "윤가놈", "media_type": "video"])
        XCTAssertEqual(Set(model.visible.map(\.id)), [movie, clip, late])
        let empty = try await call("list_candidates", ["category": "files", "query": "captions", "media_type": "video"])
        XCTAssertTrue(items(empty).isEmpty)
    }

    func testCanReviewFilesBeyondTheFirstSearchBatch() async throws {
        model.minimumBytes = 100_000
        for index in 0...202 { try write(String(format: "Downloads/mock-%03d.log", index), size: 1) }
        await scan(.folders)
        let first = try await call("list_candidates", ["category": "files", "query": "mock-", "offset": 150, "limit": 50])
        XCTAssertEqual(first["next_offset"] as? Int, 200)
        let last = try await call("list_candidates", ["category": "files", "query": "mock-", "offset": 200])
        XCTAssertEqual(items(last).count, 3)
        XCTAssertNil(last["next_offset"])
        XCTAssertTrue(model.visible.contains { $0.id.hasSuffix("mock-202.log") })
    }

    func testCachedFileListAppearsOnTheLeftAndReviewDoesNotChangeDuringConfirmation() async throws {
        let file = try write("Documents/clip.mov")
        await scan(.folders)
        let result = try await call("list_candidates", ["category": "files"])
        XCTAssertEqual(model.category, .folders)
        let row = try XCTUnwrap(items(result).first)
        let id = try XCTUnwrap(paths(row).first?["id"] as? String)
        model.category = .folders
        _ = try await call("select", ["ticked": true, "path_ids": [id]])
        XCTAssertEqual(model.focusedID, file)
        XCTAssertEqual(model.pendingFiles.map(\.id), [file])
        XCTAssertEqual(model.category, .files)
        model.isConfirming = true
        model.category = .folders
        _ = try await call("show", ["item_id": row["id"]!])
        _ = try await call("list_candidates", ["category": "files", "query": "clip"])
        XCTAssertEqual(model.category, .folders)
        XCTAssertTrue(model.selectedEntries.isEmpty)
    }

    func testClaudeListsVideoFilesForAKoreanTopicWhenEnabled() async throws {
        guard ProcessInfo.processInfo.environment["DUSTOFF_LIVE_FILE_CHAT"] == "1" else { throw XCTSkip("Opt-in Claude chat with fixture videos") }
        try write("Documents/윤가놈/notes.vtt")
        try write("Documents/윤가놈/notes.json")
        let video = try write("Projects/yunganom/Video/unedited.mp4", size: 800)
        let edit = try write("Projects/yunganom/projects/edit.mov", size: 600)
        await model.scanAll(home: home, roots: [], indexed: ["com.other.app"])
        let chat = Chat(model: model, home: home.path)
        defer { chat.reset() }
        await chat.start(firstMessage: "윤가놈 관련 영상들만 왼쪽에 보여줘.", chatModel: .sonnet)
        for _ in 0..<700 where chat.isReplying || chat.phase == .starting { try await Task.sleep(for: .milliseconds(200)) }
        XCTAssertEqual(chat.phase, .ready)
        XCTAssertEqual(Set(model.visible.map(\.id)), [video, edit], chat.messages.last?.text ?? "no response")
        XCTAssertTrue(model.reviewEntries.isEmpty)
    }

    func testClaudeShowsRequestedFileInReviewWhenEnabled() async throws {
        guard ProcessInfo.processInfo.environment["DUSTOFF_LIVE_FILE_CHAT"] == "1" else { throw XCTSkip("Opt-in Claude chat with fixture files") }
        model.minimumBytes = 100_000
        let file = try write("Documents/project/invoice-copy.pdf", size: 1_000)
        _ = try write("Documents/project/backup.bin", size: 180_000)
        await model.scanAll(home: home, roots: [], indexed: ["com.other.app"])
        let all = Set(model.visible.map(\.id))
        let chat = Chat(model: model, home: home.path)
        defer { chat.reset() }
        await chat.start(firstMessage: "~/Documents/project 폴더 안의 invoice-copy.pdf 파일 하나만 지우고 싶어요. 확인할 수 있도록 왼쪽에 띄워 주세요.", chatModel: .sonnet)
        for _ in 0..<700 where chat.isReplying || chat.phase == .starting { try await Task.sleep(for: .milliseconds(200)) }
        XCTAssertEqual(chat.phase, .ready)
        XCTAssertEqual(model.pendingFiles.map(\.id), [file], chat.messages.last?.text ?? "no response")
        XCTAssertEqual(model.visible.map(\.id), [file])
        XCTAssertEqual(model.category, .files)
        XCTAssertTrue(model.selectedEntries.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: file))
        model.showOverview()
        XCTAssertEqual(Set(model.visible.map(\.id)), all)
    }

    func testClaudeCleanupCommandsWhenEnabled() async throws {
        guard ProcessInfo.processInfo.environment["DUSTOFF_LIVE_FILE_CHAT"] == "1" else {
            throw XCTSkip("Opt-in Claude cleanup commands with fixture files")
        }
        try await checkCleanupCommands(with: .sonnet)
    }

    func testCodexCleanupCommandsWhenEnabled() async throws {
        guard ProcessInfo.processInfo.environment["DUSTOFF_LIVE_CODEX"] == "1" else {
            throw XCTSkip("Opt-in Codex cleanup commands with fixture files")
        }
        try await checkCleanupCommands(with: .luna)
    }

    private func checkCleanupCommands(with chatModel: ChatModel) async throws {
        let app = try makeApp("Sample Sketch", id: "com.example.samplesketch")
        let cache = try write("Library/Caches/com.example.samplesketch/cache.bin")
        let appData = try write("Library/Application Support/com.example.samplesketch/session.sqlite")
        let download = try write("Downloads/release-notes.pdf", size: 800)
        let installer = try write("Downloads/Sample Sketch.dmg")
        let outside = try write("Documents/release-notes.pdf", size: 800)
        await model.scanAll(home: home, roots: [home.appendingPathComponent("Applications")], indexed: ["com.other.app"])
        let cachedPath = URL(fileURLWithPath: cache).deletingLastPathComponent().path
        let chat = Chat(model: model, home: home.path)
        defer { chat.reset() }

        func reply(to command: String) async throws -> String {
            let previous = chat.messages.count
            if chat.phase == .idle { await chat.start(firstMessage: command, chatModel: chatModel) }
            else { chat.send(command) }
            let deadline = ContinuousClock.now + .seconds(75)
            while (chat.isReplying || chat.phase == .starting) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertEqual(chat.phase, .ready, command)
            XCTAssertFalse(chat.isReplying, command)
            let answer = try XCTUnwrap(chat.messages.dropFirst(previous).last { $0.role == .assistant }?.text, command + " · " + chat.messages.dropFirst(previous).map(\.text).joined(separator: " | "))
            XCTAssertFalse(answer.isEmpty, command)
            XCTAssertLessThanOrEqual(answer.split(whereSeparator: \.isNewline).count, 2, answer)
            XCTAssertLessThanOrEqual(answer.count, 160, answer)
            print("[Dustoff QA] \(chatModel.title) · \(command) → \(answer)")
            return answer
        }

        _ = try await reply(to: "다운로드 폴더 안의 파일만 왼쪽에 보여줘.")
        XCTAssertEqual(Set(model.visible.map(\.id)), [download, installer])
        XCTAssertTrue(model.reviewEntries.isEmpty)

        _ = try await reply(to: "그 폴더에서 release-notes.pdf만 지우고 싶으니 검토 목록에 올려줘.")
        XCTAssertEqual(model.visible.map(\.id), [download])
        XCTAssertEqual(model.pendingFiles.map(\.id), [download])
        XCTAssertTrue(model.selectedEntries.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: outside))

        let missing = try await reply(to: "missing-qa-file-982.pdf도 찾아서 왼쪽에 보여줘.")
        XCTAssertTrue(model.visible.isEmpty, missing)
        XCTAssertEqual(model.pendingFiles.map(\.id), [download])

        _ = try await reply(to: "이제 정리 후보 앱 중 Sample Sketch만 왼쪽에 보여줘.")
        XCTAssertEqual(model.visible.map(\.id), [app])
        XCTAssertTrue(model.selectedEntries.isEmpty)

        _ = try await reply(to: "Sample Sketch의 캐시만 체크해 줘. 앱 본체와 앱 데이터는 그대로 둬.")
        XCTAssertEqual(model.assistantPicks, [cachedPath])
        XCTAssertEqual(model.selectedEntries.map(\.path), [cachedPath])

        let summary = try await reply(to: "지금 체크된 경로하고 용량이 얼마인지 알려줘.")
        XCTAssertTrue(summary.contains("com.example.samplesketch"), summary)
        XCTAssertTrue(summary.contains(sizeText(model.selectedBytes)), summary)
        XCTAssertEqual(model.selectedEntries.map(\.path), [cachedPath])

        _ = try await reply(to: "방금 네가 체크한 Sample Sketch 캐시만 체크 해제해 줘.")
        XCTAssertTrue(model.assistantPicks.isEmpty)
        XCTAssertTrue(model.selectedEntries.isEmpty)
        XCTAssertEqual(model.pendingFiles.map(\.id), [download])
        XCTAssertNil(model.lastMove)
        for path in [app, cache, appData, download, installer, outside] {
            XCTAssertTrue(fm.fileExists(atPath: path))
        }
    }

    func testDescribesEachItemWithSizesDatesAndWhatCanBeTicked() async throws {
        let app = try makeApp("Tool", id: "com.example.tool")
        try write("Library/Caches/com.example.tool/blob")
        try write("Library/Application Support/com.example.tool/notes.sqlite")
        _ = try makeApp("Spare", id: "com.example.spare")
        await scan(.apps)

        let reply = try await call("list_candidates", ["category": "apps", "query": "tool"])
        XCTAssertEqual(items(reply).count, 1)

        let item = try XCTUnwrap(items(reply).first)
        XCTAssertEqual(item["name"] as? String, "Tool")
        XCTAssertNotNil(item["id"] as? String)
        XCTAssertEqual(item["size_bytes"] as? Int, Int(try XCTUnwrap(model.items.first { $0.id == app }).total))
        XCTAssertNotNil(item["size"] as? String)
        let listed = paths(item)
        XCTAssertEqual(listed.map { $0["path"] as? String },
                       ["~/Applications/Tool.app", "~/Library/Caches/com.example.tool", "~/Library/Application Support/com.example.tool"])
        XCTAssertEqual(listed.map { $0["you_can_tick"] as? Bool }, [true, true, false])
        XCTAssertEqual(listed.map { $0["ticked"] as? Bool }, [false, false, false])
        XCTAssertEqual(listed[2]["caution"] as? String, "앱 데이터일 수 있음")
        XCTAssertTrue(listed[0]["caution"] is NSNull)
        XCTAssertEqual(reply["threshold_days"] as? Int, 0)
        XCTAssertEqual(reply["remaining"] as? Int, 0)
        XCTAssertFalse(app.isEmpty)
    }

    func testTicksPlainPathsAndExplainsWhatItMayNotTick() async throws {
        let app = try makeApp("Tool", id: "com.example.tool")
        let cache = try write("Library/Caches/com.example.tool/blob").replacingOccurrences(of: "/blob", with: "")
        try write("Library/Application Support/com.example.tool/notes.sqlite")
        await scan(.apps)
        let listed = try await call("list_candidates", ["category": "apps"])
        let ids = paths(try XCTUnwrap(items(listed).first)).map { $0["id"] as? String ?? "" }

        let reply = try await call("select", ["path_ids": ids + ["p999"], "ticked": true])

        let results = try XCTUnwrap(reply["results"] as? [[String: Any]])
        XCTAssertEqual(results.map { $0["ticked"] as? Bool }, [true, true, nil, nil])
        XCTAssertNotNil(results[2]["refused"] as? String, "주의가 붙은 경로는 거절하고 이유를 알려 준다")
        XCTAssertNotNil(results[3]["refused"] as? String)
        XCTAssertEqual(model.selectedEntries.map(\.path), [app, cache])
        XCTAssertEqual(model.assistantPicks, [app, cache])

        let selection = try await call("get_selection")
        let chosen = try XCTUnwrap(selection["paths"] as? [[String: Any]])
        XCTAssertEqual(chosen.map { $0["path"] as? String }, ["~/Applications/Tool.app", "~/Library/Caches/com.example.tool"])
        XCTAssertEqual(chosen.map { $0["ticked_by"] as? String }, ["assistant", "assistant"])
        XCTAssertEqual(selection["size_bytes"] as? Int, Int(model.selectedBytes))

        model.personSet(cache, in: app, to: true)
        let after = try await call("get_selection")
        XCTAssertEqual((after["paths"] as? [[String: Any]])?.map { $0["ticked_by"] as? String }, ["assistant", "user"])
        let untick = try await call("select", ["path_ids": ids, "ticked": false])
        XCTAssertEqual((untick["results"] as? [[String: Any]])?.map { $0["ticked"] as? Bool }, [false, nil, nil],
                       "사람이 고른 경로는 AI가 풀지 못한다")
        XCTAssertEqual(model.selectedEntries.map(\.path), [cache])
    }

    func testShowBringsTheItemUpInTheApp() async throws {
        try write("Documents/archive/video.mov")
        await scan(.folders)
        let listed = try await call("list_candidates", ["category": "folders"])
        let item = try XCTUnwrap(items(listed).first)
        model.category = .apps

        let reply = try await call("show", ["item_id": try XCTUnwrap(item["id"] as? String)])

        XCTAssertEqual(reply["shown"] as? Bool, true)
        XCTAssertEqual(model.category, .folders)
        XCTAssertEqual(model.focusedID, home.path + "/Documents/archive")
        let missing = try await call("show", ["item_id": "i999"])
        XCTAssertNotNil(missing["error"])
    }

    func testSaysWhyAPlainFolderCannotBeTicked() async throws {
        try write("Projects/shop/node_modules/pkg/small.js", size: 2_048)
        try write("Projects/shop/node_modules/pkg/huge.bin", size: 65_536)
        // 프로젝트 자체는 방금 손댄 것으로 둔다. 그래야 오래된 node_modules만 따로 목록에 오른다.
        let readme = home.appendingPathComponent("Projects/shop/README.md")
        try Data("recent".utf8).write(to: readme)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 3_600)], ofItemAtPath: readme.path)
        await scan(.folders)

        let reply = try await call("list_candidates", ["category": "folders"])

        let item = try XCTUnwrap(items(reply).first { $0["name"] as? String == "~/Projects/shop/node_modules" })
        let path = try XCTUnwrap(paths(item).first)
        XCTAssertTrue(path["caution"] is NSNull)
        XCTAssertEqual(path["you_can_tick"] as? Bool, false, "큰 파일(주의 있음)이 안에 들어 있어 함께 옮겨진다")
        XCTAssertTrue((path["why_not"] as? String)?.contains("caution") == true, "\(path)")
        let plain = try await call("list_candidates", ["category": "files"])
        XCTAssertNil(paths(try XCTUnwrap(items(plain).first)).first?["why_not"], "주의가 붙은 경로는 그 주의가 곧 이유다")
    }

    func testLeavesTheScreenAloneWhileThePersonIsConfirming() async throws {
        try write("Documents/archive/video.mov")
        await scan(.folders)
        let listed = try await call("list_candidates", ["category": "folders"])
        let item = try XCTUnwrap(items(listed).first?["id"] as? String)
        model.isConfirming = true

        let shown = try await call("show", ["item_id": item])
        let other = try await call("list_candidates", ["category": "apps"])
        let same = try await call("list_candidates", ["category": "folders"])

        XCTAssertNotNil(shown["error"])
        XCTAssertNil(model.focusedID)
        XCTAssertNotNil(other["error"], "스캔하러 화면을 옮기지 않는다")
        XCTAssertEqual(model.category, .folders)
        XCTAssertTrue(asked.isEmpty)
        XCTAssertEqual(same["status"] as? String, "ready", "이미 스캔한 목록은 읽을 수 있다")
    }

    func testPagesThroughLongListsLargestFirstWithStableIds() async throws {
        try write("Movies/a.mov", size: 8_192)
        try write("Movies/b.mov", size: 32_768)
        try write("Movies/c.mov", size: 16_384)
        await scan(.files)

        let first = try await call("list_candidates", ["category": "files", "limit": 2])
        XCTAssertEqual(items(first).map { $0["name"] as? String }, ["~/Movies/b.mov", "~/Movies/c.mov"])
        XCTAssertEqual(first["total"] as? Int, 3)
        XCTAssertEqual(first["remaining"] as? Int, 1)
        let second = try await call("list_candidates", ["category": "files", "limit": 2, "offset": 2])
        XCTAssertEqual(items(second).map { $0["name"] as? String }, ["~/Movies/a.mov"])
        let again = try await call("list_candidates", ["category": "files", "limit": 2])
        XCTAssertEqual(items(again).map { $0["id"] as? String }, items(first).map { $0["id"] as? String })
        XCTAssertEqual(paths(items(again)[0]).map { $0["id"] as? String }, paths(items(first)[0]).map { $0["id"] as? String })
    }

    func testRejectsListsItDoesNotOfferAndShowsControlCharactersInNames() async throws {
        let bad = try await call("list_candidates", ["category": "usage"])
        XCTAssertNotNil(bad["error"])
        XCTAssertTrue(asked.isEmpty)

        try write("Documents/evil\u{202E}name/video.mov")
        await scan(.folders)
        let reply = try await call("list_candidates", ["category": "folders"])
        let name = try XCTUnwrap(items(reply).first?["name"] as? String)
        XCTAssertEqual(name, "~/Documents/evil⟨U+202E⟩name")
    }
}
