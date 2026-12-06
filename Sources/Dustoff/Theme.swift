import SwiftUI

// 색은 60-30-10으로 쓴다.
// 60% 기본 면, 30% 보조 면(사이드바는 시스템 재질), 10% 강조색.
// 강조색은 Assets.xcassets의 AccentColor 하나이고 코드에서는 `.tint`로만 쓴다.
// 그래야 버튼, 체크박스, 선택된 행, 용량 막대가 항상 같은 색이 된다.
enum Surface {
    /// 목록과 요약이 놓이는 기본 면.
    static let base = Color(nsColor: .textBackgroundColor)
    /// 상세 패널과 하단 바의 보조 면. 기본 면에서 명도만 한 단계 다르다.
    static let secondary = Color(light: 0xF5F5F5, dark: 0x282828)
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            NSColor(Color(hex: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light))
        })
    }

    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255)
    }
}

enum AppLanguage { case korean, english }

/// 화면 언어. 선호 언어 목록에 한국어가 있으면 한국어, 없으면 영어다.
/// 시스템 설정의 앱별 언어나 `-AppleLanguages "(en)"` 실행 인자로 바꿀 수 있다.
/// 테스트는 한국어 문구로 쓰여 있어 어느 Mac에서든 한국어로 돈다.
var appLanguage: AppLanguage = NSClassFromString("XCTestCase") != nil || Locale.preferredLanguages.contains { $0.hasPrefix("ko") }
    ? .korean : .english

/// 화면 문구 한 쌍에서 지금 언어의 것을 고른다.
func L(_ korean: String, _ english: String) -> String { appLanguage == .korean ? korean : english }

private var korean: Locale { Locale(identifier: appLanguage == .korean ? "ko_KR" : "en_US") }

func sizeText(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file).locale(korean))
}

func agoText(_ date: Date?) -> String {
    guard let date else { return L("알 수 없음", "Unknown") }
    return date.formatted(Date.RelativeFormatStyle(presentation: .numeric, unitsStyle: .wide, locale: korean))
}

/// "2025. 4. 5."처럼 날짜만, 또는 시각까지.
func dateText(_ date: Date?, time: Date.FormatStyle.TimeStyle = .omitted) -> String {
    date?.formatted(Date.FormatStyle(date: .numeric, time: time, locale: korean)) ?? L("알 수 없음", "Unknown")
}

/// 스캔한 날을 "12월 1일"처럼 짧게.
func dayText(_ date: Date) -> String {
    date.formatted(.dateTime.month().day().locale(korean))
}

/// 기준 스캔과 비교한 변화. 비교할 기준이 없으면 빈칸이다.
func changeText(_ change: Item.Change?) -> String {
    switch change {
    case nil: ""
    case .new: L("새로 표시", "New")
    case .incomparable: L("비교 불가", "Not comparable")
    case .bytes(0): L("변화 없음", "No change")
    case .bytes(let delta): (delta > 0 ? "+" : "−") + sizeText(abs(delta))
    }
}

/// 이름에 든 제어 문자를 눈에 보이게 바꾼다. 줄바꿈이나 글자 방향을 뒤집는 문자로
/// 경로를 다른 것처럼 보이게 만드는 속임수를 막으려는 것이다.
func visible(_ text: String) -> String {
    var shown = ""
    for scalar in text.unicodeScalars {
        let hidden = scalar.properties.generalCategory == .control
            || (0x200B...0x200F).contains(scalar.value) && scalar.value != 0x200C && scalar.value != 0x200D
            || (0x202A...0x202E).contains(scalar.value) || (0x2060...0x2069).contains(scalar.value) || scalar.value == 0xFEFF
        if hidden {
            shown += "⟨U+" + String(scalar.value, radix: 16, uppercase: true).leftPadded(to: 4) + "⟩"
        } else {
            shown.unicodeScalars.append(scalar)
        }
    }
    return shown
}

private extension String {
    func leftPadded(to length: Int) -> String { String(repeating: "0", count: max(0, length - count)) + self }
}

func tildePath(_ path: String) -> String {
    visible((path as NSString).abbreviatingWithTildeInPath)
}
