import Foundation
import XCTest
@testable import Dustoff

/// 임시 폴더의 가짜 홈을 실제 스캔 코드로 훑고, 그 결과로 가짜 휴지통까지 옮겨 본다.
@MainActor final class ModelScanTests: XCTestCase {
    private let fm = FileManager.default
    private var home: URL!
    private var bin: URL!
    private var prefs: UserDefaults!
    private let old = Date(timeIntervalSinceNow: -200 * 86_400)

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

    @discardableResult private func write(_ relative: String, size: Int = 8_192, date: Date? = nil) throws -> String {
        let file = home.appendingPathComponent(relative)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 4, count: size).write(to: file)
        try fm.setAttributes([.modificationDate: date ?? old], ofItemAtPath: file.path)
        return file.path
    }

    @discardableResult private func makeApp(_ relative: String, id: String) throws -> String {
        let app = home.appendingPathComponent("Applications/" + relative)
        try fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        try Data(repeating: 1, count: 8_192).write(to: app.appendingPathComponent("Contents/binary"))
        return app.path
    }

    private func fakeTrash(_ url: URL) throws -> URL? {
        let destination = bin.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        try fm.moveItem(at: url, to: destination)
        return destination
    }

    /// 기준을 4KB로 낮춘 모델. 앱은 가짜 홈의 Applications에서만 찾는다.
    private func model(_ category: Dustoff.Category) -> Model {
        let model = Model(defaults: prefs)
        model.minimumBytes = 4_096
        model.category = category
        // 방금 만든 가짜 앱은 macOS가 "방금 사용"으로 알려줄 수 있다. 앱 테스트에서는 기준을 0일로 둔다.
        if category == .apps { model.thresholdDays = 0 }
        return model
    }

    private func scan(_ model: Model, indexed: Set<String> = ["com.other.app"]) async {
        await model.scan(home: home, roots: [home.appendingPathComponent("Applications")], indexed: indexed)
    }

    func testOneWalkFillsFoldersAndBigFilesAndOtherListsSurviveIt() async throws {
        try write("Documents/archive/video.mov")
        try write("Movies/today.mov", date: .now)
        try makeApp("Tool.app", id: "com.example.tool")
        let model = model(.folders)
        let foldersKey = model.scanKey
        model.category = .files
        XCTAssertEqual(model.scanKey, foldersKey, "폴더와 큰 파일은 같은 훑기라서 다시 스캔하지 않는다")

        await scan(model)
        XCTAssertEqual(model.all(.folders).map(\.name), ["~/Documents/archive"])
        XCTAssertEqual(Set(model.all(.files).map(\.name)), ["~/Documents/archive/video.mov", "~/Movies/today.mov"])
        XCTAssertFalse(model.isScanning)

        model.category = .apps
        XCTAssertNotEqual(model.scanKey, foldersKey)
        await scan(model)
        XCTAssertEqual(model.all(.apps).map(\.name), ["Tool"])
        XCTAssertEqual(model.all(.apps).first?.bundleID, "com.example.tool")
        XCTAssertEqual(model.all(.folders).count, 1, "다른 범주를 스캔해도 이미 찾은 목록은 남는다")
    }

    func testExternalScanListsSmallFilesAndRestrictsMovesToTheSelectedVolume() async throws {
        let path = try write("CARD/DCIM/short.mp4", size: 40)
        let outside = try write("Documents/outside.mp4")
        let card = try XCTUnwrap(StorageVolume(url: home.appendingPathComponent("CARD")))
        let model = Model(defaults: prefs, volume: card)
        await model.scanAll(home: home, roots: [], indexed: [])

        XCTAssertEqual(model.inventoryRows(.files).map(\.id), [path])
        XCTAssertNotNil(model.assistantRefusal(for: path))
        XCTAssertEqual(Trash.refusal(outside, home: home.path, volume: card), .notAllowed)
        XCTAssertEqual(Trash.refusal(card.url.path, home: home.path, volume: card), .notAllowed)
        XCTAssertNil(Trash.refusal(path, home: home.path, volume: card))
        model.toggle(path)
        XCTAssertTrue(model.trashSelected(expecting: [path], mover: fakeTrash))
        XCTAssertEqual(model.lastMove?.moved.map(\.original), [path])
        XCTAssertTrue(fm.fileExists(atPath: outside))
        model.undoLastMove()
        XCTAssertTrue(fm.fileExists(atPath: path))

        let original = home.appendingPathComponent("retired-card")
        try fm.moveItem(at: card.url, to: original)
        try write("CARD/DCIM/short.mp4", size: 40)
        XCTAssertEqual(Trash.refusal(path, home: home.path, volume: card), .volumeUnavailable)
    }

    func testNativeTrashRoundTripOnExternalTestImageWhenEnabled() async throws {
        guard let root = ProcessInfo.processInfo.environment["DUSTOFF_TEST_IMAGE"] else {
            throw XCTSkip("Requires a disposable mounted disk image")
        }
        let url = URL(fileURLWithPath: root, isDirectory: true)
        let card = try XCTUnwrap(StorageVolume(url: url))
        if url.deletingLastPathComponent().path == "/Volumes" {
            XCTAssertTrue(StorageVolume.mounted().contains(card))
        }
        let file = card.url.appendingPathComponent(UUID().uuidString + ".mp4")
        let contents = Data([1, 2, 3, 4])
        try contents.write(to: file)
        let model = Model(defaults: prefs, volume: card)
        await model.scanAll()
        XCTAssertTrue(model.inventoryRows(.files).contains { $0.id == file.path })
        model.toggle(file.path)
        XCTAssertTrue(model.trashSelected(expecting: [file.path]))
        XCTAssertEqual(model.lastMove?.moved.map(\.original), [file.path], String(describing: model.lastMove?.failed))
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        model.undoLastMove()
        XCTAssertEqual(try Data(contentsOf: file), contents)
    }

    func testProgressIsClearedWhenAScanEnds() async throws {
        try write("Documents/archive/video.mov")
        try makeApp("Tool.app", id: "com.example.tool")
        for category in [Dustoff.Category.folders, .apps, .usage, .leftovers] {
            let model = model(category)
            await scan(model)
            XCTAssertNil(model.progress, "\(category)")
            XCTAssertFalse(model.isScanning)
        }
    }

    func testAFinishedScanIsNotRepeatedUntilRescanIsAsked() async throws {
        try write("Documents/archive/video.mov")
        let model = model(.folders)
        await scan(model)
        try write("Documents/second/video.mov")

        await scan(model)
        XCTAssertEqual(model.all(.folders).count, 1, "같은 조건이면 끝난 스캔을 다시 하지 않는다")

        model.refresh += 1
        await scan(model)
        XCTAssertEqual(Set(model.all(.folders).map(\.name)), ["~/Documents/archive", "~/Documents/second"])
    }

    func testTrashMovesAScannedFolderAndASeparateBigFile() async throws {
        let video = try write("Documents/archive/video.mov")
        let recent = try write("Movies/today.mov", date: .now)
        let model = model(.folders)
        await scan(model)
        let folder = try XCTUnwrap(model.all(.folders).first)
        for id in [folder.id, recent] {
            let index = try XCTUnwrap(model.index(of: id))
            model.items[index].paths[0].included = true
        }

        model.trashSelected(home: home.path, mover: fakeTrash)

        XCTAssertEqual(model.lastMove?.failed, [])
        XCTAssertEqual(Set(model.lastMove?.moved.map(\.original) ?? []), [folder.id, recent])
        XCTAssertFalse(fm.fileExists(atPath: video))
        XCTAssertTrue(model.items.isEmpty, "옮긴 폴더 안에 있던 큰 파일 행도 함께 사라진다")
    }

    func testTrashLeavesAFolderThatGotNewFilesAfterTheScan() async throws {
        try write("Documents/archive/video.mov")
        let model = model(.folders)
        await scan(model)
        let folder = try XCTUnwrap(model.all(.folders).first)
        model.items[try XCTUnwrap(model.index(of: folder.id))].paths[0].included = true
        let fresh = try write("Documents/archive/just-saved.txt", date: .now)

        model.trashSelected(home: home.path, mover: fakeTrash)

        XCTAssertEqual(model.lastMove?.failed, [Trash.Failure(path: folder.id, reason: .changed)])
        XCTAssertTrue(fm.fileExists(atPath: fresh))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: bin.path), [])
    }

    func testTrashLeavesABigFileThatWasRewrittenAfterTheScan() async throws {
        let video = try write("Movies/old.mov")
        let model = model(.files)
        await scan(model)
        model.items[try XCTUnwrap(model.index(of: video))].paths[0].included = true
        try Data(repeating: 5, count: 8_192).write(to: URL(fileURLWithPath: video))

        model.trashSelected(home: home.path, mover: fakeTrash)

        XCTAssertEqual(model.lastMove?.failed, [Trash.Failure(path: video, reason: .changed)])
        XCTAssertTrue(fm.fileExists(atPath: video))
    }

    func testTrashLeavesAnAppWhoseIdentifierChangedAfterTheScan() async throws {
        let app = try makeApp("Tool.app", id: "com.example.tool")
        let cache = try write("Library/Caches/com.example.tool/blob").replacingOccurrences(of: "/blob", with: "")
        let model = model(.apps)
        await scan(model)
        model.toggle(app)
        XCTAssertEqual(model.selectedEntries.map(\.path), [app, cache])
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.other"], format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: app + "/Contents/Info.plist"))

        model.trashSelected(home: home.path, mover: fakeTrash)

        XCTAssertEqual(model.lastMove?.failed, [
            Trash.Failure(path: app, reason: .changed), Trash.Failure(path: cache, reason: .appNotMoved),
        ])
        XCTAssertTrue(fm.fileExists(atPath: cache))
    }

    func testTrashMovesAScannedAppWithItsCache() async throws {
        let app = try makeApp("Tool.app", id: "com.example.tool")
        let cache = try write("Library/Caches/com.example.tool/blob").replacingOccurrences(of: "/blob", with: "")
        let data = try write("Library/Application Support/com.example.tool/notes.sqlite")
        let model = model(.apps)
        await scan(model)
        model.toggle(app)

        model.trashSelected(home: home.path, mover: fakeTrash)

        XCTAssertEqual(model.lastMove?.failed, [])
        XCTAssertEqual(model.lastMove?.moved.map(\.original), [app, cache])
        XCTAssertTrue(fm.fileExists(atPath: data), "앱 데이터는 직접 고르지 않으면 남는다")
        XCTAssertTrue(model.all(.apps).isEmpty)
    }

    func testTrashLeavesAnAppsFilesThatChangedAfterTheScan() async throws {
        let app = try makeApp("Tool.app", id: "com.example.tool")
        let blob = try write("Library/Caches/com.example.tool/blob")
        let cache = blob.replacingOccurrences(of: "/blob", with: "")
        let model = model(.apps)
        await scan(model)
        model.toggle(app)
        try Data(repeating: 9, count: 8_192).write(to: URL(fileURLWithPath: blob))

        model.trashSelected(home: home.path, mover: fakeTrash)

        XCTAssertEqual(model.lastMove?.moved.map(\.original), [app])
        XCTAssertEqual(model.lastMove?.failed, [Trash.Failure(path: cache, reason: .changed)],
                       "스캔한 뒤에 바뀐 캐시는 그 사이 앱이 쓰였다는 뜻일 수 있다")
        XCTAssertTrue(fm.fileExists(atPath: blob))
    }

    func testKnowsWhichListsHaveAFinishedScan() async throws {
        try write("Documents/archive/video.mov")
        let model = model(.folders)
        XCTAssertFalse(model.isScanned(.folders))

        await scan(model)

        XCTAssertTrue(model.isScanned(.folders))
        XCTAssertTrue(model.isScanned(.files), "폴더와 큰 파일은 같은 스캔으로 채워진다")
        XCTAssertFalse(model.isScanned(.apps))
        model.refresh += 1
        XCTAssertFalse(model.isScanned(.folders), "다시 스캔을 요청하면 지난 결과는 끝난 것으로 치지 않는다")
    }

    func testAppsSharingAnIdentifierDoNotPreselectTheFilesTheyShare() async throws {
        let first = try makeApp("Tool.app", id: "com.example.tool")
        try makeApp("Copies/Tool 2.app", id: "com.example.tool")
        let cache = try write("Library/Caches/com.example.tool/blob").replacingOccurrences(of: "/blob", with: "")
        let model = model(.apps)
        await scan(model)

        XCTAssertEqual(model.all(.apps).count, 2)
        for item in model.all(.apps) {
            XCTAssertNotNil(item.paths.first { $0.path == cache }?.caution, item.name)
        }
        model.toggle(first)
        XCTAssertEqual(model.selectedEntries.map(\.path), [first], "같은 앱의 다른 설치본이 쓰는 파일은 행 체크로 담기지 않는다")
    }

    func testLeftoversListOnlyOldFilesNoKnownAppClaims() async throws {
        try makeApp("Tool.app", id: "com.example.tool")
        try write("Library/Caches/com.gone.editor/blob")
        try write("Library/Caches/com.fresh.cli/blob", date: .now)
        try write("Library/Caches/com.example.helper/blob")
        try write("Library/Caches/com.indexed.elsewhere/blob")
        let model = model(.leftovers)
        await scan(model, indexed: ["com.indexed.elsewhere"])

        XCTAssertEqual(Set(model.all(.leftovers).map(\.name)), ["com.gone.editor", "com.fresh.cli"])
        XCTAssertEqual(model.listed(.leftovers).map(\.name), ["com.gone.editor"], "최근에 바뀐 것은 누가 쓰고 있을 수 있다")
        XCTAssertFalse(model.leftoversUnavailable)
    }

    func testLeftoversAreNotJudgedWhenTheAppIndexIsUnavailable() async throws {
        try write("Library/Caches/com.gone.editor/blob")
        let model = model(.leftovers)
        await scan(model, indexed: [])

        XCTAssertTrue(model.all(.leftovers).isEmpty)
        XCTAssertTrue(model.leftoversUnavailable)
    }

    func testTrashLeavesALeftoverThatChangedAfterTheScan() async throws {
        let blob = try write("Library/Caches/com.gone.editor/blob")
        let cache = blob.replacingOccurrences(of: "/blob", with: "")
        let model = model(.leftovers)
        await scan(model)
        let item = try XCTUnwrap(model.all(.leftovers).first)
        model.items[try XCTUnwrap(model.index(of: item.id))].paths[0].included = true
        try Data(repeating: 6, count: 8_192).write(to: URL(fileURLWithPath: blob))

        model.trashSelected(home: home.path, mover: fakeTrash)

        XCTAssertEqual(model.lastMove?.failed, [Trash.Failure(path: cache, reason: .changed)])
        XCTAssertTrue(fm.fileExists(atPath: blob))
    }

    func testUsageScanMeasuresTheHomeAndFoldersSeenInEarlierScans() async throws {
        try write("Documents/projects/archive/video.mov", size: 16_384)
        try write("Documents/projects/active.txt", date: .now)
        try write(".cache/blob")
        let model = model(.folders)
        await scan(model)
        XCTAssertEqual(model.all(.folders).map(\.name), ["~/Documents/projects/archive"])

        model.category = .usage
        await scan(model)

        let sizes = Dictionary(uniqueKeysWithValues: model.usage.map { (String($0.path.dropFirst(home.path.count)), $0.bytes) })
        XCTAssertEqual(sizes, [
            "": 32_768, "/Documents": 24_576, "/Documents/projects": 24_576, "/.cache": 8_192,
            "/Documents/projects/archive": 16_384,
        ], "두 단계보다 깊어도, 지난번 폴더 목록에 있던 곳은 따로 잰다")
        XCTAssertEqual(model.all(.folders).count, 1)
    }

    func testUsageRowsShowChangeNewcomersAndRowsThatCannotBeCompared() throws {
        let model = model(.usage)
        let day1 = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12)))
        model.usage = [UsageRow(path: "/h/A", bytes: 100), UsageRow(path: "/h/B", bytes: 50, complete: false),
                       UsageRow(path: "/h/C", bytes: 70)]
        model.recordUsageSnapshot(now: day1)
        XCTAssertEqual(model.usage.map(\.change), [nil, nil, nil], "처음에는 비교할 기준이 없다")

        model.usage = [UsageRow(path: "/h/A", bytes: 180), UsageRow(path: "/h/B", bytes: 90),
                       UsageRow(path: "/h/C", bytes: 60, complete: false), UsageRow(path: "/h/D", bytes: 40)]
        model.recordUsageSnapshot(now: day1.addingTimeInterval(86_400 * 2))

        XCTAssertEqual(model.usage.map(\.change), [.bytes(80), .incomparable, .incomparable, .new])
        XCTAssertEqual(model.baselineDate(.usage), day1)
    }
}
