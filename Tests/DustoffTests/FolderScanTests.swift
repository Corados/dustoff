import Foundation
import XCTest
@testable import Dustoff

final class FolderScanTests: XCTestCase {
    func testPhotosLibrariesStayOutOfFileSearchUsageAndTrash() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: home) }

        func write(_ name: String) throws -> URL {
            let url = home.appendingPathComponent(name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 5, count: 16_384).write(to: url)
            return url
        }

        let raw = try write("Pictures/Exports/trip.mp4")
        let original = try write("Pictures/Travel.PHOTOSLIBRARY/originals/trip.mp4")
        let archive = try write("Backups/iPhoto.migratedphotolibrary/masters/trip.mp4")
        let service = try write("Library/Containers/com.apple.Photos/Data/trip.mp4")
        let extensionless = try write("Pictures/iPhoto Library/Masters/trip.mp4")
        let photoBooth = try write("Pictures/Photo Booth Library/Pictures/trip.mp4")
        let systemData = try write("Library/Photos/Libraries/trip.mp4")
        try write("Pictures/Photos/normal.jpg")
        var issues: [String] = []
        let inventory = FolderScan.inventory(home: home, days: 0, minimumBytes: 1, issue: { issues.append($0) }, progress: { _ in })
        let query = FolderScan.FileQuery(name: "trip", folder: nil, videosOnly: true)
        XCTAssertEqual(inventory.index.page(query, home: home.path, excluding: []).map(\.id), [raw.path])
        XCTAssertTrue(inventory.items.contains { $0.name == "~/Pictures/Photos/normal.jpg" })
        XCTAssertNil(FolderScan.fingerprint(of: original.path, home: home))
        XCTAssertNil(FolderScan.fingerprint(of: home.appendingPathComponent("Backups").path, home: home))
        XCTAssertNil(AppInventory.measure(service.deletingLastPathComponent(), issue: { issues.append($0) }))
        XCTAssertNil(AppInventory.measure(home.appendingPathComponent("Pictures"), issue: { issues.append($0) }))
        XCTAssertEqual(Trash.refusal(original.path, home: home.path), .notAllowed)
        XCTAssertEqual(Trash.refusal(archive.path, home: home.path), .notAllowed)
        XCTAssertEqual(Trash.refusal(service.path, home: home.path), .notAllowed)
        XCTAssertEqual(Trash.refusal(extensionless.path, home: home.path), .notAllowed)
        XCTAssertEqual(Trash.refusal(photoBooth.path, home: home.path), .notAllowed)
        XCTAssertEqual(Trash.refusal(systemData.path, home: home.path), .notAllowed)
        XCTAssertNil(Trash.refusal(raw.path, home: home.path))

        let usage = DiskUsage.rows(home: home, extra: [service.deletingLastPathComponent().path],
                                   minimumBytes: 1, issue: { issues.append($0) })
        XCTAssertFalse(usage.contains { PhotoLibrary.excludesPath($0.path) })
        XCTAssertEqual(usage.first { $0.path == home.path }?.bytes, 32_768)
        XCTAssertEqual(usage.first { $0.path == home.path }?.complete, false)
        XCTAssertTrue(issues.isEmpty)
    }

    func testTopmostFoldersDatesProtectedPathsAndInstaller() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: home) }
        let old = Date(timeIntervalSinceNow: -100 * 86_400)

        func write(_ relativePath: String, date: Date = old) throws {
            let file = home.appendingPathComponent(relativePath)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 5, count: 16_384).write(to: file)
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        }

        try write("Documents/archive/nested/movie")
        try write("Projects/example/node_modules/dep/index.js")
        try write("Projects/example/main.swift", date: .now)
        try write("Projects/example/build/CMakeCache.txt")
        try write("Projects/example/build/CMakeFiles/progress.marks")
        try write("Projects/example/_cacache/content-v2/entry")
        try write("Projects/example/_cacache/index-v5/index")
        try write("Downloads/tool.dmg")
        try write("Library/work/file")
        try write("Mixed/readme")
        try write("Mixed/.secret/file")
        try write("Mixed/OneDrive - Work/file")
        try write("Mixed/MyTool.app/Contents/file")
        try write("CustomSync/.stfolder/state")
        try write("CustomSync/reports/file")
        try write("WithLink/file")
        try fm.createSymbolicLink(atPath: home.appendingPathComponent("WithLink/art").path,
                                  withDestinationPath: home.appendingPathComponent("Library").path)
        try write("Restricted/archive/movie")
        let denied = home.appendingPathComponent("Restricted/denied")
        try fm.createDirectory(at: denied, withIntermediateDirectories: false)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: denied.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
        var issues: [String] = []
        let everything = FolderScan.items(home: home, days: 90, minimumBytes: 1) { issues.append($0) }
        let items = everything.filter { $0.category == .folders }
        var expected: Set<String> = ["~/Documents/archive", "~/Projects/example/node_modules",
                                     "~/Projects/example/build", "~/Projects/example/_cacache"]
        if fm.isReadableFile(atPath: denied.path) {
            expected.insert("~/Restricted")
            XCTAssertEqual(issues, [])
        } else {
            expected.insert("~/Restricted/archive")
            XCTAssertEqual(issues, [denied.path])
        }
        XCTAssertEqual(Set(items.map(\.name)), expected)
        let original = try XCTUnwrap(items.first { $0.name == "~/Documents/archive" })
        XCTAssertEqual(try XCTUnwrap(original.lastDate).timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 0.01)
        XCTAssertNotNil(original.paths.first?.caution)
        XCTAssertEqual(Set(items.filter(\.regenerable).map(\.name)),
                       ["~/Projects/example/node_modules", "~/Projects/example/build", "~/Projects/example/_cacache"])
        XCTAssertTrue(items.allSatisfy { $0.total > 0 })
        XCTAssertTrue(FolderScan.items(home: home, days: 180, minimumBytes: 1, issue: { _ in }).allSatisfy { $0.category == .files })
        XCTAssertTrue(FolderScan.items(home: home, days: 90, minimumBytes: 100_000_000, issue: { _ in }).isEmpty)
    }

    /// 큰 파일 64KB, 작은 파일 4KB, 기준 32KB로 줄여서 본다.
    private func bigFileHome() throws -> (home: URL, write: (String, Int, Date) throws -> String) {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        addTeardownBlock { try? fm.removeItem(at: home) }
        return (home, { relative, size, date in
            let file = home.appendingPathComponent(relative)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 7, count: size).write(to: file)
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            return file.path
        })
    }

    func testBigFilesAreListedOnTheirOwnWhateverTheirAgeAndNeverPreselected() throws {
        let (home, write) = try bigFileHome()
        let old = Date(timeIntervalSinceNow: -200 * 86_400)
        let recent = try write("Movies/today.mov", 65_536, .now)
        let insideOldFolder = try write("Documents/archive/video.mov", 65_536, old)
        let installer = try write("Downloads/tool.dmg", 65_536, old)
        _ = try write("Documents/archive/notes.txt", 4_096, old)
        _ = try write("Movies/small.mov", 4_096, .now)
        _ = try write(".cache/model.bin", 65_536, old)
        _ = try write("Library/Caches/blob", 65_536, old)
        _ = try write("Applications/Tool.app/Contents/big", 65_536, old)
        _ = try write("Dropbox/shared.mov", 65_536, old)
        let linked = try write("Documents/linked.mov", 65_536, old)
        try FileManager.default.linkItem(atPath: linked, toPath: home.appendingPathComponent("Documents/linked-2.mov").path)

        let items = FolderScan.items(home: home, days: 90, minimumBytes: 32_768) { XCTFail("unexpected issue: \($0)") }

        let files = items.filter { $0.category == .files }
        XCTAssertEqual(Set(files.map(\.id)), [recent, insideOldFolder, installer])
        XCTAssertEqual(Set(items.filter { $0.category == .folders }.map(\.name)), ["~/Documents/archive"],
                       "오래된 폴더는 그대로 폴더 목록에 있고, 설치 파일은 큰 파일 쪽으로만 나온다")
        for file in files {
            XCTAssertEqual(file.paths.count, 1)
            XCTAssertNotNil(file.paths[0].caution, "\(file.name): 설치 파일도 백업 원본일 수 있어서 직접 골라야 한다")
            XCTAssertEqual(file.paths[0].fileID, FileID(file.id))
            XCTAssertEqual(file.paths[0].bytes, 65_536)
        }
        XCTAssertEqual(files.first { $0.id == installer }?.regenerable, true)
        XCTAssertEqual(files.first { $0.id == recent }?.regenerable, false)
        let today = try XCTUnwrap(files.first { $0.id == recent }?.lastDate)
        XCTAssertLessThan(abs(today.timeIntervalSinceNow), 60)
        XCTAssertEqual(items.first { $0.category == .folders }?.paths[0].fileID, FileID(home.path + "/Documents/archive"))
    }

    func testReportsWhichTopLevelEntryItIsOnAndHowMuchItHasVisited() throws {
        let (home, write) = try bigFileHome()
        let old = Date(timeIntervalSinceNow: -200 * 86_400)
        _ = try write("Documents/archive/a.mov", 4_096, old)
        _ = try write("Documents/archive/b.mov", 4_096, old)
        _ = try write("Movies/c.mov", 4_096, old)
        _ = try write("top.bin", 4_096, old)
        var seen: [ScanProgress] = []

        _ = FolderScan.items(home: home, days: 90, minimumBytes: 1, issue: { _ in }, progress: { seen.append($0) })

        XCTAssertEqual(Set(seen.map(\.total)), [3], "홈 바로 아래 항목 수가 전체다")
        XCTAssertEqual(seen.map(\.done), seen.map(\.done).sorted(), "뒤로 가지 않는다")
        XCTAssertEqual(seen.first?.done, 0)
        XCTAssertEqual(seen.last?.done, 3, "끝나면 전부 마친 것으로 알린다")
        XCTAssertEqual(Set(seen.dropLast().map(\.current)), ["Documents", "Movies", "top.bin"])
        XCTAssertEqual(seen.last?.visited, 7, "홈 아래의 폴더 3개와 파일 4개를 확인했다")
    }

    func testFingerprintMatchesTheScanAndNoticesLaterChanges() throws {
        let (home, write) = try bigFileHome()
        let old = Date(timeIntervalSinceNow: -200 * 86_400)
        let video = try write("Documents/archive/video.mov", 65_536, old)
        _ = try write("Documents/archive/deep/notes.txt", 4_096, old.addingTimeInterval(-86_400))
        let items = FolderScan.items(home: home, days: 90, minimumBytes: 32_768) { _ in }
        let folder = try XCTUnwrap(items.first { $0.category == .folders })
        let file = try XCTUnwrap(items.first { $0.category == .files })

        let scanned = FolderScan.Fingerprint(bytes: folder.total, newest: folder.lastDate)
        XCTAssertEqual(FolderScan.fingerprint(of: folder.id, home: home), scanned)
        XCTAssertEqual(FolderScan.fingerprint(of: file.id, home: home),
                       FolderScan.Fingerprint(bytes: file.total, newest: file.lastDate))

        _ = try write("Documents/archive/deep/new.txt", 4_096, .now)
        XCTAssertNotEqual(FolderScan.fingerprint(of: folder.id, home: home), scanned, "새 파일이 생기면 달라진다")
        XCTAssertNotNil(FolderScan.fingerprint(of: folder.id, home: home))

        _ = try write("Documents/archive/.secret/key", 4_096, old)
        XCTAssertNil(FolderScan.fingerprint(of: folder.id, home: home), "통째로 옮기면 안 되는 것이 생기면 지문 자체가 없다")
        try Data(repeating: 1, count: 65_536).write(to: URL(fileURLWithPath: video))
        XCTAssertNotEqual(FolderScan.fingerprint(of: video, home: home),
                          FolderScan.Fingerprint(bytes: file.total, newest: file.lastDate), "파일을 다시 쓰면 날짜가 달라진다")
        XCTAssertNil(FolderScan.fingerprint(of: "/usr/bin", home: home))
    }

    func testMissingRootIsReported() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var issues: [String] = []
        XCTAssertTrue(FolderScan.items(home: root, days: 90, minimumBytes: 1) { issues.append($0) }.isEmpty)
        XCTAssertEqual(issues, [root.path])
    }
}
