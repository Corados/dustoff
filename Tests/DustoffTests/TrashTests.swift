import Foundation
import XCTest
@testable import Dustoff

/// 모든 테스트는 임시 폴더 안의 가짜 홈과 가짜 휴지통만 건드린다.
final class TrashTests: XCTestCase {
    private let fm = FileManager.default
    private var home: URL!
    private var bin: URL!
    private var moves = 0

    override func setUpWithError() throws {
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        home = root.appendingPathComponent("home")
        bin = root.appendingPathComponent("trash")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        moves = 0
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: home.deletingLastPathComponent())
    }

    @discardableResult private func make(_ relative: String, file: Bool = false) throws -> String {
        let url = home.appendingPathComponent(relative)
        if file {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        } else {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url.appendingPathComponent("content"))
        }
        return url.path
    }

    /// 스캔이 방금 이 경로를 본 것처럼 기록을 붙인다.
    private func target(_ path: String) -> Trash.Target {
        Trash.Target(path: path, fileID: FileID(path))
    }

    private func group(_ paths: [String], app: String? = nil) -> Trash.Group {
        Trash.Group(targets: paths.map(target), app: app)
    }

    /// 실제 휴지통 대신 임시 폴더로 옮긴다. 파일은 진짜로 이동한다.
    private func fakeTrash(_ url: URL) throws -> URL? {
        moves += 1
        let destination = bin.appendingPathComponent("\(moves)-" + url.lastPathComponent)
        try fm.moveItem(at: url, to: destination)
        return destination
    }

    func testMovesOnlyTheGivenPathsAndLeavesSiblings() throws {
        let cache = try make("Library/Caches/com.example.app")
        let data = try make("Library/Application Support/com.example.app")

        let outcome = Trash.move([group([cache])], home: home.path, mover: fakeTrash)

        XCTAssertEqual(outcome.moved.map(\.original), [cache])
        XCTAssertTrue(outcome.failed.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: cache))
        XCTAssertTrue(fm.fileExists(atPath: data))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: bin.path), ["1-com.example.app"])
    }

    func testAllowsEveryKindOfPathAScanProduces() throws {
        let allowed = [
            try make("Documents/old-project"), try make("Custom"), try make("big.zip", file: true),
            try make("Applications/Fake.app"), try make("Library/Caches/com.example.app"),
            try make("Library/Preferences/com.example.app.plist", file: true),
            try make("Library/Group Containers/group.com.example.app"),
            try make("Library/Application Support/Google/AndroidStudio2026.1"),
        ]
        for path in allowed { XCTAssertNil(Trash.refusal(path, home: home.path), path) }
    }

    func testRefusesAnythingAScanCannotProduce() throws {
        try make("Documents/keep")
        try make("Library/Caches/com.example.app")
        try make("Library/Mail/data")
        try make(".ssh/key", file: true)
        try make("Projects/.git/config", file: true)
        try make("Applications/Fake.app/Contents")
        try make("Applications/not-an-app")
        try make("Library/Caches/com.example.app/deep/deeper")
        let real = try make("Elsewhere/real")
        try fm.createSymbolicLink(atPath: home.appendingPathComponent("Projects/link").path, withDestinationPath: real)
        try fm.createSymbolicLink(atPath: home.appendingPathComponent("Linked").path,
                                  withDestinationPath: home.appendingPathComponent("Elsewhere").path)
        let h = home.path
        let refused = [
            h, "/", "/usr/bin", "/System/Applications/Mail.app", "relative/path", "",
            h + "/Documents", h + "/Library", h + "/Library/Caches", h + "/Library/Mail/data",
            h + "/.ssh/key", h + "/Projects/.git/config",
            h + "/Documents/keep/../keep", h + "/Documents/keep/", h + "//Documents/keep",
            h + "/Applications/Fake.app/Contents", h + "/Applications/not-an-app",
            h + "/Library/Caches/com.example.app/deep/deeper",
            "/Applications/Dustoff-Missing-\(UUID().uuidString).app", h + "/Documents/missing",
            h + "/Projects/link", h + "/Linked/real",
            h + "-sibling/Documents/keep",
        ]
        for path in refused { XCTAssertNotNil(Trash.refusal(path, home: h), path) }
        XCTAssertEqual(Trash.refusal(h + "/Documents/missing", home: h), .missing)
        XCTAssertEqual(Trash.refusal(h + "/Projects/link", home: h), .notFileOrFolder)

        let outcome = Trash.move([group(refused)], home: h, mover: fakeTrash)

        XCTAssertEqual(moves, 0)
        XCTAssertTrue(outcome.moved.isEmpty)
        XCTAssertEqual(outcome.failed.map(\.path), refused)
        XCTAssertTrue(fm.fileExists(atPath: h + "/Documents/keep/content"))
        XCTAssertTrue(fm.fileExists(atPath: real + "/content"))
    }

    func testRefusesATargetThatWasReplacedSinceTheScan() throws {
        let folder = try make("Documents/old-project")
        let scanned = target(folder)
        try fm.removeItem(atPath: folder)
        try make("Documents/old-project")

        let outcome = Trash.move([Trash.Group(targets: [scanned])], home: home.path, mover: fakeTrash)

        XCTAssertEqual(outcome.failed, [Trash.Failure(path: folder, reason: .changed)])
        XCTAssertEqual(moves, 0)
        XCTAssertTrue(fm.fileExists(atPath: folder + "/content"))
    }

    func testRefusesATargetThatNoScanRecorded() throws {
        let folder = try make("Documents/old-project")

        let outcome = Trash.move([Trash.Group(targets: [Trash.Target(path: folder, fileID: nil)])],
                                 home: home.path, mover: fakeTrash)

        XCTAssertEqual(outcome.failed, [Trash.Failure(path: folder, reason: .changed)])
        XCTAssertEqual(moves, 0)
    }

    func testRefusesATargetWhoseContentsChangedAndStillMovesASelectedChild() throws {
        let folder = try make("Documents/old-project")
        let file = try make("Documents/old-project/video.mov", file: true)
        var parent = target(folder)
        parent.changed = { true }

        let outcome = Trash.move([Trash.Group(targets: [parent]), group([file])], home: home.path, mover: fakeTrash)

        XCTAssertEqual(outcome.failed, [Trash.Failure(path: folder, reason: .changed)])
        XCTAssertEqual(outcome.moved.map(\.original), [file], "상위 폴더가 옮겨지지 않으면 따로 고른 파일은 그대로 처리한다")
        XCTAssertTrue(fm.fileExists(atPath: folder + "/content"))
    }

    /// 다른 볼륨에 있는 경로는 휴지통이 아니라 즉시 삭제로 이어질 수 있어서 거절한다.
    /// 디스크 이미지를 만들어 붙여야 해서 느리다. `DUSTOFF_LIVE_CHECK=1`일 때만 돈다.
    func testRefusesAPathOnAnotherVolume() throws {
        guard ProcessInfo.processInfo.environment["DUSTOFF_LIVE_CHECK"] == "1" else {
            throw XCTSkip("Mounts a temporary disk image")
        }
        func run(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
        }
        let image = home.deletingLastPathComponent().appendingPathComponent("volume.dmg").path
        let mount = try make("Mounted")
        try fm.removeItem(atPath: mount + "/content")
        try run(["create", "-size", "4m", "-fs", "HFS+", "-volname", "DustoffTest", image])
        try run(["attach", image, "-mountpoint", mount, "-nobrowse"])
        defer { try? run(["detach", mount, "-force"]) }
        let inside = mount + "/old-project"
        try fm.createDirectory(atPath: inside, withIntermediateDirectories: false)

        XCTAssertEqual(Trash.refusal(inside, home: home.path), .notAllowed)
        XCTAssertEqual(Trash.refusal(mount, home: home.path), .notAllowed)
    }

    func testLeavesARunningAppAndItsFilesAlone() throws {
        let app = try make("Applications/Fake.app")
        let cache = try make("Library/Caches/com.example.app")

        let outcome = Trash.move([group([cache], app: app)], home: home.path,
                                 isRunning: { $0 == app }, mover: fakeTrash)

        XCTAssertEqual(moves, 0)
        XCTAssertEqual(outcome.failed, [Trash.Failure(path: cache, reason: .running)])
        XCTAssertTrue(fm.fileExists(atPath: cache))
    }

    func testKeepsAnAppsFilesWhenTheAppItselfCannotBeMoved() throws {
        let app = try make("Applications/Fake.app")
        let cache = try make("Library/Caches/com.example.app")
        let other = try make("Documents/old-project")
        struct Denied: LocalizedError { var errorDescription: String? { "denied" } }

        let outcome = Trash.move(
            [group([app, cache], app: app), group([other])], home: home.path,
            mover: { url in
                if url.pathExtension == "app" { throw Denied() }
                return try self.fakeTrash(url)
            })

        XCTAssertEqual(outcome.moved.map(\.original), [other])
        XCTAssertEqual(outcome.failed, [
            Trash.Failure(path: app, reason: .failed("denied")),
            Trash.Failure(path: cache, reason: .appNotMoved),
        ])
        XCTAssertTrue(fm.fileExists(atPath: app))
        XCTAssertTrue(fm.fileExists(atPath: cache))
    }

    func testAPermissionFailureIsReportedAsSuch() throws {
        let app = try make("Applications/Fake.app")
        let other = try make("Applications/Other.app")

        let outcome = Trash.move([group([app]), group([other])], home: home.path, mover: { url in
            if url.lastPathComponent == "Fake.app" { throw CocoaError(.fileWriteNoPermission) }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        })

        XCTAssertEqual(outcome.failed, [
            Trash.Failure(path: app, reason: .noPermission), Trash.Failure(path: other, reason: .noPermission),
        ], "관리자 소유 앱처럼 권한이 없어 못 옮긴 경우는 Finder에서 직접 옮기라고 안내할 수 있어야 한다")
    }

    func testMovesAParentOnceWhenAChildIsAlsoSelected() throws {
        let folder = try make("Documents/old-project")
        let file = try make("Documents/old-project/video.mov", file: true)
        let lookalike = try make("Documents/old-project-2")

        let outcome = Trash.move(
            [group([file]), group([folder]), group([lookalike, folder])],
            home: home.path, mover: fakeTrash)

        XCTAssertEqual(Set(outcome.moved.map(\.original)), [folder, lookalike])
        XCTAssertTrue(outcome.failed.isEmpty)
        XCTAssertEqual(moves, 2)
    }

    func testRestorePutsMovedItemsBackWhereTheyWere() throws {
        let folder = try make("Documents/old-project")
        let file = try make("big.zip", file: true)
        let outcome = Trash.move([group([folder, file])], home: home.path, mover: fakeTrash)
        XCTAssertFalse(fm.fileExists(atPath: folder))

        let failures = Trash.restore(outcome.moved)

        XCTAssertTrue(failures.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: folder + "/content"))
        XCTAssertTrue(fm.fileExists(atPath: file))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: bin.path), [])
    }

    func testRestoreNeverOverwritesWhatIsThereNow() throws {
        let file = try make("big.zip", file: true)
        let outcome = Trash.move([group([file])], home: home.path, mover: fakeTrash)
        try Data("newer".utf8).write(to: URL(fileURLWithPath: file))

        let failures = Trash.restore(outcome.moved)

        XCTAssertEqual(failures.map(\.path), [file])
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), "newer")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: bin.path).count, 1)
    }
}
