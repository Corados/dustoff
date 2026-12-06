import Foundation
import XCTest
@testable import Dustoff

/// 임시 폴더에 만든 가짜 Library만 본다.
final class LeftoversTests: XCTestCase {
    private let fm = FileManager.default
    private var library: URL!
    private let old = Date(timeIntervalSinceNow: -200 * 86_400)

    override func setUpWithError() throws {
        library = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("Library")
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: library.deletingLastPathComponent())
    }

    @discardableResult private func write(_ relative: String, date: Date? = nil) throws -> URL {
        let file = library.appendingPathComponent(relative)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 3, count: 8_192).write(to: file)
        try fm.setAttributes([.modificationDate: date ?? old], ofItemAtPath: file.path)
        return file
    }

    private func scan(installed: Set<String>) -> [Item] {
        Leftovers.items(library: library, installed: installed) { XCTFail("unexpected issue: \($0)") }
    }

    func testGroupsEveryPathOfAnIdentifierNoInstalledAppClaims() throws {
        let cache = try write("Caches/com.gone.editor/blob").deletingLastPathComponent()
        let prefs = try write("Preferences/com.gone.editor.plist")
        let state = try write("Saved Application State/com.gone.editor.savedState/windows").deletingLastPathComponent()
        let group = try write("Group Containers/ABCDE12345.group.com.gone.editor/db", date: old.addingTimeInterval(86_400))
            .deletingLastPathComponent()

        let items = scan(installed: ["com.other.app"])

        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.category, .leftovers)
        XCTAssertEqual(item.name, "com.gone.editor")
        XCTAssertEqual(item.id, "leftover:com.gone.editor")
        XCTAssertEqual(Set(item.paths.map(\.path)), [cache.path, prefs.path, state.path, group.path])
        XCTAssertEqual(item.total, 8_192 * 4)
        XCTAssertEqual(try XCTUnwrap(item.lastDate).timeIntervalSince1970,
                       old.addingTimeInterval(86_400).timeIntervalSince1970, accuracy: 0.01)
        for entry in item.paths {
            XCTAssertNotNil(entry.caution, "\(entry.path): 주인을 확신할 수 없으므로 전부 직접 골라야 한다")
            XCTAssertEqual(entry.fileID, FileID(entry.path))
            XCTAssertFalse(entry.included)
        }
        XCTAssertEqual(item.selection, .none)
    }

    func testLeavesOutAnythingAnInstalledAppOrItsDeveloperMayOwn() throws {
        try write("Caches/com.installed.app/blob")
        try write("Caches/com.installed.updater/blob")
        try write("Containers/com.Installed.app.ShareExtension/Data/x")
        try write("Group Containers/group.com.installed.shared/x")
        try write("Group Containers/ABCDE12345.com.installed.app/x")
        try write("Preferences/com.installed.app.plist")

        XCTAssertTrue(scan(installed: ["com.Installed.App"]).isEmpty)
        XCTAssertEqual(scan(installed: []).count, 4, "설치된 앱이 없으면 같은 항목들이 후보가 된다")
    }

    func testReadsTheIdentifierWhateverOrderTheGroupAndTeamPrefixesComeIn() {
        for name in ["com.gone.editor", "group.com.gone.editor", "ABCDE12345.com.gone.editor",
                     "ABCDE12345.group.com.gone.editor", "group.ABCDE12345.com.gone.editor"] {
            XCTAssertEqual(Leftovers.identifier(name, domain: "Group Containers"), "com.gone.editor", name)
        }
        XCTAssertEqual(Leftovers.identifier("com.gone.editor.plist", domain: "Preferences"), "com.gone.editor")
        XCTAssertNil(Leftovers.identifier("com.gone.editor", domain: "Preferences"), "설정 파일이 아닌 것은 보지 않는다")
        XCTAssertNil(Leftovers.identifier("ABCDE12345.Office", domain: "Group Containers"), "접두사를 떼면 번들 ID 모양이 아니다")
    }

    func testLeavesOutAppleSystemAndNamesThatAreNotIdentifiers() throws {
        try write("Caches/com.apple.Safari/blob")
        try write("Group Containers/group.com.apple.notes/x")
        try write("Group Containers/groups.com.apple.podcasts/x")
        try write("Containers/com.apple.mail/Data/x")
        try write("Application Support/Blizzard/settings")
        try write("Caches/Google/blob")
        try write("Caches/two.parts/blob")
        try write("Preferences/ByHost/com.gone.editor.plist")
        try write("Mail/com.gone.mailer/x")
        let target = try write("Elsewhere/real/x").deletingLastPathComponent()
        try fm.createDirectory(at: library.appendingPathComponent("Caches"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: library.appendingPathComponent("Caches/com.gone.linked"), withDestinationURL: target)

        XCTAssertEqual(scan(installed: ["com.other.app"]).map(\.name), [])
    }
}
