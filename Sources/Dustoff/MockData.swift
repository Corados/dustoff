import Foundation

/// --snapshot 디자인 캡처 전용 예시.
enum MockData {
    private static let home = NSHomeDirectory()
    private static let sample = L("예시 · ", "Sample · ")
    /// 예시 촬영 원본 폴더. 화면과 대화 예시가 같은 이름을 쓴다.
    static let shoot = L("Documents/2023-촬영원본", "Documents/2023-shoot-raw")
    private static func gb(_ value: Double) -> Int64 { Int64(value * 1_000_000_000) }
    private static func daysAgo(_ days: Int) -> Date { Date.now.addingTimeInterval(-Double(days) * 86_400) }

    private static let nameOnly = L("이름만 일치", "Name match only")
    private static let shared = L("다른 앱과 공유될 수 있음", "May be shared with other apps")
    private static let data = L("앱 데이터일 수 있음", "May hold app data")

    private static func app(
        _ name: String, _ days: Int?, _ bundle: Double, _ related: [(String, Double, String?)]
    ) -> Item {
        var paths = [PathEntry(path: "/Applications/\(name).app", bytes: gb(bundle))]
        for (sub, size, caution) in related {
            let holdsData = sub.hasPrefix("Application Support/") || sub.hasPrefix("Containers/")
            paths.append(PathEntry(path: "\(home)/Library/\(sub)", bytes: gb(size), caution: caution ?? (holdsData ? data : nil)))
        }
        return Item(category: .apps, name: sample + name, lastDate: days.map(daysAgo),
                    spotlightDate: days.map(daysAgo), paths: paths)
    }

    private static func folder(_ sub: String, _ days: Int, _ size: Double, regenerable: Bool) -> Item {
        Item(
            category: .folders, name: sample + "~/\(sub)", lastDate: daysAgo(days),
            paths: [PathEntry(path: "\(home)/\(sub)", bytes: gb(size), caution: regenerable ? nil : L("원본일 수 있음", "May be an original"))],
            regenerable: regenerable)
    }

    static let items: [Item] = [
        app("Sample Containers", 160, 2.13, [
            ("Containers/com.docker.docker", 18.37, nil),
            ("Group Containers/group.com.docker", 0.94, shared),
            ("Caches/com.docker.docker", 0.31, nil),
        ]),
        app("League of Legends", 400, 21.04, [("Application Support/Riot Games", 0.42, nameOnly)]),
        app("Sample IDE", 240, 2.87, [
            ("Caches/Google/AndroidStudio2026.1", 2.61, nil),
            ("Application Support/Google/AndroidStudio2026.1", 1.76, nil),
            ("Android/sdk", 14.18, nameOnly),
        ]),
        app("IntelliJ IDEA", 120, 3.42, [
            ("Caches/JetBrains/IntelliJIdea2026.2", 5.08, nil),
            ("Application Support/JetBrains", 1.23, shared),
        ]),
        app("Evoto", 200, 1.92, [("Application Support/Evoto", 6.27, nil)]),
        app("Sample 3D", 310, 1.34, [("Application Support/Sample 3D", 4.71, nil)]),
        app("CLO", 500, 3.18, [("Application Support/CLO", 1.12, nil)]),
        app("iMovie", nil, 3.66, [("Containers/com.apple.iMovieApp", 0.13, nil)]),
        app("GarageBand", nil, 1.07, [("Containers/com.apple.garageband10", 0.21, nil)]),
        app("4K Video Downloader+", 95, 0.41, [("Application Support/4kdownload.com", 0.18, nil)]),
        app("Google Chrome", 0, 1.21, [("Application Support/Google/Chrome", 6.83, nil)]),
        app("Visual Studio Code", 1, 0.62, [("Application Support/Code", 3.29, nil)]),
        app("Slack 2", 0, 0.48, [("Application Support/Slack", 1.94, nil)]),
        app("Obsidian", 3, 0.43, [("Application Support/obsidian", 0.31, nil)]),

        folder(shoot, 610, 22.41, regenerable: false),
        folder(L("Movies/화면 기록", "Movies/Screen Recordings"), 380, 9.63, regenerable: false),
        folder("Downloads/dataset-backup", 270, 5.24, regenerable: false),
        folder("Projects/old-shop/node_modules", 430, 3.79, regenerable: true),
        folder("Projects/ml-test/.venv", 150, 2.36, regenerable: true),
        folder("Projects/dashboard", 12, 1.63, regenerable: false),

        file(L("Movies/촬영본_최종.mov", "Movies/final-cut.mov"), 3, 18.42),
        file(shoot + "/A001_C014.mov", 610, 9.81),
        file("Downloads/Xcode_15.dmg", 330, 7.12, installer: true),
        file("Downloads/dataset-v2.tar.gz", 41, 4.37),
        file(L("Desktop/백업/사진 보관함.zip", "Desktop/Backup/Photos.zip"), 205, 2.94),
        file("Downloads/Sample 3D-4.2.dmg", 120, 0.38, installer: true),

        leftover("com.example.oldgame", 420, [("Application Support", 6.82), ("Caches", 1.14), ("Preferences", 0.001)]),
        leftover("net.example.syncer", 260, [("Containers", 0.74), ("Group Containers", 0.21)]),
    ]

    private static func file(_ sub: String, _ days: Int, _ size: Double, installer: Bool = false) -> Item {
        Item(category: .files, name: sample + "~/\(sub)", lastDate: daysAgo(days),
             paths: [PathEntry(path: "\(home)/\(sub)", bytes: gb(size),
                               caution: installer ? L("다시 받을 수 있는지 확인하세요", "Check you can download it again") : L("원본일 수 있음", "May be an original"))],
             regenerable: installer)
    }

    private static func leftover(_ id: String, _ days: Int, _ places: [(String, Double)]) -> Item {
        Item(category: .leftovers, name: id, lastDate: daysAgo(days),
             paths: places.map { PathEntry(path: "\(home)/Library/\($0.0)/\(id)", bytes: gb($0.1), caution: Leftovers.caution) },
             stableID: "leftover:" + id)
    }

    /// 지난 스캔 때의 모습. 지금과 비교해 변화량을 보여주려고 몇 개를 줄이거나 뺀다.
    static var earlierItems: [Item] {
        items.filter { !$0.name.hasSuffix("dataset-v2.tar.gz") && !$0.name.hasSuffix("Evoto") }.map { item in
            var item = item
            let last = item.paths.count - 1
            if item.name.hasSuffix("Sample Containers") || item.name.hasSuffix("Google Chrome") {
                item.paths[last] = PathEntry(path: item.paths[last].path, bytes: item.paths[last].bytes - gb(1.26))
            }
            return item
        }
    }

    /// "AI 도구 저장공간" 예시. 검증된 캐시 둘과, 용량만 보여주는 위치들.
    static var aiItems: [Item] {
        [(AIStorage.Cache(tool: .claude, folder: "Cache"), 1.35, 1), (AIStorage.Cache(tool: .claude, folder: "GPUCache"), 0.006, 1)].map { cache, size, days in
            Item(category: .aiStorage, name: sample + cache.name, lastDate: daysAgo(days),
                 paths: [PathEntry(path: AIStorage.path(home, cache.components), bytes: gb(size), caution: cache.caution)], regenerable: true)
        }
    }

    static var aiRows: [AIStorage.Row] {
        let codex = AIStorage.Cache(tool: .codex, folder: "Code Cache")
        return [
            AIStorage.Row(name: sample + L("Ollama 모델", "Ollama models"), path: home + "/.ollama/models", measure: .bytes(gb(25.8)),
                          reason: L("오프라인 작업이나 다른 프로젝트가 쓰는 모델일 수 있고, 직접 만든 모델은 다시 받을 수 없어 Dustoff에서 옮기지 않습니다.",
                                    "Offline work or other projects may depend on these models, and models you built cannot be downloaded again, so Dustoff doesn't move them.")),
            AIStorage.Row(name: sample + L("Claude 작업용 가상 머신", "Claude virtual machine"), path: home + "/Library/Application Support/Claude/vm_bundles",
                          measure: .bytes(gb(18.4)),
                          reason: L("Claude 작업용 가상 디스크가 포함되어 있어 Dustoff에서 옮기지 않습니다.", "It contains the virtual disk Claude works in, so Dustoff doesn't move it.")),
            AIStorage.Row(name: sample + L("Hugging Face Hub 저장소", "Hugging Face Hub storage"), path: home + "/.cache/huggingface/hub", measure: .unreadable,
                          reason: L("모델과 데이터셋, 함께 쓰는 파일이 섞여 있고 다른 프로젝트가 쓸 수 있어 Dustoff에서 옮기지 않습니다.",
                                    "It mixes models, datasets and shared files that other projects may use, so Dustoff doesn't move it.")),
            AIStorage.Row(name: sample + codex.name, path: AIStorage.path(home, codex.components), measure: .bytes(gb(0.0008)),
                          reason: AIStorage.Hold.unverified.reason(.codex), caution: codex.caution),
        ]
    }

    static let usage: [UsageRow] = [
        ("", 412.6), ("/Library", 148.3), ("/Library/Application Support", 61.2), ("/Library/Containers", 44.9),
        ("/Library/Developer", 23.4), ("/Desktop", 96.7), ("/Desktop/github", 71.5), ("/Movies", 58.1),
        ("/Downloads", 41.2), ("/Documents", 36.8), ("/" + shoot, 22.4), ("/.ollama", 19.6), ("/Pictures", 9.3),
    ].map { UsageRow(path: home + $0.0, bytes: gb($0.1), complete: $0.0 != "/Pictures") }

    static var earlierUsage: [UsageRow] {
        usage.filter { !$0.path.hasSuffix("/.ollama") }.map { row in
            let grown: [String: Double] = ["": 31.7, "/Downloads": 8.2, "/Library": 3.9, "/Library/Containers": 3.9, "/Movies": 18.4]
            return UsageRow(path: row.path, bytes: row.bytes - gb(grown[String(row.path.dropFirst(home.count))] ?? 0),
                            complete: row.complete)
        }
    }
}
