import Foundation
import XCTest
@testable import Dustoff

/// 임시 폴더에 만든 가짜 홈만 잰다. 파일 크기는 4KB의 배수라서 할당 크기와 같다.
final class DiskUsageTests: XCTestCase {
    private let fm = FileManager.default
    private var home: URL!

    override func setUpWithError() throws {
        home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try write("A/x", 8_192)
        try write("A/sub/y", 16_384)
        try write("A/sub/deep/w", 32_768)
        try write("B/z", 4_096)
        try write(".hidden/h", 8_192)
        try write("top.bin", 8_192)
    }

    override func tearDownWithError() throws {
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home.appendingPathComponent("B/locked").path)
        try fm.removeItem(at: home)
    }

    private func write(_ relative: String, _ size: Int) throws {
        let file = home.appendingPathComponent(relative)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 9, count: size).write(to: file)
    }

    private func rows(extra: [String] = [], minimumBytes: Int64 = 1, issues: inout [String]) -> [String: UsageRow] {
        var found: [String] = []
        let rows = DiskUsage.rows(home: home, extra: Set(extra.map { home.path + "/" + $0 }), minimumBytes: minimumBytes) {
            found.append($0)
        }
        issues = found
        return Dictionary(uniqueKeysWithValues: rows.map { (String($0.path.dropFirst(home.path.count)), $0) })
    }

    func testMeasuresTheHomeItsChildrenAndTheirFolders() {
        var issues: [String] = []
        let rows = rows(issues: &issues)

        XCTAssertEqual(rows.mapValues(\.bytes), [
            "": 77_824, "/A": 57_344, "/A/sub": 49_152, "/B": 4_096, "/.hidden": 8_192, "/top.bin": 8_192,
        ], "두 단계까지만 행으로 나오고, 더 깊은 곳의 크기는 상위 행에 들어간다")
        XCTAssertTrue(rows.values.allSatisfy(\.complete))
        XCTAssertEqual(issues, [])
    }

    func testAlsoMeasuresDeeperFoldersSeenBefore() {
        var issues: [String] = []
        let rows = rows(extra: ["A/sub/deep", "A/missing"], minimumBytes: 40_000, issues: &issues)

        XCTAssertEqual(rows.mapValues(\.bytes), ["": 77_824, "/A": 57_344, "/A/sub": 49_152, "/A/sub/deep": 32_768],
                       "기준보다 작은 행은 빼지만, 지난번에 본 폴더는 작아도 보여준다")
    }

    func testReportsWhichTopLevelEntryItIsOnAndHowMuchItHasVisited() {
        var seen: [ScanProgress] = []

        _ = DiskUsage.rows(home: home, extra: [], minimumBytes: 1, issue: { _ in }, progress: { seen.append($0) })

        XCTAssertEqual(Set(seen.map(\.total)), [4], "A, B, .hidden, top.bin")
        XCTAssertEqual(seen.map(\.done), seen.map(\.done).sorted())
        XCTAssertEqual(seen.first?.done, 0)
        XCTAssertEqual(seen.last?.done, 4)
        XCTAssertEqual(Set(seen.dropLast().map(\.current)), ["A", "B", ".hidden", "top.bin"])
        XCTAssertEqual(seen.last?.visited, 11, "폴더 5개와 파일 6개")
    }

    func testCountsAHardLinkedFileOnce() throws {
        try fm.linkItem(at: home.appendingPathComponent("A/x"), to: home.appendingPathComponent("B/x-again"))
        var issues: [String] = []
        let rows = rows(issues: &issues)

        XCTAssertEqual(rows[""]?.bytes, 77_824)
        XCTAssertEqual((rows["/A"]?.bytes ?? 0) + (rows["/B"]?.bytes ?? 0), 57_344 + 4_096)
    }

    func testMarksRowsWithUnreadablePartsAsIncomplete() throws {
        let locked = home.appendingPathComponent("B/locked")
        try write("B/locked/secret", 4_096)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        try XCTSkipIf(fm.isReadableFile(atPath: locked.path), "Running with privileges that ignore permissions")
        var issues: [String] = []
        let rows = rows(issues: &issues)

        XCTAssertEqual(issues, [locked.path])
        XCTAssertEqual(rows["/B"]?.complete, false)
        XCTAssertEqual(rows[""]?.complete, false)
        XCTAssertEqual(rows["/A"]?.complete, true)
        XCTAssertEqual(rows["/A"]?.bytes, 57_344)
    }
}
