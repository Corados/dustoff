import XCTest
@testable import Dustoff

/// 한국어가 아닌 Mac에서는 화면 문구와 날짜·크기 표기가 영어로 나온다.
final class LanguageTests: XCTestCase {
    func testEnglishMacsGetEnglishLabelsAndFormats() {
        XCTAssertEqual(appLanguage, .korean, "테스트는 한국어로 돈다")
        appLanguage = .english
        defer { appLanguage = .korean }

        XCTAssertEqual(Dustoff.Category.files.title, "Files")
        XCTAssertEqual(Dustoff.Category.kept.title, "Kept")
        XCTAssertEqual(changeText(.bytes(0)), "No change")
        XCTAssertEqual(agoText(nil), "Unknown")
        XCTAssertEqual(sizeText(2_130_000_000), "2.13 GB")
        XCTAssertEqual(Trash.Refusal.running.message, "The app is running.")
    }
}
