import AppKit
import CoreServices
import Observation

/// 사이드바의 목적지. 앞의 넷은 항목(Item)의 범주이기도 하다.
enum Category: String, Hashable {
    case overview, apps, folders, files, leftovers, usage, kept

    /// 사이드바에 쓰는 이름.
    var title: String {
        switch self {
        case .overview: "전체 항목"
        case .apps: "앱"
        case .folders: "폴더"
        case .files: "파일"
        case .leftovers: "앱 없는 파일"
        case .usage: "용량 변화"
        case .kept: "계속 보관"
        }
    }
}

/// 스캔할 때 본 대상을 기억해 두었다가, 옮기는 순간에도 같은 것인지 대조한다.
struct FileID: Hashable {
    let device: Int32
    let inode: UInt64
    let kind: UInt16

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        kind = info.st_mode & S_IFMT
    }

    init?(_ path: String) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        self.init(info)
    }
}

struct PathEntry: Identifiable {
    let path: String
    let bytes: Int64
    var fileID: FileID?
    /// 안에 든 파일 중 가장 최근에 바뀐 날짜.
    var modified: Date?
    var linkedBytes: Int64 = 0
    var finderBytes: Int64 { bytes + linkedBytes }
    /// 여러 경로를 한 행에서 담을 때는 주의 경로를 검토 대기로 남긴다.
    var caution: String?
    var included = false
    var id: String { path }
}

struct Item: Identifiable {
    enum Selection { case none, partial, all }

    let category: Category
    let name: String
    /// 앱은 마지막 사용일, 폴더는 마지막 변경일. 기록이 없으면 nil.
    var lastDate: Date?
    var spotlightDate: Date?
    var relatedActivity: Date?
    var usageSource = "Spotlight"
    var bundleID: String?
    var protectedApp = false
    /// 첫 번째가 본체(앱 번들 또는 폴더 자신)다.
    var paths: [PathEntry]
    /// 폴더만 해당: 다시 받을 수 있는 종류인지.
    var regenerable = false
    var requestedFile = false
    /// 기준 스캔과 비교한 크기 변화. 비교할 기준이 없으면 nil.
    var change: Change?
    /// 본체 경로가 없는 항목(지운 앱의 남은 파일)이 쓰는 id.
    var stableID: String?

    enum Change: Equatable {
        case new, bytes(Int64), incomparable

        /// 많이 늘어난 순으로 정렬할 때 쓴다. 새로 나타난 것은 그 크기만큼 늘어난 셈이다.
        func sortKey(size: Int64) -> Int64 {
            switch self {
            case .new: size
            case .bytes(let delta): delta
            case .incomparable: 0
            }
        }
    }

    var id: String { stableID ?? paths[0].path }
    /// "계속 보관"을 기억하는 열쇠. 앱은 번들 ID라서 자리를 옮겨도 유지되고, 폴더와 파일은 그 경로다.
    var keepKey: String { category == .apps ? bundleID.map { "app:" + $0 } ?? id : id }
    var total: Int64 { paths.reduce(0) { $0 + $1.bytes } }
    var bundleBytes: Int64 { paths[0].bytes }
    var relatedBytes: Int64 { total - bundleBytes }
    var includedBytes: Int64 { paths.filter(\.included).reduce(0) { $0 + $1.bytes } }
    var lastSort: Date { lastDate ?? .distantPast }
    var changeSort: Int64 { change?.sortKey(size: total) ?? 0 }

    /// `.all`은 주의 표시가 없는 경로가 모두 담긴 상태다. 주의 경로는 상세에서 직접 골라야 담긴다.
    /// 주의 없는 경로가 하나도 없는 항목은 전부 골랐을 때만 `.all`이다.
    var selection: Selection {
        let plain = paths.filter { $0.caution == nil }
        if (plain.isEmpty ? paths : plain).allSatisfy(\.included) { return .all }
        return paths.contains(where: \.included) ? .partial : .none
    }

    /// 행의 체크박스를 눌렀을 때: 다 담겨 있으면 전부 빼고, 아니면 주의 표시가 없는 경로를 담는다.
    mutating func toggleSelection() {
        let clear = selection == .all
        for index in paths.indices {
            if clear {
                paths[index].included = false
            } else if paths[index].caution == nil {
                paths[index].included = true
            }
        }
    }
}

@MainActor @Observable final class Model {
    let volume: StorageVolume?
    var items: [Item] = []
    var category: Category? = .overview {
        didSet {
            if oldValue != category {
                clearFilter()
                highlightedRows.removeAll()
            }
        }
    }
    var thresholdDays = 90
    var highlightedRows = Set<Item.ID>()
    var focusedID: Item.ID? {
        get { highlightedRows.count == 1 ? highlightedRows.first : nil }
        set { highlightedRows = Set(newValue.map { [$0] } ?? []) }
    }
    var sortOrder = [KeyPathComparator(\Item.total, order: .reverse)]

    var isScanning = false
    /// 스캔이 어디까지 왔는지. 스캔 중이 아니거나 알 수 없으면 nil.
    var progress: ScanProgress?
    var showAllApps = false
    var refresh = 0
    var isExample = false
    /// 이보다 작은 항목은 목록에서 숨긴다.
    var minimumBytes: Int64 = 100_000_000
    /// "용량 변화" 화면의 행. 정리 대상이 아니다.
    var usage: [UsageRow] = []
    /// 앱 색인을 쓸 수 없어 "연결된 앱 없는 파일"을 판단하지 못했는지.
    var leftoversUnavailable = false
    /// 홈 폴더 전체를 나타내는 행. 경로가 가장 짧다.
    var usageHome: UsageRow? { usage.min { $0.path.count < $1.path.count } }

    /// 한 번 훑어서 함께 채워지는 범주의 묶음. 폴더와 큰 파일은 홈 폴더를 같이 훑는다.
    private func group(of category: Category?) -> [Category] {
        switch category {
        case .folders, .files: [.folders, .files]
        case .leftovers: [.leftovers]
        case .usage: [.usage]
        case .overview, .kept: []
        case .apps, nil: [.apps]
        }
    }

    private var scanGroup: [Category] { group(of: category) }

    private func key(for category: Category?) -> String {
        let lead = group(of: category).first
        return "\(lead?.rawValue ?? "none")/\(lead == .folders ? thresholdDays : 0)/\(refresh)"
    }

    /// 같은 조건에서 끝낸 스캔은 다시 실행하지 않는다.
    var scanKey: String { key(for: category) }

    private(set) var scanningGroup: Category?
    var inventoryKey: String { "\(thresholdDays)/\(refresh)" }

    var scanningVisibleList: Bool {
        guard isScanning else { return false }
        guard let scanningGroup else { return true }
        return category == .overview ? scanningGroup != .usage : scanGroup.contains(scanningGroup)
    }

    func scanAll(home: URL = FileManager.default.homeDirectoryForCurrentUser, roots: [URL]? = nil, indexed: Set<String>? = nil) async {
        if let volume {
            if volume.isMounted { await scan(home: volume.url, destination: .folders) }
            return
        }
        for destination in [Category.apps, .folders, .leftovers, .usage] {
            guard !Task.isCancelled else { return }
            await scan(home: home, roots: roots, indexed: indexed, destination: destination)
        }
    }

    /// 이 범주의 스캔이 지금 조건(기준 기간, 다시 스캔 요청)으로 끝나 있는지.
    func isScanned(_ category: Category) -> Bool {
        if category == .overview { return volume == nil ? [Category.apps, .folders, .leftovers].allSatisfy(isScanned) : isScanned(.files) }
        guard let lead = group(of: category).first else { return true }
        return isExample || finished[lead] == key(for: category)
    }

    /// 묶음마다 마지막으로 끝낸 스캔의 `scanKey`. 같으면 다시 훑지 않는다.
    private var finished: [Category: String] = [:]
    private var problems: [Category: [String]] = [:]
    /// 지금 보는 범주를 스캔하면서 읽지 못한 경로.
    var issues: [String] {
        if category == .overview { return Set([Category.apps, .folders, .leftovers].flatMap { problems[$0] ?? [] }).sorted() }
        return scanGroup.first.flatMap { problems[$0] } ?? []
    }

    private func eligible(_ item: Item) -> Bool {
        !item.protectedApp && (item.total >= minimumBytes || (item.category == .files && item.requestedFile)) && !isKept(item)
    }

    /// 보관한 것 자신, 보관한 폴더 안에 든 것, 보관한 것을 통째로 데려갈 상위 폴더.
    func isKept(_ item: Item) -> Bool {
        if kept[item.keepKey] != nil { return true }
        guard item.category == .folders || item.category == .files else { return false }
        let path = item.paths[0].path
        return kept.keys.contains { $0.hasPrefix("/") && ($0.hasPrefix(path + "/") || path.hasPrefix($0 + "/")) }
    }

    func all(_ category: Category) -> [Item] { items.filter { $0.category == category } }

    /// 기준 기간보다 오래된 것이 확인된 항목. 요약 숫자는 이것만 센다.
    func stale(_ category: Category) -> [Item] {
        all(category).filter { $0.lastDate != nil && canSelect($0) }
    }

    /// 날짜 기록이 없는 항목. 목록에는 "알 수 없음"으로 보여주되 요약 숫자에는 넣지 않는다.
    func unknown(_ category: Category) -> [Item] { all(category).filter { canSelect($0) && $0.lastDate == nil } }

    func listed(_ category: Category) -> [Item] { stale(category) + unknown(category) }
    func inventoryRows(_ category: Category) -> [Item] {
        if category == .overview { return items.filter { canSelect($0) && $0.total >= minimumBytes } }
        return listed(category).filter { $0.total >= minimumBytes }
    }

    var visible: [Item] {
        if let resultIDs {
            let matches = items.filter { resultIDs.contains($0.id) && canSelect($0) }.sorted(using: sortOrder)
            if fileQuery != nil && sortOrder == [KeyPathComparator(\Item.total, order: .reverse)] {
                return matches.sorted { FolderScan.FileKind(name: $0.id).rawValue < FolderScan.FileKind(name: $1.id).rawValue }
            }
            return matches
        }
        let rows = showAllApps && category == .apps ? all(.apps) : inventoryRows(category ?? .overview)
        return rows.sorted(using: sortOrder)
    }

    static func bytes(_ items: [Item], selectedOnly: Bool = false) -> Int64 {
        var counted = Set<String>()
        return items.flatMap(\.paths).reduce(0) { sum, entry in
            guard (!selectedOnly || entry.included), counted.insert(entry.path).inserted else { return sum }
            return sum + entry.bytes
        }
    }

    /// 기준 기간을 바꿔 목록에서 사라진 항목은 경로가 담겨 있어도 정리 대상에서 빠진다.
    var selected: [Item] {
        [Category.apps, .folders, .files, .leftovers].flatMap(listed).filter { $0.selection != .none }
    }

    /// 고른 경로. 같은 경로와, 함께 고른 폴더 안에 든 경로는 한 번만 센다.
    var selectedEntries: [PathEntry] {
        var seen = Set<String>()
        let entries = selected.flatMap { $0.paths.filter(\.included) }.filter { seen.insert($0.path).inserted }
        return entries.filter { !Self.hasAncestor(of: $0.path, in: seen) }
    }

    nonisolated static func hasAncestor(of path: String, in paths: Set<String>) -> Bool {
        var prefix = path[...]
        while let slash = prefix.lastIndex(of: "/"), slash != prefix.startIndex {
            prefix = prefix[..<slash]
            if paths.contains(String(prefix)) { return true }
        }
        return false
    }

    var selectedBytes: Int64 { selectedEntries.reduce(0) { $0 + $1.bytes } }

    private(set) var resultIDs: Set<String>?
    private(set) var fileQuery: FolderScan.FileQuery?
    private(set) var moreFileMatches = false
    private var reviewPaths = Set<String>()

    private var fileSearchID = UUID()
    private var fileIndex = FolderScan.FileIndex()
    private var movedSinceScan = Set<String>()

    func clearFilter() {
        fileSearchID = UUID()
        fileQuery = nil
        resultIDs = nil
        moreFileMatches = false
    }

    func showOverview() {
        clearFilter()
        category = .overview
        highlightedRows.removeAll()
    }

    func showMatches(_ matches: [Item], forReview: Bool = false) {
        guard !isConfirming else { return }
        let categories = Set(matches.map(\.category))
        category = categories.count == 1 ? categories.first : .overview
        clearFilter()
        resultIDs = Set(matches.map(\.id))
        if forReview { reviewPaths.formUnion(matches.filter { $0.category == .files }.map(\.id)) }
        focusedID = matches.first?.id
    }

    func findFiles(_ query: FolderScan.FileQuery, home: URL, isCurrent: () -> Bool = { true }) async -> Bool {
        guard !isConfirming, scanningGroup != .folders, volume?.isMounted != false else { return false }
        if let folder = query.folder, folder != volume?.url.path {
            let prefix = home.standardizedFileURL.path + "/"
            guard folder.hasPrefix(prefix),
                  folder.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
                    .allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }),
                  !kept.keys.contains(where: { folder == $0 || folder.hasPrefix($0 + "/") })
            else { return false }
        }
        if fileQuery == query {
            fileSearchID = UUID()
            category = .files
            return true
        }
        let id = UUID()
        let key = key(for: .files)
        fileSearchID = id
        var index = fileIndex
        if isExample {
            for item in all(.files) {
                let path = item.id as NSString
                index.directories[path.deletingLastPathComponent, default: []].append(.init(name: path.lastPathComponent,
                    bytes: item.total, modified: item.lastDate ?? .distantPast, fileID: item.paths[0].fileID, kind: .init(name: item.id)))
            }
        }
        let excluded = Set(kept.keys.filter { $0.hasPrefix("/") }).union(movedSinceScan)
        let worker = Task.detached(priority: .userInitiated) { [index] in index.page(query, home: home.path, excluding: excluded) }
        let matches = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, isCurrent(), fileSearchID == id, !isConfirming, scanningGroup != .folders, key == self.key(for: .files), volume?.isMounted != false else { return false }
        presentFiles(matches, query: query)
        return true
    }

    private func presentFiles(_ matches: [Item], query: FolderScan.FileQuery) {
        let existing = Set(items.map(\.id))
        let page = matches.prefix(FolderScan.FileQuery.limit)
        items += page.filter { !existing.contains($0.id) }
        category = .files
        fileQuery = query
        resultIDs = Set(page.map(\.id))
        moreFileMatches = matches.count > FolderScan.FileQuery.limit
        focusedID = visible.first?.id
    }

    var pendingFiles: [Item] {
        guard !reviewPaths.isEmpty else { return [] }
        return listed(.files).filter { reviewPaths.contains($0.id) && !$0.paths[0].included }
    }

    /// 검토 행은 체크 여부가 바뀌어도 같은 위치에 남는다.
    var reviewEntries: [PathEntry] {
        var rows: [String: PathEntry] = [:]
        for item in items where canSelect(item) {
            for entry in item.paths where entry.included || reviewPaths.contains(entry.path) {
                if var previous = rows[entry.path] {
                    previous.included = previous.included || entry.included
                    previous.caution = previous.caution ?? entry.caution
                    rows[entry.path] = previous
                } else { rows[entry.path] = entry }
            }
        }
        return rows.values.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func dismissReviewPath(_ path: String) {
        guard !isConfirming else { return }
        setReviewChecks([path], to: false)
        reviewPaths.remove(path)
    }

    func setReviewChecks(_ paths: Set<String>, to on: Bool) {
        guard !isConfirming, !paths.isEmpty else { return }
        var changed = Set<String>()
        for i in items.indices where canSelect(items[i]) {
            for j in items[i].paths.indices where paths.contains(items[i].paths[j].path) {
                changed.insert(items[i].paths[j].path)
                items[i].paths[j].included = on
            }
        }
        reviewPaths.formUnion(changed)
        assistantPicks.subtract(changed)
    }

    var visibleCheckState: Item.Selection {
        let rows = visible.filter(canSelect)
        let bulkRows = rows.filter { $0.paths.count == 1 || $0.paths.contains { $0.caution == nil } }
        if !bulkRows.isEmpty && bulkRows.allSatisfy({ $0.selection == .all }) { return .all }
        return rows.contains { $0.selection != .none } ? .partial : .none
    }

    func setRowChecks(_ ids: Set<Item.ID>, to on: Bool) {
        if on {
            addRowsToReview(ids)
        } else {
            let paths = visible.filter { ids.contains($0.id) && canSelect($0) }.flatMap { $0.paths.filter(\.included).map(\.path) }
            setReviewChecks(Set(paths), to: false)
        }
    }

    func addRowsToReview(_ ids: Set<Item.ID>) {
        guard !isConfirming else { return }
        let rows = visible.filter { ids.contains($0.id) && canSelect($0) }
        var toCheck = Set<String>()
        for row in rows {
            for entry in row.paths {
                if row.paths.count == 1 || entry.caution == nil {
                    toCheck.insert(entry.path)
                } else {
                    // 한 행 안에 숨은 주의 경로는 검토 목록에 펼쳐 직접 확인하게 한다.
                    reviewPaths.insert(entry.path)
                }
            }
        }
        setReviewChecks(toCheck, to: true)
    }

    var focused: Item? { visible.first { $0.id == focusedID } }

    func index(of id: Item.ID) -> Int? { items.firstIndex { $0.id == id } }

    func canSelect(_ item: Item) -> Bool {
        guard eligible(item) else { return false }
        // 큰 파일은 오래됐는지와 상관없이 보여준다.
        if item.category == .files { return true }
        let cutoff = Date.now.addingTimeInterval(-Double(thresholdDays) * 86_400)
        if let activity = item.relatedActivity, activity >= cutoff { return false }
        return item.lastDate.map { $0 < cutoff } ?? true
    }

    // MARK: AI가 대신 체크할 때

    /// AI가 체크를 바꾸려 할 때 거절하는 이유.
    enum AssistantRefusal: Equatable {
        case unknown, blocked, caution(String), carriesCaution, notYours, confirming
    }

    /// AI가 체크한 경로. 화면과 확인 창에 "AI가 선택"으로 표시하고, AI는 이것만 다시 풀 수 있다.
    private(set) var assistantPicks: Set<String> = []
    /// 사람이 확인 창을 보고 있는 동안에는 AI가 선택을 바꾸지 못한다.
    var isConfirming = false

    /// AI가 이 경로를 체크할 수 없는 이유. 체크해도 되면 nil.
    /// AI는 사람이 행 체크로 담을 수 있는 경로만 담을 수 있다. 주의가 붙은 경로와,
    /// 옮기면 주의 경로까지 딸려 가는 폴더는 사람이 상세에서 직접 골라야 한다.
    func assistantRefusal(for path: String) -> AssistantRefusal? {
        guard !isConfirming else { return .confirming }
        // 같은 경로가 여러 항목에 있으면 가장 엄격한 쪽을 따른다.
        let owners = items.filter { $0.paths.contains { $0.path == path } }
        guard !owners.isEmpty else { return .unknown }
        guard owners.allSatisfy(canSelect) else { return .blocked }
        if volume != nil { return .caution("외장 저장 장치의 원본일 수 있음") }
        if let caution = owners.flatMap(\.paths).first(where: { $0.path == path && $0.caution != nil })?.caution {
            return .caution(caution)
        }
        let carriesCaution = items.contains { $0.paths.contains { $0.caution != nil && $0.path.hasPrefix(path + "/") } }
        return carriesCaution ? .carriesCaution : nil
    }

    /// AI가 체크하거나 푼다. 풀 수 있는 것은 AI가 체크한 경로뿐이다.
    func assistantSelect(_ path: String, _ on: Bool) -> AssistantRefusal? {
        if on {
            if let refusal = assistantRefusal(for: path) { return refusal }
            assistantPicks.insert(path)
        } else {
            guard !isConfirming else { return .confirming }
            guard items.contains(where: { $0.paths.contains { $0.path == path } }) else { return .unknown }
            guard assistantPicks.remove(path) != nil else { return .notYours }
        }
        for item in items.indices {
            for entry in items[item].paths.indices where items[item].paths[entry].path == path {
                items[item].paths[entry].included = on
            }
        }
        return nil
    }

    /// 사람이 상세에서 체크를 바꿨다. 그 경로는 더는 AI가 고른 것이 아니다.
    func personSet(_ path: String, in id: Item.ID, to on: Bool) {
        guard let item = index(of: id), canSelect(items[item]), items[item].paths.contains(where: { $0.path == path }) else { return }
        setReviewChecks([path], to: on)
    }

    /// 체크가 풀렸거나 목록에서 사라진 경로를 AI의 선택 기록에서 지운다.
    func unselectPath(_ path: String) {
        guard !isConfirming else { return }
        for item in selected where item.paths.contains(where: { $0.path == path }) {
            personSet(path, in: item.id, to: false)
        }
    }

    private func forgetStalePicks() {
        let ticked = Set(items.flatMap { $0.paths.filter(\.included).map(\.path) })
        assistantPicks.formIntersection(ticked)
    }

    func toggle(_ id: Item.ID) {
        guard !isConfirming, let index = index(of: id), canSelect(items[index]) else { return }
        if items[index].paths.count == 1 {
            let entry = items[index].paths[0]
            setReviewChecks([entry.path], to: !entry.included)
            return
        }
        let before = items[index].selection
        reviewPaths.formUnion(items[index].paths.map(\.path))
        items[index].toggleSelection()
        assistantPicks.subtract(items[index].paths.map(\.path))
        // 주의가 붙은 경로뿐이면 행 체크로는 담기지 않는다. 직접 고를 수 있게 그 항목의 경로를 보여준다.
        if items[index].selection == before {
            focusedID = id
        }
    }

    private var activations: [String: Date] {
        defaults.dictionary(forKey: AppUsage.activationKey) as? [String: Date] ?? [:]
    }

    func recordActivation(of path: String, now: Date = .now) {
        guard !isExample, path.hasSuffix(".app"),
              path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/") else { return }
        var dates = activations
        dates[path] = now
        defaults.set(dates, forKey: AppUsage.activationKey)
        guard let index = index(of: path) else { return }
        let reports = defaults.dictionary(forKey: AppUsage.reportKey) as? [String: Date]
        AppUsage.update(&items[index], report: reports?[path], running: false, activation: now, now: now)
        for i in items[index].paths.indices { items[index].paths[i].included = false }
    }

    func reportUse(for id: String, on day: Date = .now, now: Date = .now) {
        guard let index = index(of: id), items[index].category == .apps else { return }
        var reports = defaults.dictionary(forKey: AppUsage.reportKey) as? [String: Date] ?? [:]
        let date = Calendar.current.startOfDay(for: day)
        guard date <= now else { return }
        reports[id] = date
        defaults.set(reports, forKey: AppUsage.reportKey)
        AppUsage.update(&items[index], report: reports[id], running: AppUsage.running(id), activation: activations[id], now: now)
        for path in items[index].paths.indices { items[index].paths[path].included = false }
    }

    func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser,
              roots: [URL]? = nil, indexed: Set<String>? = nil, destination: Category? = nil) async {
        let target = destination ?? category ?? .overview
        if target == .overview {
            await scanAll(home: home, roots: roots, indexed: indexed)
            return
        }
        let group = group(of: target)
        let key = key(for: target)
        guard !Task.isCancelled, let lead = group.first, !isExample, finished[lead] != key else { return }
        isScanning = true
        scanningGroup = lead
        let id = UUID()
        scanID = id
        if lead == .folders { fileIndex = FolderScan.FileIndex() }
        items.removeAll { group.contains($0.category) }
        reviewPaths.formIntersection(items.flatMap { $0.paths.map(\.path) })
        if group.contains(.files), fileQuery != nil { clearFilter() }
        forgetStalePicks()
        if lead == .usage { usage = [] }
        problems[lead] = []
        if let focusedID, !items.contains(where: { $0.id == focusedID }) { self.focusedID = nil }
        progress = nil
        let days = thresholdDays
        let minimumBytes = minimumBytes
        let reports = defaults.dictionary(forKey: AppUsage.reportKey) as? [String: Date] ?? [:]
        let seenFolders = Snapshots.ids(prefix: "folders/", defaults: defaults)
        let library = home.appending(path: "Library")
        let roots = roots ?? [URL(filePath: "/Applications"), home.appending(path: "Applications")]
        let worker = Task.detached(priority: .utility) { () -> [String] in
            var unread = Set<String>()
            let issue: (String) -> Void = { unread.insert($0) }
            // 끝난 뒤에 늦게 도착한 알림이 진행 표시를 되살리지 않게, 이 스캔이 아직 도는 중일 때만 반영한다.
            let report: (ScanProgress) -> Void = { step in
                Task { @MainActor in if self.scanID == id, self.isScanning { self.progress = step } }
            }
            switch lead {
            case .folders:
                let inventory = FolderScan.inventory(home: home, days: days, minimumBytes: minimumBytes, issue: issue, progress: report)
                guard !Task.isCancelled else { return [] }
                await MainActor.run {
                    guard self.scanID == id else { return }
                    self.fileIndex = inventory.index
                    self.movedSinceScan.removeAll()
                    self.items += inventory.items
                    self.forgetStalePicks()
                }
            case .leftovers:
                // 앱 색인이 비어 있으면 무엇이 설치돼 있는지 알 수 없으므로 판단하지 않는다.
                let known = indexed ?? AppInventory.indexedIdentifiers()
                let apps = known.isEmpty ? [] : AppInventory.urls(roots: roots, issue: issue)
                let installed = known.union(apps.compactMap(AppInventory.identifier))
                let found = known.isEmpty ? [] : Leftovers.items(library: library, installed: installed, issue: issue)
                await MainActor.run {
                    guard self.scanID == id else { return }
                    self.leftoversUnavailable = known.isEmpty
                    // Spotlight가 놓친 앱도 LaunchServices는 알 수 있다.
                    self.items += found.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.name) == nil }
                }
            case .usage:
                let rows = DiskUsage.rows(home: home, extra: seenFolders, minimumBytes: minimumBytes, issue: issue, progress: report)
                await MainActor.run { if self.scanID == id { self.usage = rows } }
            default:
                let urls = AppInventory.urls(roots: roots, issue: issue)
                for (index, app) in urls.enumerated() {
                    if Task.isCancelled { break }
                    report(ScanProgress(done: index, total: urls.count, current: app.deletingPathExtension().lastPathComponent))
                    let paths = AppInventory.paths(for: app, library: library, issue: issue)
                    let date = AppUsage.spotlight(app)
                    let identifier = AppInventory.identifier(app)
                    let activity = AppUsage.activity(identifier: identifier, home: home)
                    await MainActor.run {
                        guard self.scanID == id else { return }
                        if !paths.isEmpty {
                            var item = Item(category: .apps, name: app.deletingPathExtension().lastPathComponent,
                                            lastDate: date, spotlightDate: date, relatedActivity: activity, bundleID: identifier, paths: paths)
                            AppUsage.update(&item, report: reports[item.id], running: AppUsage.running(item.id), activation: self.activations[item.id])
                            if identifier?.hasPrefix("com.apple.") == true { item.protectedApp = true }
                            self.items.append(item)
                        }
                    }
                }
            }
            return unread.sorted()
        }
        let unread = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard scanID == id else { return }
        problems[lead] = unread
        isScanning = false
        scanningGroup = nil
        progress = nil
        guard !Task.isCancelled else { return }
        finished[lead] = key
        if lead == .apps { cautionSharedFiles() }
        if volume == nil {
            if lead == .usage { recordUsageSnapshot() } else { group.forEach { recordSnapshot(of: $0) } }
        }
    }

    /// 같은 번들 ID의 앱이 둘 이상이면 관련 파일을 서로 함께 쓰므로, 행 체크로는 담기지 않게 한다.
    private func cautionSharedFiles() {
        let copies = Dictionary(grouping: all(.apps).compactMap(\.bundleID), by: { $0 }).filter { $0.value.count > 1 }
        for index in items.indices where items[index].category == .apps && copies[items[index].bundleID ?? ""] != nil {
            for path in items[index].paths.indices.dropFirst() where items[index].paths[path].caution == nil {
                items[index].paths[path].caution = "같은 앱의 다른 설치본이 쓸 수 있음"
            }
        }
    }

    private var scanID: UUID?

    // MARK: 휴지통

    struct MoveResult {
        var moved: [Trash.Moved] = []
        var failed: [Trash.Failure] = []
        var bytes: Int64 = 0
        /// 되돌리기를 시도한 결과인지. 이때 `failed`는 되돌리지 못한 경로다.
        var undone = false
    }

    /// 방금 한 이동의 결과. 하단에 보여주고 되돌리기에 쓴다.
    var lastMove: MoveResult?

    @discardableResult
    func trashSelected(expecting confirmed: Set<String>? = nil, home: String = NSHomeDirectory(),
                       mover: (URL) throws -> URL? = Trash.systemTrash) -> Bool {
        // 예시 화면은 실제 경로를 흉내 내므로 어떤 경우에도 옮기지 않는다.
        guard !isExample else { return false }
        // 확인 창을 연 뒤에 선택이 달라졌으면 옮기지 않는다. 화면이 새 목록으로 다시 확인받는다.
        if let confirmed, Set(selectedEntries.map(\.path)) != confirmed { return false }
        // 합계와 확인 시트에 보인 바로 그 경로 목록만 옮긴다.
        let sizes = Dictionary(selectedEntries.map { ($0.path, $0.bytes) }, uniquingKeysWith: { first, _ in first })
        let homeURL = volume?.url ?? URL(fileURLWithPath: home, isDirectory: true)
        let groups = selected.map { item in
            Trash.Group(targets: item.paths.filter { $0.included && sizes[$0.path] != nil }.map { target($0, in: item, home: homeURL) },
                        app: item.category == .apps ? item.paths[0].path : nil)
        }
        let outcome = Trash.move(groups, home: home, volume: volume, isRunning: { AppUsage.running($0) }, mover: mover)
        let gone = outcome.moved.map(\.original)
        if !gone.isEmpty {
            movedSinceScan.formUnion(gone)
            fileSearchID = UUID()
        }
        func isGone(_ path: String) -> Bool { gone.contains { path == $0 || path.hasPrefix($0 + "/") } }
        items = items.compactMap { item in
            var item = item
            let appGone = item.category == .apps && isGone(item.paths[0].path)
            item.paths.removeAll { isGone($0.path) }
            if appGone || item.paths.isEmpty { return nil }
            // 실패한 경로를 실수로 다시 누르지 않게 선택을 비운다.
            for index in item.paths.indices { item.paths[index].included = false }
            return item
        }
        reviewPaths = reviewPaths.filter { !isGone($0) }
        forgetStalePicks()
        lastMove = MoveResult(moved: outcome.moved, failed: outcome.failed,
                              bytes: gone.reduce(0) { $0 + (sizes[$1] ?? 0) })
        return true
    }

    /// 옮기기 직전에, 스캔한 뒤 달라졌는지를 범주에 맞게 다시 확인하도록 한다.
    // ponytail: 이 확인(폴더 다시 훑기)은 메인 스레드에서 돈다. 아주 큰 폴더에서 화면이 멈추면 백그라운드로 옮길 것.
    private func target(_ entry: PathEntry, in item: Item, home: URL) -> Trash.Target {
        var target = Trash.Target(path: entry.path, fileID: entry.fileID)
        switch item.category {
        case .folders, .files:
            // 오래됐다는 판단의 근거(크기와 최근 변경일)가 그대로인지 본다.
            let scanned = FolderScan.Fingerprint(bytes: entry.bytes, newest: item.lastDate)
            target.changed = { FolderScan.fingerprint(of: entry.path, home: home) != scanned }
        case .apps where entry.path == item.paths[0].path:
            target.changed = { AppInventory.identifier(URL(fileURLWithPath: entry.path)) != item.bundleID }
        default:
            // 앱이 남긴 파일: 스캔한 뒤에 무언가 이곳에 썼다면 그 사이 쓰였다는 뜻이다.
            target.changed = {
                AppInventory.measure(URL(fileURLWithPath: entry.path), issue: { _ in })?.modified != entry.modified
            }
        }
        return target
    }

    func undoLastMove() {
        guard let move = lastMove else { return }
        let failures = Trash.restore(move.moved, volume: volume)
        lastMove = failures.isEmpty ? nil : MoveResult(failed: failures, undone: true)
        clearFilter()
        refresh += 1
    }

    // MARK: 계속 보관

    static let keptKey = "DustoffKept"
    let defaults: UserDefaults
    /// "계속 보관"으로 표시한 항목의 id와 이름. 검토 목록과 합계에서 빠지고 고를 수 없다.
    private(set) var kept: [String: String]

    init(defaults: UserDefaults = .standard, volume: StorageVolume? = nil) {
        self.defaults = defaults
        self.volume = volume
        if volume != nil { minimumBytes = 0 }
        kept = defaults.dictionary(forKey: Self.keptKey) as? [String: String] ?? [:]
    }

    func keep(_ id: Item.ID) {
        guard let index = index(of: id) else { return }
        kept[items[index].keepKey] = items[index].name
        defaults.set(kept, forKey: Self.keptKey)
        // 보관으로 막힌 항목에 남은 체크가 나중에 되살아나지 않게 지운다.
        for index in items.indices where isKept(items[index]) {
            for path in items[index].paths.indices { items[index].paths[path].included = false }
        }
        forgetStalePicks()
    }

    func unkeep(_ key: String) {
        kept[key] = nil
        defaults.set(kept, forKey: Self.keptKey)
    }

    // MARK: 지난 스캔과 비교

    private var baselines: [Category: Date] = [:]
    func baselineDate(_ category: Category) -> Date? { baselines[category] }
    fileprivate func setBaseline(_ date: Date?, for category: Category) { baselines[category] = date }

    /// 스캔이 끝나면 부른다. 이 범주의 크기를 기록하고, 기준 스캔과의 차이를 항목에 적는다.
    func recordSnapshot(of category: Category, now: Date = .now) {
        let sizes = Dictionary(all(category).map { ($0.id, $0.total) }, uniquingKeysWith: { first, _ in first })
        // 폴더 목록은 기준 기간에 따라 달라지므로 같은 기준끼리만 비교한다.
        let name = category == .folders ? "folders/\(thresholdDays)" : category.rawValue
        let baseline = Snapshots.rotate(name, sizes: sizes, now: now, defaults: defaults)
        baselines[category] = baseline?.date
        for index in items.indices where items[index].category == category {
            let item = items[index]
            items[index].change = baseline.map { $0.sizes[item.id].map { .bytes(item.total - $0) } ?? .new }
        }
    }
}

extension Model {
    /// "용량 변화" 스캔이 끝나면 부른다. 읽지 못한 곳이 있는 행은 크기를 믿을 수 없으니 비교하지 않는다.
    func recordUsageSnapshot(now: Date = .now) {
        let sizes = Dictionary(usage.map { ($0.path, $0.complete ? $0.bytes : -1) }, uniquingKeysWith: { first, _ in first })
        let baseline = Snapshots.rotate(Category.usage.rawValue, sizes: sizes, now: now, defaults: defaults)
        setBaseline(baseline?.date, for: .usage)
        for index in usage.indices {
            let row = usage[index]
            usage[index].change = baseline.map { base in
                guard let before = base.sizes[row.path] else { return .new }
                return before < 0 || !row.complete ? .incomparable : .bytes(row.bytes - before)
            }
        }
    }
}

/// 지난 스캔과 비교하려고 범주별 크기를 기억한다.
enum Snapshots {
    struct Baseline: Equatable {
        let date: Date
        let sizes: [String: Int64]
    }

    static let key = "DustoffSnapshots"

    /// 이번 스캔을 기록하고 비교 기준을 돌려준다. 기준은 오늘보다 이전 날짜에 한 가장 최근 스캔이다.
    /// 같은 날 여러 번 스캔해도 기준이 방금 전 스캔으로 바뀌지 않게 하려는 것이다.
    static func rotate(_ name: String, sizes: [String: Int64], now: Date, defaults: UserDefaults) -> Baseline? {
        var all = defaults.dictionary(forKey: key) ?? [:]
        var entry = all[name] as? [String: Any] ?? [:]
        if let last = entry["lastDate"] as? Date, !Calendar.current.isDate(last, inSameDayAs: now) {
            entry["baseDate"] = last
            entry["base"] = entry["last"]
        }
        entry["lastDate"] = now
        entry["last"] = sizes
        all[name] = entry
        defaults.set(all, forKey: key)
        guard let date = entry["baseDate"] as? Date, let base = entry["base"] as? [String: Int64] else { return nil }
        return Baseline(date: date, sizes: base)
    }

    /// 이름이 `prefix`로 시작하는 기록에 한 번이라도 나온 id. 지난번에 본 폴더를 다시 재는 데 쓴다.
    static func ids(prefix: String, defaults: UserDefaults) -> Set<String> {
        var ids = Set<String>()
        for (name, entry) in defaults.dictionary(forKey: key) ?? [:] where name.hasPrefix(prefix) {
            for field in ["base", "last"] {
                ids.formUnion(((entry as? [String: Any])?[field] as? [String: Any] ?? [:]).keys)
            }
        }
        return ids
    }
}

enum AppUsage {
    static let activationKey = "DustoffLastActivation"
    static let reportKey = "DustoffReportedUse"

    static func spotlight(_ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    /// These markers can change in the background. They only suppress cleanup suggestions.
    static func activity(identifier: String?, home: URL, now: Date = .now) -> Date? {
        let markers: [URL]
        switch identifier {
        case "com.docker.docker":
            let logs = home.appending(path: "Library/Containers/com.docker.docker/Data/log/host")
            markers = [logs.appending(path: "docker-desktop.log"), logs.appending(path: "com.docker.backend.log"),
                       home.appending(path: ".docker/buildx/activity/desktop-linux")]
        case "org.blenderfoundation.blender":
            let root = home.appending(path: "Library/Application Support/Blender")
            let versions = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                          options: .skipsHiddenFiles)) ?? []
            markers = versions.map { $0.appending(path: "config/recent-files.txt") }
        default:
            return nil
        }
        return markers.compactMap { url -> Date? in
            guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  info.isRegularFile == true, let date = info.contentModificationDate, date <= now else { return nil }
            return date
        }.max()
    }

    @MainActor static func running(_ path: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.standardizedFileURL.path == path }
    }

    static func update(_ item: inout Item, report: Date?, running: Bool, activation: Date? = nil, now: Date = .now) {
        item.lastDate = item.spotlightDate
        item.usageSource = "Spotlight"
        if let activation, activation <= now, activation >= (item.lastDate ?? .distantPast) {
            item.lastDate = activation
            item.usageSource = "Dustoff가 확인한 활성화"
        }
        if let report, report <= now, report >= (item.lastDate ?? .distantPast) {
            item.lastDate = report
            item.usageSource = "사용자 확인"
        }
        if running {
            item.lastDate = now
            item.usageSource = "스캔 시 실행 중"
            item.protectedApp = true
        }
    }
}
