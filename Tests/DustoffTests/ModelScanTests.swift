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

    private func scan(_ model: Model, indexed: Set<String> = ["com.other.app"], force: Bool = false) async {
        await model.scan(home: home, roots: [home.appendingPathComponent("Applications")], indexed: indexed, force: force)
    }

    func testFirstLaunchWaitsForFolderChoiceThenRestoresBothLocationsOnRelaunch() async throws {
        let documents = home.appendingPathComponent("Documents")
        let downloads = home.appendingPathComponent("Downloads")
        let local = try write("Documents/first.mov")
        let other = try write("Downloads/second.mov")
        let model = Model(defaults: prefs, preparingLaunch: true)
        model.minimumBytes = 4_096
        XCTAssertTrue(model.scanningVisibleList, "첫 화면부터 시작 예정인 조사를 표시한다")
        XCTAssertTrue(model.awaitsAccess(.files))
        await model.scanReadyAtLaunch(home: home, roots: [], indexed: ["com.other.app"]) {
            XCTFail("접근 방식을 고르기 전에 외장 장치를 열지 않는다")
            return []
        }
        XCTAssertTrue(model.isScanned(.apps))
        XCTAssertTrue(model.isScanned(.leftovers))
        XCTAssertFalse(model.isScanned(.files))
        XCTAssertFalse(model.isScanned(.usage))
        XCTAssertFalse(model.isScanning)
        model.folderAccess.remember([])
        XCTAssertTrue(model.needsFolderSetup)

        model.folderAccess.remember([documents, downloads])
        XCTAssertFalse(model.needsFolderSetup)
        XCTAssertEqual(model.folderAccess.savedCount, 2)
        await model.scanReadyAtLaunch(home: home, roots: [], indexed: ["com.other.app"], mounted: { [] })
        XCTAssertEqual(Set(model.all(.files).map(\.id)), [local, other])
        XCTAssertTrue(model.investigationTabs.allSatisfy(model.isScanned))
        model.folderAccess.release(on: home)
        XCTAssertTrue(model.folderAccess.active.isEmpty)

        let relaunched = Model(defaults: prefs, preparingLaunch: true)
        XCTAssertFalse(relaunched.needsFolderSetup)
        await relaunched.scanReadyAtLaunch(home: home, roots: [], indexed: ["com.other.app"], mounted: { [] })
        let restored = Set(relaunched.folderAccess.active.values.compactMap { FileID($0.path) })
        XCTAssertEqual(restored, Set([documents, downloads].compactMap { FileID($0.path) }))
        XCTAssertTrue(relaunched.investigationTabs.allSatisfy(relaunched.isScanned))
        XCTAssertTrue(relaunched.selectedEntries.isEmpty)
    }

    func testCurrentPermissionsAndARejectedFolderChoice() throws {
        let access = FolderAccess(defaults: prefs)
        let album = home.appendingPathComponent("Pictures/Family.photoslibrary")
        try write("Pictures/Family.photoslibrary/originals/image")
        access.remember([album])
        XCTAssertFalse(access.configured)
        XCTAssertTrue(access.active.isEmpty)
        XCTAssertEqual(access.savedCount, 0)
        XCTAssertNotNil(access.notice)

        access.useCurrentPermissions()
        let relaunched = Model(defaults: prefs, preparingLaunch: true)
        XCTAssertTrue(relaunched.folderAccess.configured)
        XCTAssertFalse(relaunched.awaitsAccess(.usage))
        XCTAssertTrue(relaunched.isInvestigating(.files))
    }

    func testProgressCombinesTheMacAndExternalDriveAndNeverRewindsOnALateReport() throws {
        let model = model(.overview)
        let scan = Model.ScanActivity(deviceCount: 2)
        model.activeScans[.folders] = scan
        XCTAssertNil(model.scanFraction)
        scan.report(.init(done: 2, total: 4, current: "Documents", visited: 100), device: "home", name: "이 Mac")
        scan.report(.init(done: 1, total: 4, current: "DCIM", visited: 10), device: "card", name: "SD")
        XCTAssertEqual(model.progress?.current, "SD · DCIM")
        XCTAssertEqual(model.progress?.visited, 110)
        // 조사 탭 여섯 개 가운데 폴더와 파일 두 개가 0.375씩 진행됐다.
        XCTAssertEqual(try XCTUnwrap(model.scanFraction), 0.125, accuracy: 0.001)
        model.category = .files
        scan.report(.init(done: 0, total: 4, current: "", visited: 0), device: "card", name: "SD")
        XCTAssertEqual(model.scanFraction, 0.375)
        scan.report(.init(done: 4, total: 4, current: "", visited: 120), device: "home", name: "이 Mac")
        XCTAssertEqual(model.scanFraction, 0.625)
    }

    func testLaunchScanFillsAllListsAndIndexesConnectedDrivesWithoutSelectingAnything() async throws {
        let file = try write("Documents/archive/launch.mov")
        let albumFile = try write("Pictures/Family.photoslibrary/originals/private.mov")
        let app = try makeApp("Tool.app", id: "com.example.tool")
        try write("Library/Caches/com.gone.editor/blob")
        let card = home.deletingLastPathComponent().appendingPathComponent("CARD")
        try write("CARD/DCIM/launch.mov", size: 64)
        try fm.moveItem(at: home.appendingPathComponent("CARD"), to: card)
        let model = model(.overview)
        model.updateVolumes([try XCTUnwrap(StorageVolume(url: card))])

        await model.scanAll(home: home, roots: [home.appendingPathComponent("Applications")], indexed: ["com.other.app"])

        for tab in model.investigationTabs { XCTAssertTrue(model.isScanned(tab), tab.title) }
        XCTAssertFalse(model.isScanning)
        XCTAssertEqual(model.category, .overview)
        XCTAssertEqual(model.all(.apps).map(\.id), [app])
        XCTAssertTrue(model.all(.folders).contains { $0.name == "~/Documents/archive" })
        XCTAssertEqual(Set(model.inventoryRows(.files).map(\.id)), [file, card.appendingPathComponent("DCIM/launch.mov").path])
        XCTAssertEqual(model.all(.leftovers).map(\.name), ["com.gone.editor"])
        XCTAssertEqual(model.usageHome?.path, home.path)
        XCTAssertFalse(model.usage.contains { PhotoLibrary.excludesPath($0.path) })
        XCTAssertTrue(fm.fileExists(atPath: albumFile))
        XCTAssertTrue(model.selectedEntries.isEmpty)
        XCTAssertTrue(model.reviewEntries.isEmpty)
    }

    func testManualRefreshOnlyInvestigatesTheRequestedTab() async throws {
        let existing = try write("Documents/archive/video.mov")
        let app = try makeApp("Tool.app", id: "com.example.tool")
        try write("Library/Caches/com.missing.tool/session.bin")
        let model = model(.overview)

        await scan(model, force: true)
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertFalse(model.isScanned(.folders))

        model.category = .folders
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertFalse(model.isScanning)
        await scan(model, force: true)
        XCTAssertEqual(model.inventoryRows(.files).map(\.id), [existing])
        XCTAssertTrue(model.isScanned(.folders))
        XCTAssertFalse(model.isScanned(.apps))
        XCTAssertFalse(model.isScanned(.leftovers))
        XCTAssertFalse(model.isScanned(.usage))

        model.category = .apps
        model.thresholdDays = 0
        await scan(model, force: true)
        let newFile = try write("Documents/new.mov")
        model.category = .files
        await scan(model, force: true)
        XCTAssertTrue(model.inventoryRows(.files).contains { $0.id == newFile })
        XCTAssertTrue(model.isScanned(.apps))
        XCTAssertEqual(model.all(.apps).map(\.id), [app])

        model.showOverview()
        XCTAssertTrue(model.visible.contains { $0.id == newFile })
        XCTAssertFalse(model.isScanned(.usage))
    }

    func testExternalDownloadRemovalUpdatesTheListReviewAndSearch() async throws {
        let removed = try write("Downloads/remove.mov")
        let small = try write("Downloads/remove-small.mov", size: 0)
        let kept = try write("Downloads/keep.mov")
        let model = model(.files)
        await scan(model)
        let query = FolderScan.FileQuery(name: "remove", folder: nil)
        let found = await model.findFiles(query, home: home)
        XCTAssertTrue(found)
        XCTAssertEqual(Set(model.visible.map(\.id)), [removed, small])
        model.toggle(removed)
        model.addRowsToReview([small])
        XCTAssertEqual(model.focusedID, removed)
        XCTAssertEqual(Set(model.selectedEntries.map(\.path)), [removed, small])

        let watcher = try XCTUnwrap(DownloadsChanges(directory: home.appendingPathComponent("Downloads")) {
            model.downloadsChanged($0)
        })
        defer { withExtendedLifetime(watcher) {} }
        try fm.removeItem(atPath: removed)
        try fm.moveItem(atPath: small, toPath: bin.appendingPathComponent("renamed.mov").path)
        let deadline = ContinuousClock.now + .seconds(4)
        while !model.visible.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertTrue(model.visible.isEmpty)
        XCTAssertNil(model.focusedID)
        XCTAssertTrue(model.selectedEntries.isEmpty)
        XCTAssertTrue(model.reviewEntries.isEmpty)
        model.clearFilter()
        XCTAssertEqual(model.visible.map(\.id), [kept])
        let foundAgain = await model.findFiles(query, home: home)
        XCTAssertTrue(foundAgain)
        XCTAssertTrue(model.visible.isEmpty)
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

    func testMacAndExternalFilesShareAListAndCanBeMovedAndRestoredTogether() async throws {
        let internalFile = try write("Documents/clip.mp4", size: 24_576)
        let smallInternal = try write("Documents/small-clip.mp4", size: 40)
        let app = try makeApp("Tool.app", id: "com.example.tool")
        let volumeURL = home.deletingLastPathComponent().appendingPathComponent("CARD")
        try write("CARD/DCIM/clip.mp4", size: 40)
        try fm.moveItem(at: home.appendingPathComponent("CARD"), to: volumeURL)
        let externalFile = volumeURL.appendingPathComponent("DCIM/clip.mp4").path
        let card = try XCTUnwrap(StorageVolume(url: volumeURL))
        let model = model(.apps)
        await scan(model)
        model.minimumBytes = 8_192
        model.updateVolumes([card])
        model.category = .files
        XCTAssertFalse(model.isScanned(.files))
        await scan(model)

        XCTAssertEqual(Set(model.inventoryRows(.files).map(\.id)), [internalFile, externalFile])
        XCTAssertEqual(model.all(.apps).map(\.id), [app])
        XCTAssertEqual(model.all(.files).first(where: { $0.id == externalFile })?.name, externalFile)
        XCTAssertNotNil(model.assistantRefusal(for: externalFile))
        XCTAssertEqual(Trash.refusal(internalFile, home: home.path, volume: card), .notAllowed)
        XCTAssertEqual(Trash.refusal(card.url.path, home: home.path, volume: card), .notAllowed)
        XCTAssertNil(Trash.refusal(externalFile, home: home.path, volume: card))
        let matched = await model.findFiles(.init(name: "clip", folder: nil), home: home)
        XCTAssertTrue(matched)
        XCTAssertEqual(Set(model.visible.map(\.id)), [internalFile, externalFile, smallInternal])
        let scoped = await model.findFiles(.init(name: "", folder: card.url.path), home: home)
        XCTAssertTrue(scoped)
        XCTAssertEqual(model.visible.map(\.id), [externalFile])

        for path in [internalFile, externalFile] { model.toggle(path) }
        XCTAssertTrue(model.trashSelected(expecting: [internalFile, externalFile], home: home.path, mover: fakeTrash))
        XCTAssertEqual(Set(model.lastMove?.moved.map(\.original) ?? []), [internalFile, externalFile])
        XCTAssertTrue(fm.fileExists(atPath: smallInternal))
        model.undoLastMove()
        XCTAssertTrue(fm.fileExists(atPath: internalFile))
        XCTAssertTrue(fm.fileExists(atPath: externalFile))

        await scan(model)
        model.toggle(externalFile)
        model.showOverview()
        model.updateVolumes([])
        XCTAssertEqual(model.inventoryRows(.files).map(\.id), [internalFile])
        XCTAssertEqual(model.all(.apps).map(\.id), [app])
        XCTAssertTrue(model.selectedEntries.isEmpty)
        let afterEject = await model.findFiles(.init(name: "clip", folder: nil), home: home)
        XCTAssertTrue(afterEject)
        XCTAssertEqual(Set(model.visible.map(\.id)), [internalFile, smallInternal])
    }

    func testUndoNeverRestoresToADifferentDriveAtTheSamePath() async throws {
        let volumeURL = home.deletingLastPathComponent().appendingPathComponent("CARD")
        try write("CARD/clip.mp4")
        try fm.moveItem(at: home.appendingPathComponent("CARD"), to: volumeURL)
        let card = try XCTUnwrap(StorageVolume(url: volumeURL))
        let externalFile = volumeURL.appendingPathComponent("clip.mp4").path
        let internalFile = try write("Documents/keep.mov")
        let model = model(.files)
        model.updateVolumes([card])
        await scan(model)
        for path in [internalFile, externalFile] { model.toggle(path) }
        XCTAssertTrue(model.trashSelected(expecting: [internalFile, externalFile], home: home.path, mover: fakeTrash))
        XCTAssertEqual(model.lastMove?.moved.count, 2)
        try fm.moveItem(at: volumeURL, to: volumeURL.deletingLastPathComponent().appendingPathComponent("retired-card"))
        try fm.createDirectory(at: volumeURL, withIntermediateDirectories: false)
        model.updateVolumes([try XCTUnwrap(StorageVolume(url: volumeURL))])

        model.undoLastMove()
        XCTAssertEqual(model.lastMove?.failed, [.init(path: externalFile, reason: .volumeUnavailable)])
        XCTAssertTrue(fm.fileExists(atPath: internalFile))
        XCTAssertFalse(fm.fileExists(atPath: externalFile))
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
        defer { try? fm.removeItem(at: file) }
        let local = try write("Documents/local-clip.mp4")
        let model = model(.files)
        model.updateVolumes([card])
        await scan(model)
        XCTAssertTrue(model.inventoryRows(.files).contains { $0.id == file.path })
        XCTAssertTrue(model.inventoryRows(.files).contains { $0.id == local })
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

        await scan(model, force: true)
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

    func testAppsWithoutRemovalPermissionStayInAllAppsOnly() async throws {
        let removable = try makeApp("Tool.app", id: "com.example.tool")
        let blocked = try makeApp("ReadOnly/Locked.app", id: "com.example.locked")
        let parent = home.appendingPathComponent("Applications/ReadOnly").path
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent) }

        let model = model(.apps)
        await scan(model)
        XCTAssertEqual(model.visible.map(\.id), [removable])
        model.showAllApps = true
        XCTAssertEqual(Set(model.visible.map(\.id)), [removable, blocked])
        XCTAssertFalse(model.canPersonSelect(try XCTUnwrap(model.visible.first { $0.id == blocked })))
        model.toggle(blocked)
        XCTAssertTrue(model.selectedEntries.isEmpty)
    }

    func testAllAppsLetsYouChooseOnlyTheBundleOfARecentSmallApp() async throws {
        let app = try makeApp("Recent Tool.app", id: "com.example.tool")
        let cache = try write("Library/Caches/com.example.tool/blob").replacingOccurrences(of: "/blob", with: "")
        let model = model(.apps)
        model.minimumBytes = 100_000_000
        model.thresholdDays = 90
        await scan(model)
        model.reportUse(for: app)
        XCTAssertTrue(model.visible.isEmpty)

        model.showAllApps = true
        let row = try XCTUnwrap(model.visible.first)
        XCTAssertTrue(model.canPersonSelect(row))
        XCTAssertFalse(model.canPersonSelect(row, path: cache))
        XCTAssertEqual(model.assistantSelect(app, true), .blocked)
        model.toggleVisibleChecks()
        XCTAssertTrue(model.selectedEntries.isEmpty)

        model.toggle(app)
        XCTAssertEqual(model.selectedEntries.map(\.path), [app])
        XCTAssertEqual(model.reviewEntries.map(\.path), [app])
        model.setReviewChecks([app], to: false)
        XCTAssertTrue(model.reviewEntries.isEmpty)
        model.personSet(app, in: app, to: true)
        model.showOverview()
        XCTAssertTrue(model.trashSelected(expecting: [app], home: home.path, mover: fakeTrash))
        XCTAssertEqual(model.lastMove?.moved.map(\.original), [app])
        XCTAssertEqual(model.lastMove?.failed, [])
        XCTAssertTrue(fm.fileExists(atPath: cache))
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
        model.thresholdDays += 30
        XCTAssertFalse(model.isScanned(.folders), "기준 기간이 바뀌면 다시 조사하기 전까지는 준비되지 않은 상태다")
        XCTAssertFalse(model.isScanning)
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
