import Foundation
import XCTest
@testable import Dustoff

final class AppInventoryTests: XCTestCase {
    func testFindsNestedAppsOnceAndMeasuresOnlyMatchingPaths() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let apps = root.appendingPathComponent("Applications")
        let app = apps.appendingPathComponent("Editors/Android Studio.app")
        let contents = app.appendingPathComponent("Contents")
        let library = root.appendingPathComponent("Library")
        let id = "com.google.android.studio"
        func makeDir(_ url: URL) throws {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try makeDir(contents.appendingPathComponent("Helpers/Nested.app"))
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": id, "CFBundlePackageType": "APPL",
            "CFBundleName": "Android Studio",
        ], format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        try fm.createSymbolicLink(at: apps.appendingPathComponent("Shortcut.app"), withDestinationURL: app)

        let exact = library.appendingPathComponent("Caches/\(id)")
        let ide = library.appendingPathComponent("Application Support/Google/AndroidStudio2026.1")
        let named = library.appendingPathComponent("Logs/Android Studio")
        let group = library.appendingPathComponent("Group Containers/group.\(id)")
        for directory in [exact, ide, named, group,
                          ide.deletingLastPathComponent().appendingPathComponent("Chrome"),
                          library.appendingPathComponent("Containers"),
                          exact.deletingLastPathComponent().appendingPathComponent(id + ".other")] {
            try makeDir(directory)
        }
        try fm.createSymbolicLink(at: library.appendingPathComponent("Containers/\(id)"), withDestinationURL: exact)
        let file = exact.appendingPathComponent("sparse")
        try Data([0xAA]).write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 128_000_000)
        try handle.close()
        try fm.linkItem(at: file, to: exact.appendingPathComponent("duplicate"))
        var fileStat = stat()
        var directoryStat = stat()
        XCTAssertEqual(lstat(file.path, &fileStat), 0)
        XCTAssertEqual(lstat(exact.path, &directoryStat), 0)
        let allocated = (fileStat.st_blocks + directoryStat.st_blocks) * 512
        XCTAssertLessThan(allocated, 128_000_000)

        var issues = [String]()
        let found = AppInventory.urls(roots: [apps, apps, root.appendingPathComponent("Absent")]) { issues.append($0) }
        XCTAssertEqual(found.map(\.path), [app.standardizedFileURL.path])
        let entries = AppInventory.paths(for: app, library: library) { issues.append($0) }
        XCTAssertEqual(entries.first?.path, app.path)
        XCTAssertEqual(Set(entries.map(\.path)), Set([app, exact, ide, named, group].map(\.path)))
        XCTAssertEqual(entries.first { $0.path == exact.path }?.bytes, allocated)
        XCTAssertEqual(entries.first { $0.path == exact.path }?.finderBytes, allocated + fileStat.st_blocks * 512)
        for entry in entries {
            XCTAssertFalse(entry.included)
            XCTAssertEqual(entry.caution != nil, [ide.path, named.path, group.path].contains(entry.path))
        }
        XCTAssertTrue(issues.isEmpty, "\(issues)")
    }

    func testAppDataNeedsAnExplicitTickAndEveryPathCarriesItsScanRecord() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("Applications/Notes Pro.app")
        let library = root.appendingPathComponent("Library")
        let id = "com.example.notespro"
        try fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let old = Date(timeIntervalSinceNow: -200 * 86_400)
        let older = Date(timeIntervalSinceNow: -400 * 86_400)
        func write(_ relative: String, date: Date) throws -> URL {
            let file = library.appendingPathComponent(relative)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            return file
        }
        let cache = try write("Caches/\(id)/a", date: older).deletingLastPathComponent()
        _ = try write("Caches/\(id)/sub/b", date: old)
        let logs = try write("Logs/\(id)/log", date: old).deletingLastPathComponent()
        let state = try write("Saved Application State/\(id).savedState/windows", date: old).deletingLastPathComponent()
        let prefs = try write("Preferences/\(id).plist", date: old)
        let support = try write("Application Support/\(id)/notes.sqlite", date: old).deletingLastPathComponent()
        let container = try write("Containers/\(id)/Data/doc", date: old).deletingLastPathComponent().deletingLastPathComponent()

        let entries = AppInventory.paths(for: app, library: library) { XCTFail("unexpected issue: \($0)") }

        let withCaution = Set(entries.filter { $0.caution != nil }.map(\.path))
        XCTAssertEqual(withCaution, [support.path, container.path], "문서나 데이터베이스가 있을 수 있는 곳은 직접 골라야 한다")
        XCTAssertEqual(Set(entries.filter { $0.caution == nil }.map(\.path)),
                       [app.path, cache.path, logs.path, state.path, prefs.path])
        for entry in entries {
            XCTAssertEqual(entry.fileID, FileID(entry.path), entry.path)
            XCTAssertNotNil(entry.fileID, entry.path)
        }
        let cacheEntry = try XCTUnwrap(entries.first { $0.path == cache.path })
        XCTAssertEqual(try XCTUnwrap(cacheEntry.modified).timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 0.01,
                       "안에 든 파일 중 가장 최근에 바뀐 날짜")
    }
}
