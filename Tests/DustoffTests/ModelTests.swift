import Foundation
import XCTest
@testable import Dustoff

/// 임시 폴더의 가짜 홈과 가짜 휴지통, 파일을 남기지 않는 설정 저장소만 쓴다.
@MainActor final class ModelTests: XCTestCase {
    private let fm = FileManager.default
    private var home: URL!
    private var bin: URL!
    private var prefs: UserDefaults!
    private let old = Date.now.addingTimeInterval(-240 * 86_400)

    override func setUp() async throws {
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        home = root.appendingPathComponent("home")
        bin = root.appendingPathComponent("trash")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        prefs = MemoryDefaults()
    }

    override func tearDown() async throws {
        try fm.removeItem(at: home.deletingLastPathComponent())
    }

    private func make(_ relative: String) throws -> String {
        let url = home.appendingPathComponent(relative)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url.appendingPathComponent("content"))
        return url.path
    }

    private func fakeTrash(_ url: URL) throws -> URL? {
        let destination = bin.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        try fm.moveItem(at: url, to: destination)
        return destination
    }

    /// 본체 200MB, 번들 ID가 일치하는 캐시 150MB, 이름만 일치해서 주의가 붙은 데이터 120MB.
    private func appItem() throws -> Item {
        let app = try make("Applications/Fake.app")
        try fm.createDirectory(atPath: app + "/Contents", withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.fake"], format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: app + "/Contents/Info.plist"))
        return Item(category: .apps, name: "Fake", lastDate: old, spotlightDate: old, bundleID: "com.example.fake", paths: [
            entry(app, 200_000_000),
            entry(try make("Library/Caches/com.example.fake"), 150_000_000),
            entry(try make("Library/Application Support/Fake"), 120_000_000, caution: "이름만 일치"),
        ])
    }

    private func folderItem(_ relative: String, bytes: Int64 = 300_000_000) throws -> Item {
        Item(category: .folders, name: "~/" + relative, lastDate: old,
             paths: [entry(try make(relative), bytes, caution: "원본일 수 있음")])
    }

    /// 스캔이 방금 이 경로를 본 것처럼 기록을 붙인다.
    private func entry(_ path: String, _ bytes: Int64, caution: String? = nil) -> PathEntry {
        let measured = AppInventory.measure(URL(fileURLWithPath: path), issue: { _ in })
        return PathEntry(path: path, bytes: bytes, fileID: FileID(path), modified: measured?.modified, caution: caution)
    }

    func testTrashMovesOnlyCheckedPathsAndForgetsTheApp() throws {
        let app = try appItem()
        let folder = try folderItem("Documents/old")
        let model = Model(defaults: prefs)
        model.items = [app, folder]
        model.toggle(app.id)
        XCTAssertEqual(model.selectedBytes, 350_000_000)

        model.trashSelected(home: home.path, mover: fakeTrash)

        XCTAssertEqual(model.items.map(\.id), [folder.id])
        XCTAssertFalse(fm.fileExists(atPath: app.paths[0].path))
        XCTAssertFalse(fm.fileExists(atPath: app.paths[1].path))
        XCTAssertTrue(fm.fileExists(atPath: app.paths[2].path), "주의가 붙어 고르지 않은 경로는 남아야 한다")
        XCTAssertTrue(fm.fileExists(atPath: folder.id))
        XCTAssertEqual(model.lastMove?.moved.map(\.original), [app.paths[0].path, app.paths[1].path])
        XCTAssertEqual(model.lastMove?.bytes, 350_000_000)
        XCTAssertEqual(model.selectedBytes, 0)
    }

    func testTrashingOnlyRelatedFilesKeepsTheAppListedWithoutThem() throws {
        let app = try appItem()
        let model = Model(defaults: prefs)
        model.items = [app]
        model.items[0].paths[1].included = true

        model.trashSelected(home: home.path, mover: fakeTrash)

        XCTAssertEqual(model.items.map(\.id), [app.id])
        XCTAssertEqual(model.items[0].paths.map(\.path), [app.paths[0].path, app.paths[2].path])
        XCTAssertEqual(model.items[0].total, 320_000_000)
        XCTAssertTrue(fm.fileExists(atPath: app.paths[0].path))
    }

    func testAFailedMoveStaysListedAndIsReported() throws {
        let app = try appItem()
        let cache = app.paths[1].path
        let model = Model(defaults: prefs)
        model.items = [app]
        model.items[0].paths[1].included = true
        struct Denied: LocalizedError { var errorDescription: String? { "denied" } }

        model.trashSelected(home: home.path, mover: { _ in throw Denied() })

        XCTAssertEqual(model.items[0].paths.map(\.path), app.paths.map(\.path))
        XCTAssertEqual(model.lastMove?.failed, [Trash.Failure(path: cache, reason: .failed("denied"))])
        XCTAssertEqual(model.selectedBytes, 0, "실패한 경로를 다시 누르는 실수를 막으려고 선택을 비운다")
    }

    func testUndoPutsFilesBackWithoutStartingAnInvestigation() throws {
        let app = try appItem()
        let cache = app.paths[1].path
        let model = Model(defaults: prefs)
        model.items = [app]
        model.items[0].paths[1].included = true
        model.trashSelected(home: home.path, mover: fakeTrash)
        XCTAssertFalse(fm.fileExists(atPath: cache))

        model.undoLastMove()

        XCTAssertTrue(fm.fileExists(atPath: cache + "/content"))
        XCTAssertNil(model.lastMove)
        XCTAssertFalse(model.isScanning)
    }

    func testAFolderWithoutAMatchingScanRecordIsNeverMoved() throws {
        let folder = try folderItem("Documents/old")
        let model = Model(defaults: prefs)
        model.items = [folder]
        model.items[0].paths[0].included = true

        model.trashSelected(home: home.path, mover: fakeTrash)

        XCTAssertEqual(model.lastMove?.failed, [Trash.Failure(path: folder.id, reason: .changed)],
                       "크기와 날짜가 스캔 기록(여기서는 지어낸 300MB)과 다르면 옮기지 않는다")
        XCTAssertTrue(fm.fileExists(atPath: folder.id + "/content"))
    }

    func testAFileInsideASelectedFolderIsCountedOnce() throws {
        let folder = try folderItem("Documents/old", bytes: 900_000_000)
        let file = Item(category: .files, name: "~/Documents/old/video.mov", lastDate: old,
                        paths: [PathEntry(path: folder.id + "/video.mov", bytes: 700_000_000, caution: "원본일 수 있음")])
        let other = Item(category: .files, name: "~/Documents/older.zip", lastDate: old,
                         paths: [PathEntry(path: home.path + "/Documents/older.zip", bytes: 200_000_000, caution: "원본일 수 있음")])
        let model = Model(defaults: prefs)
        model.items = [folder, file, other]
        for index in model.items.indices { model.items[index].paths[0].included = true }

        XCTAssertEqual(model.selectedEntries.map(\.path), [folder.id, other.id])
        XCTAssertEqual(model.selectedBytes, 1_100_000_000)
    }

    func testBigFilesAreListedAndSelectableWhateverTheirAge() throws {
        let recent = Item(category: .files, name: "~/Movies/today.mov", lastDate: .now,
                          paths: [PathEntry(path: home.path + "/Movies/today.mov", bytes: 500_000_000, caution: "원본일 수 있음")])
        let model = Model(defaults: prefs)
        model.items = [recent]

        XCTAssertEqual(model.listed(.files).map(\.id), [recent.id])
        XCTAssertTrue(model.canSelect(recent))
    }

    func testKeptItemsLeaveTheReviewListAndStayKeptNextTime() throws {
        let app = try appItem()
        let model = Model(defaults: prefs)
        model.items = [app]
        model.toggle(app.id)
        XCTAssertEqual(model.listed(.apps).count, 1)

        model.keep(app.id)

        XCTAssertTrue(model.listed(.apps).isEmpty)
        XCTAssertEqual(model.selectedBytes, 0)
        XCTAssertFalse(model.canSelect(model.items[0]))
        model.toggle(app.id)
        XCTAssertEqual(model.items[0].selection, .none)

        let next = Model(defaults: prefs)
        XCTAssertEqual(next.kept, ["app:com.example.fake": "Fake"])
        var relocated = app
        relocated.paths[0] = entry(try make("Applications/Elsewhere/Fake.app"), 200_000_000)
        next.items = [relocated]
        XCTAssertTrue(next.listed(.apps).isEmpty, "앱은 번들 ID로 기억하므로 자리를 옮겨도 보관 상태다")
    }

    func testKeepingAPathAlsoProtectsWhatContainsItAndWhatIsInsideIt() throws {
        let outer = try folderItem("Archive")
        let inner = try folderItem("Archive/old")
        let video = Item(category: .files, name: "~/Archive/old/video.mov", lastDate: old,
                         paths: [PathEntry(path: inner.id + "/video.mov", bytes: 700_000_000, caution: "원본일 수 있음")])
        let lookalike = try folderItem("Archive-2")
        let model = Model(defaults: prefs)
        model.items = [outer, inner, video, lookalike]
        for index in model.items.indices { model.items[index].paths[0].included = true }

        model.keep(inner.id)

        XCTAssertEqual(model.kept, [inner.id: "~/Archive/old"])
        XCTAssertEqual(model.listed(.folders).map(\.id), [lookalike.id], "보관한 폴더를 통째로 데려갈 상위 폴더도 막는다")
        XCTAssertTrue(model.listed(.files).isEmpty, "보관한 폴더 안의 파일도 막는다")
        XCTAssertEqual(model.selectedEntries.map(\.path), [lookalike.id])
    }

    func testAnExampleModelNeverMovesAnything() throws {
        let folder = try folderItem("Documents/old")
        let model = Model(defaults: prefs)
        model.isExample = true
        model.items = [folder]
        model.items[0].paths[0].included = true

        model.trashSelected(home: home.path, mover: fakeTrash)

        XCTAssertTrue(fm.fileExists(atPath: folder.id + "/content"))
        XCTAssertNil(model.lastMove)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: bin.path), [])
    }

    // MARK: AI가 대신 체크할 때의 규칙

    func testTheAssistantMayTickOnlyPlainPathsOfItemsThePersonCouldTick() throws {
        let app = try appItem()
        let folder = try folderItem("Documents/old")
        var recent = try appItem()
        recent = Item(category: .apps, name: "Recent", lastDate: .now, spotlightDate: .now, bundleID: "com.example.recent",
                      paths: [entry(try make("Applications/Recent.app"), 200_000_000)])
        let model = Model(defaults: prefs)
        model.items = [app, folder, recent]

        XCTAssertNil(model.assistantSelect(app.paths[1].path, true))
        XCTAssertTrue(model.items[0].paths[1].included)
        XCTAssertEqual(model.assistantPicks, [app.paths[1].path])

        XCTAssertEqual(model.assistantSelect(app.paths[2].path, true), .caution("이름만 일치"),
                       "주의가 붙은 경로는 사람이 상세에서 직접 골라야 한다")
        XCTAssertEqual(model.assistantSelect(folder.id, true), .caution("원본일 수 있음"))
        XCTAssertEqual(model.assistantSelect(recent.id, true), .blocked, "기준 기간 안에 쓴 앱은 사람도 고를 수 없다")
        XCTAssertEqual(model.assistantSelect("/nowhere", true), .unknown)
        XCTAssertFalse(model.items[0].paths[2].included)
        XCTAssertFalse(model.items[1].paths[0].included)
        XCTAssertEqual(model.selectedEntries.map(\.path), [app.paths[1].path])
    }

    func testTheAssistantCannotTickAFolderThatWouldCarryACautionedFileWithIt() throws {
        let modules = Item(category: .folders, name: "~/Projects/shop/node_modules", lastDate: old,
                           paths: [entry(try make("Projects/shop/node_modules"), 900_000_000)], regenerable: true)
        let binary = Item(category: .files, name: "~/Projects/shop/node_modules/big.node", lastDate: old,
                          paths: [PathEntry(path: modules.id + "/big.node", bytes: 300_000_000, caution: "원본일 수 있음")])
        let other = Item(category: .folders, name: "~/Projects/blog/node_modules", lastDate: old,
                         paths: [entry(try make("Projects/blog/node_modules"), 400_000_000)], regenerable: true)
        let model = Model(defaults: prefs)
        model.items = [modules, binary, other]

        XCTAssertEqual(model.assistantSelect(modules.id, true), .carriesCaution)
        XCTAssertNil(model.assistantSelect(other.id, true))
        XCTAssertEqual(model.selectedEntries.map(\.path), [other.id])
    }

    func testTheAssistantCanUntickOnlyWhatItTicked() throws {
        let app = try appItem()
        let model = Model(defaults: prefs)
        model.items = [app]
        model.items[0].paths[0].included = true
        XCTAssertNil(model.assistantSelect(app.paths[1].path, true))

        XCTAssertEqual(model.assistantSelect(app.paths[0].path, false), .notYours, "사람이 고른 것은 AI가 풀 수 없다")
        XCTAssertTrue(model.items[0].paths[0].included)
        XCTAssertNil(model.assistantSelect(app.paths[1].path, false))
        XCTAssertFalse(model.items[0].paths[1].included)
        XCTAssertTrue(model.assistantPicks.isEmpty)
    }

    func testAPathThePersonTouchesIsNoLongerMarkedAsTheAssistantsPick() throws {
        let app = try appItem()
        let model = Model(defaults: prefs)
        model.items = [app]
        XCTAssertNil(model.assistantSelect(app.paths[0].path, true))
        XCTAssertNil(model.assistantSelect(app.paths[1].path, true))

        model.personSet(app.paths[1].path, in: app.id, to: false)
        XCTAssertEqual(model.assistantPicks, [app.paths[0].path])
        model.toggle(app.id)
        XCTAssertTrue(model.assistantPicks.isEmpty, "행 체크박스를 사람이 누르면 그 항목은 사람이 고른 것이 된다")
    }

    func testTheAssistantCannotChangeTheSelectionWhileThePersonIsConfirming() throws {
        let app = try appItem()
        let model = Model(defaults: prefs)
        model.items = [app]
        model.isConfirming = true

        XCTAssertEqual(model.assistantSelect(app.paths[1].path, true), .confirming)
        XCTAssertEqual(model.selectedBytes, 0)
    }

    func testOnlyTheListThePersonConfirmedIsMoved() throws {
        let app = try appItem()
        let model = Model(defaults: prefs)
        model.items = [app]
        model.items[0].paths[1].included = true
        let confirmed = Set(model.selectedEntries.map(\.path))
        model.items[0].paths[0].included = true

        XCTAssertFalse(model.trashSelected(expecting: confirmed, home: home.path, mover: fakeTrash),
                       "확인 창을 연 뒤 선택이 달라졌으면 옮기지 않고 다시 확인받는다")
        XCTAssertTrue(fm.fileExists(atPath: app.paths[0].path))
        XCTAssertTrue(fm.fileExists(atPath: app.paths[1].path))
        XCTAssertNil(model.lastMove)

        XCTAssertTrue(model.trashSelected(expecting: Set(model.selectedEntries.map(\.path)), home: home.path, mover: fakeTrash))
        XCTAssertFalse(fm.fileExists(atPath: app.paths[1].path))
    }

    func testControlCharactersInNamesAreShownNotObeyed() {
        let shown = visible("report\u{202E}fdp.exe\nsecond line\u{0007}")
        XCTAssertEqual(shown, "report⟨U+202E⟩fdp.exe⟨U+000A⟩second line⟨U+0007⟩")
        XCTAssertEqual(visible("평범한 이름 (1).mov"), "평범한 이름 (1).mov")
    }

    func testExplicitlyCheckingASingleVisiblePathSelectsIt() throws {
        let app = try appItem()
        let folder = try folderItem("Documents/old")
        let model = Model(defaults: prefs)
        model.items = [app, folder]

        model.toggle(app.id)
        XCTAssertNil(model.focusedID, "행 체크로 담기는 항목은 그냥 담긴다")

        model.toggle(folder.id)
        XCTAssertEqual(model.items[1].selection, .all)
        model.toggle(folder.id)
        XCTAssertEqual(model.items[1].selection, .none)
        XCTAssertTrue(model.reviewEntries.contains { $0.path == folder.id })
    }

    func testBulkReviewStaysOrderedAndObeysTheVisibleScopeAndConfirmation() throws {
        let first = try folderItem("Projects/one")
        let second = try folderItem("Projects/two")
        let kept = try folderItem("Documents/keep")
        let app = try appItem()
        let model = Model(defaults: prefs)
        model.items = [second, first, kept, app]
        model.keep(kept.id)
        model.category = .folders
        model.addRowsToReview(Set(model.items.map(\.id)))
        let folders: Set<String> = [first.id, second.id]
        XCTAssertEqual(Set(model.selectedEntries.map(\.path)), folders)
        let order = model.reviewEntries.map(\.path)
        model.setReviewChecks(folders, to: false)
        XCTAssertTrue(model.selectedEntries.isEmpty)
        XCTAssertEqual(model.reviewEntries.map(\.path), order)
        model.setReviewChecks([first.id], to: true)
        model.setReviewChecks(folders, to: true)
        XCTAssertEqual(model.selectedBytes, 600_000_000)
        model.category = .apps
        model.addRowsToReview([app.id])
        XCTAssertEqual(model.reviewEntries.count, 5)
        XCTAssertFalse(model.reviewEntries.first { $0.path == app.paths[2].path }!.included)
        let confirmed = Set(model.selectedEntries.map(\.path))
        model.isConfirming = true
        model.setReviewChecks(confirmed, to: false)
        model.dismissReviewPath(first.id)
        XCTAssertEqual(Set(model.selectedEntries.map(\.path)), confirmed)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: bin.path), [])
    }

    func testAnItemWithOnlyCautionedPathsCountsAsFullySelectedOnceTicked() throws {
        var folder = try folderItem("Documents/old")
        XCTAssertEqual(folder.selection, .none)
        folder.toggleSelection()
        XCTAssertEqual(folder.selection, .none, "주의가 붙은 경로는 행 체크로 담기지 않는다")

        folder.paths[0].included = true
        XCTAssertEqual(folder.selection, .all)
        folder.toggleSelection()
        XCTAssertEqual(folder.selection, .none)
    }

    func testReviewOrderRefreshesWhenTheNumberOfPathsStaysTheSame() throws {
        let first = try folderItem("Documents/clip-2")
        let second = try folderItem("Documents/clip-10")
        let replacement = try folderItem("Documents/clip-1")
        let model = Model(defaults: prefs)
        model.items = [second, first, replacement]
        model.addRowsToReview([second.id, first.id])
        XCTAssertEqual(model.reviewEntries.map(\.path), [first.id, second.id])

        model.dismissReviewPath(first.id)
        model.addRowsToReview([replacement.id])
        XCTAssertEqual(model.reviewEntries.map(\.path), [replacement.id, second.id])
        model.setReviewChecks([second.id], to: false)
        XCTAssertEqual(model.reviewEntries.map(\.included), [true, false])
        XCTAssertEqual(model.selectedEntries.map(\.path), [replacement.id])
    }

    func testUnkeepBringsTheItemBackForReview() throws {
        let app = try appItem()
        let model = Model(defaults: prefs)
        model.items = [app]
        model.keep(app.id)

        model.unkeep(app.keepKey)

        XCTAssertEqual(model.listed(.apps).map(\.id), [app.id])
        XCTAssertTrue(Model(defaults: prefs).kept.isEmpty)
    }

    func testChangeIsMeasuredAgainstTheLastScanFromAnEarlierDay() throws {
        let day1 = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12)))
        let day2 = day1.addingTimeInterval(86_400 * 3)
        func scan(_ sizes: [String: Int64], at date: Date) -> Snapshots.Baseline? {
            Snapshots.rotate("apps", sizes: sizes, now: date, defaults: prefs)
        }

        XCTAssertNil(scan(["a": 100], at: day1), "처음 스캔은 비교할 기준이 없다")
        XCTAssertNil(scan(["a": 150], at: day1.addingTimeInterval(3_600)), "같은 날 다시 스캔해도 기준은 생기지 않는다")
        let first = try XCTUnwrap(scan(["a": 180, "b": 50], at: day2))
        XCTAssertEqual(first.sizes, ["a": 150])
        XCTAssertEqual(first.date, day1.addingTimeInterval(3_600))
        let again = try XCTUnwrap(scan(["a": 200], at: day2.addingTimeInterval(60)))
        XCTAssertEqual(again.sizes, ["a": 150], "같은 날 여러 번 스캔해도 기준은 이전 날짜의 스캔 그대로다")
        XCTAssertNil(Snapshots.rotate("files", sizes: ["a": 1], now: day2, defaults: prefs), "범주마다 따로 기록한다")
    }

    func testItemsShowGrowthAndNewcomersSinceTheBaseline() throws {
        let app = try appItem()
        let model = Model(defaults: prefs)
        let day1 = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12)))
        model.items = [app]
        model.recordSnapshot(of: .apps, now: day1)
        XCTAssertNil(model.items[0].change)

        var grown = app
        grown.paths[1] = PathEntry(path: app.paths[1].path, bytes: 400_000_000)
        let newcomer = try folderItem("Documents/unrelated")
        let fresh = Item(category: .apps, name: "Fresh", lastDate: old,
                         paths: [PathEntry(path: home.path + "/Applications/Fresh.app", bytes: 300_000_000)])
        model.items = [grown, fresh, newcomer]
        model.recordSnapshot(of: .apps, now: day1.addingTimeInterval(86_400 * 2))

        XCTAssertEqual(model.items[0].change, .bytes(250_000_000))
        XCTAssertEqual(model.items[1].change, .new)
        XCTAssertNil(model.items[2].change, "다른 범주의 항목은 건드리지 않는다")
        XCTAssertEqual(model.baselineDate(.apps), day1)
    }
}
