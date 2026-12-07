import AppKit
import CoreServices
import Observation

/// 사이드바의 목적지. 앞의 넷은 항목(Item)의 범주이기도 하다.
enum Category: String, Hashable {
    case overview, apps, folders, files, leftovers, aiStorage, usage, kept

    /// 사이드바에 쓰는 이름.
    var title: String {
        switch self {
        case .overview: L("전체 항목", "All Items")
        case .apps: L("앱", "Apps")
        case .folders: L("폴더", "Folders")
        case .files: L("파일", "Files")
        case .leftovers: L("앱 없는 파일", "Leftovers")
        case .aiStorage: L("AI 도구 저장공간", "AI Tool Storage")
        case .usage: L("용량 변화", "Usage Changes")
        case .kept: L("계속 보관", "Kept")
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

    init?(_ path: String, followingSymlinks: Bool = false) {
        var info = stat()
        guard (followingSymlinks ? stat(path, &info) : lstat(path, &info)) == 0 else { return nil }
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
    /// AI 캐시만 해당: 스캔할 때 안에 든 모든 항목의 이름·크기·변경 시각을 합친 값. 옮기기 직전에 대조한다.
    var signature: UInt64?
    var finderBytes: Int64 { bytes + linkedBytes }
    /// 여러 경로를 한 행에서 담을 때는 주의 경로를 검토 대기로 남긴다.
    var caution: String?
    var included = false {
        didSet { if !included { appChosenDirectly = false } }
    }
    var appChosenDirectly = false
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
    /// 홈 링크의 이름이 바뀌어도 같은 AI 캐시를 계속 보관하기 위한 실제 홈 기준 경로.
    var canonicalKeepPath: String?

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
    var keepKey: String {
        if category == .apps, let bundleID { return "app:" + bundleID }
        return canonicalKeepPath ?? id
    }
    var total: Int64 { paths.reduce(0) { $0 + $1.bytes } }
    var bundleBytes: Int64 { paths[0].bytes }
    var relatedBytes: Int64 { total - bundleBytes }
    var includedBytes: Int64 { paths.filter(\.included).reduce(0) { $0 + $1.bytes } }
    var lastSort: Date { lastDate ?? .distantPast }
    var changeSort: Int64 { change?.sortKey(size: total) ?? 0 }

    /// `.all`은 주의 표시가 없는 경로가 모두 담긴 상태다. 주의 경로는 상세에서 직접 골라야 담긴다.
    /// 주의 없는 경로가 하나도 없는 항목은 전부 골랐을 때만 `.all`이다.
    var selection: Selection {
        if paths.count == 1 || paths[0].appChosenDirectly { return paths[0].included ? .all : .none }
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
    private(set) var volumes: [StorageVolume] = []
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

    @Observable final class ScanActivity {
        var progress: ScanProgress?
        private let deviceCount: Int
        private var deviceSteps: [String: ScanProgress] = [:]

        init(progress: ScanProgress? = nil, deviceCount: Int = 1) {
            self.progress = progress
            self.deviceCount = deviceCount
        }

        var fraction: Double? {
            if deviceCount == 1 { return progress?.fraction }
            guard !deviceSteps.isEmpty else { return nil }
            return deviceSteps.values.reduce(0) { $0 + ($1.fraction ?? 0) } / Double(deviceCount)
        }

        func report(_ step: ScanProgress, device: String = "", name: String = "") {
            let previous = deviceCount == 1 ? progress : deviceSteps[device]
            if let previous, step.done < previous.done || step.visited < previous.visited { return }
            guard deviceCount > 1 else { progress = step; return }
            deviceSteps[device] = step
            let completed = deviceSteps.values.count { $0.fraction == 1 }
            let current = step.current.isEmpty ? name : name + " · " + step.current
            progress = ScanProgress(done: completed, total: deviceCount, current: current,
                                    visited: deviceSteps.values.reduce(0) { $0 + $1.visited })
        }
    }

    nonisolated static let scanGroups: [Category] = [.apps, .folders, .leftovers, .aiStorage, .usage]
    private var queuedScans: Set<Category> = []
    let folderAccess: FolderAccess
    var needsFolderSetup: Bool { queuedScans.contains(.folders) && !folderAccess.configured }
    func awaitsAccess(_ tab: Category) -> Bool { needsFolderSetup && [.folders, .files, .usage].contains(tab) }
    var activeScans: [Category: ScanActivity] = [:]
    var isScanning: Bool { !activeScans.isEmpty || queuedScans.contains { !awaitsAccess($0) } }
    var progress: ScanProgress? {
        if category == .overview || category == nil {
            for lead in [Category.folders, .apps, .usage, .leftovers, .aiStorage] {
                if let step = activeScans[lead]?.progress, !step.current.isEmpty { return step }
            }
            return nil
        }
        return scanGroup.first.flatMap { activeScans[$0]?.progress }
    }
    var scanFraction: Double? {
        if category != .overview && category != nil { return scanGroup.first.flatMap { activeScans[$0]?.fraction } }
        let sum = investigationTabs.reduce(0.0) { partial, tab in
            let lead = tab == .files ? Category.folders : tab
            if let activity = activeScans[lead] { return partial + (activity.fraction ?? 0) }
            return partial + (isScanned(tab) ? 1 : 0)
        }
        return sum > 0 ? sum / Double(investigationTabs.count) : nil
    }
    var showAllApps = false
    var isExample = false
    /// 이보다 작은 항목은 목록에서 숨긴다.
    var minimumBytes: Int64 = 100_000_000
    /// "용량 변화" 화면의 행. 정리 대상이 아니다.
    var usage: [UsageRow] = []
    /// "AI 도구 저장공간"에서 용량만 보여주는 행. 고를 수 없고 휴지통 이동 목록에 들어가지 않는다.
    var aiRows: [AIStorage.Row] = []
    /// AI 캐시의 검증 목록과 앱 상태를 읽는 방법. 테스트에서 바꿔 끼운다.
    var aiEnvironment = AIStorage.Environment()
    /// 스캔할 때 본 앱의 빌드. 옮기기 직전에 그대로인지 대조한다.
    private var aiBuilds: [AIStorage.Tool: String] = [:]
    private var aiHomePaths: AIStorage.HomePaths?
    /// AI 도구가 쓰는 전체 용량. 재지 못한 곳은 빠진다. 휴지통으로 옮길 선택 용량과는 다른 숫자다.
    var aiTotalBytes: Int64 { aiRows.compactMap(\.bytes).reduce(0, +) + Self.bytes(all(.aiStorage)) }
    /// 앱 색인을 쓸 수 없어 "연결된 앱 없는 파일"을 판단하지 못했는지.
    var leftoversUnavailable = false
    /// 홈 폴더 전체를 나타내는 행. 경로가 가장 짧다.
    var usageHome: UsageRow? { usage.min { $0.path.count < $1.path.count } }

    /// 한 번 훑어서 함께 채워지는 범주의 묶음. 폴더와 큰 파일은 홈 폴더를 같이 훑는다.
    private func group(of category: Category?) -> [Category] {
        switch category {
        case .folders, .files: [.folders, .files]
        case .leftovers: [.leftovers]
        case .aiStorage: [.aiStorage]
        case .usage: [.usage]
        case .overview, .kept: []
        case .apps, nil: [.apps]
        }
    }

    private var scanGroup: [Category] { group(of: category) }

    private func key(for category: Category?) -> String {
        let lead = group(of: category).first
        return "\(lead?.rawValue ?? "none")/\(lead == .folders ? thresholdDays : 0)"
    }

    /// 같은 조건에서 끝낸 스캔은 다시 실행하지 않는다.
    var scanKey: String { key(for: category) }

    let investigationTabs: [Category] = [.apps, .folders, .files, .leftovers, .aiStorage, .usage]

    private func volume(for path: String) -> StorageVolume? {
        volumes.first { $0.contains(path) }
    }

    func updateVolumes(_ mounted: [StorageVolume]) {
        let removed = Set(volumes).subtracting(mounted)
        if !Set(mounted).subtracting(volumes).isEmpty { finished[.folders] = nil }
        volumes = mounted
        guard !removed.isEmpty else { return }
        func detached(_ path: String) -> Bool { removed.contains { $0.contains(path) } }
        items.removeAll { detached($0.id) }
        fileIndex.directories = fileIndex.directories.filter { !detached($0.key) }
        reviewPaths = reviewPaths.filter { !detached($0) }
        highlightedRows = highlightedRows.filter { !detached($0) }
        problems[.folders]?.removeAll(where: detached)
        forgetStalePicks()
        clearFilter()
    }

    func isInvestigating(_ category: Category) -> Bool {
        if category == .overview { return isScanning }
        return group(of: category).first.map { activeScans[$0] != nil || (queuedScans.contains($0) && !awaitsAccess(category)) } ?? false
    }

    var scanningVisibleList: Bool { isInvestigating(category ?? .overview) }

    /// 이 범주의 스캔이 지금 조건(기준 기간, 다시 스캔 요청)으로 끝나 있는지.
    func isScanned(_ category: Category) -> Bool {
        if category == .overview { return [Category.apps, .folders, .leftovers, .aiStorage].allSatisfy(isScanned) }
        guard let lead = group(of: category).first else { return true }
        return isExample || finished[lead] == key(for: category)
    }

    /// 묶음마다 마지막으로 끝낸 스캔의 `scanKey`. 같으면 다시 훑지 않는다.
    private var finished: [Category: String] = [:]
    private var problems: [Category: [String]] = [:]
    /// 지금 보는 범주를 스캔하면서 읽지 못한 경로.
    var issues: [String] {
        if category == .overview { return Set([Category.apps, .folders, .leftovers, .aiStorage].flatMap { problems[$0] ?? [] }).sorted() }
        return scanGroup.first.flatMap { problems[$0] } ?? []
    }

    private func meetsSizeFloor(_ item: Item) -> Bool { item.total >= minimumBytes || volume(for: item.id) != nil }

    private func eligible(_ item: Item, requireSizeFloor: Bool) -> Bool {
        // AI 캐시는 작아도 실제 크기로 보여준다.
        let skipsFloor = item.category == .aiStorage || (item.category == .files && item.requestedFile)
        return !item.protectedApp && !isKept(item) && ((!requireSizeFloor && skipsFloor) || meetsSizeFloor(item))
    }

    /// 보관한 것 자신, 보관한 폴더 안에 든 것, 보관한 것을 통째로 데려갈 상위 폴더.
    func isKept(_ item: Item) -> Bool {
        guard !kept.isEmpty else { return false }
        if kept[item.keepKey] != nil { return true }
        guard item.category == .folders || item.category == .files || item.category == .aiStorage else { return false }
        let path = item.paths[0].path
        if item.category == .aiStorage {
            let spellings = aiHomePaths?.spellings(of: path) ?? [path.lowercased()]
            return kept.keys.contains { key in
                let lower = key.lowercased()
                return lower.hasPrefix("/") && spellings.contains { AIStorage.overlaps($0, lower) }
            }
        }
        return kept.keys.contains { $0.hasPrefix("/") && ($0.hasPrefix(path + "/") || path.hasPrefix($0 + "/")) }
    }

    func all(_ category: Category) -> [Item] { items.filter { $0.category == category } }

    /// 기준 기간보다 오래된 것이 확인된 항목. 요약 숫자는 이것만 센다.
    func stale(_ category: Category) -> [Item] {
        let cutoff = selectionCutoff
        return items.filter { $0.category == category && $0.lastDate != nil && canSelect($0, cutoff: cutoff) }
    }

    /// 날짜 기록이 없는 항목. 목록에는 "알 수 없음"으로 보여주되 요약 숫자에는 넣지 않는다.
    func unknown(_ category: Category) -> [Item] {
        let cutoff = selectionCutoff
        return items.filter { $0.category == category && $0.lastDate == nil && canSelect($0, cutoff: cutoff) }
    }

    func listed(_ category: Category) -> [Item] {
        let cutoff = selectionCutoff
        var dated: [Item] = []
        var undated: [Item] = []
        for item in items where item.category == category && canSelect(item, cutoff: cutoff) {
            if item.lastDate == nil { undated.append(item) }
            else { dated.append(item) }
        }
        return dated + undated
    }

    func inventoryRows(_ category: Category) -> [Item] {
        let cutoff = selectionCutoff
        if category == .overview { return items.filter { canSelect($0, cutoff: cutoff, requireSizeFloor: true) } }
        if category == .files { return listed(category).filter(meetsSizeFloor) }
        return listed(category)
    }

    var unsortedVisible: [Item] {
        if let resultIDs {
            let cutoff = selectionCutoff
            return items.filter { resultIDs.contains($0.id) && canSelect($0, cutoff: cutoff) }
        }
        return showAllApps && category == .apps ? all(.apps) : inventoryRows(category ?? .overview)
    }

    var visible: [Item] {
        let rows = unsortedVisible
        if sortOrder == [KeyPathComparator(\Item.total, order: .reverse)] {
            let rankMedia = fileQuery != nil && resultIDs != nil
            // A comparison can run many times for one row, so sum its paths and identify its type once.
            let entries = rows.map { item in
                (item: item, bytes: item.total, kind: rankMedia ? FolderScan.FileKind(name: item.id).rawValue : 0)
            }
            return entries.sorted {
                $0.kind == $1.kind ? $0.bytes > $1.bytes : $0.kind < $1.kind
            }.map(\.item)
        }
        return rows.sorted(using: sortOrder)
    }

    static func bytes(_ items: [Item], selectedOnly: Bool = false) -> Int64 {
        var counted = Set<String>()
        var total: Int64 = 0
        for item in items {
            for entry in item.paths where (!selectedOnly || entry.included) && counted.insert(entry.path).inserted {
                total += entry.bytes
            }
        }
        return total
    }

    /// 기준 기간을 바꿔 목록에서 사라진 항목은 경로가 담겨 있어도 정리 대상에서 빠진다.
    var selected: [Item] {
        let cutoff = selectionCutoff
        let checked = items.compactMap { item -> Item? in
            guard item.paths.contains(where: \.included) else { return nil }
            if canSelect(item, cutoff: cutoff) { return item }
            guard hasDirectAppChoice(item) else { return nil }
            var app = item
            app.paths = [item.paths[0]]
            return app
        }
        return [Category.apps, .folders, .files, .leftovers, .aiStorage].flatMap { category in
            let rows = checked.filter { $0.category == category }
            return rows.filter { $0.lastDate != nil } + rows.filter { $0.lastDate == nil }
        }
    }

    /// 고른 경로. 같은 경로와, 함께 고른 폴더 안에 든 경로는 한 번만 센다.
    var selectedEntries: [PathEntry] {
        var seen = Set<String>()
        let entries = selected.flatMap { $0.paths.filter(\.included) }.filter { seen.insert($0.path).inserted }
        return entries.filter { !Self.hasAncestor(of: $0.path, in: seen) }
    }

    nonisolated static func hasAncestor(of path: String, in paths: Set<String>) -> Bool {
        guard !paths.isEmpty else { return false }
        var prefix = path[...]
        while let slash = prefix.utf8.lastIndex(of: 0x2f), slash != prefix.startIndex {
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
    @ObservationIgnored private var changedDuringFileScan = Set<String>()

    func watchDownloads(home: URL = FileManager.default.homeDirectoryForCurrentUser) async {
        let (batches, continuation) = AsyncStream<Set<String>>.makeStream()
        let directory = home.appendingPathComponent("Downloads", isDirectory: true)
        guard let watcher = DownloadsChanges(directory: directory, receive: { continuation.yield($0) }) else { return }
        defer { withExtendedLifetime(watcher) {} }
        for await paths in batches {
            guard !Task.isCancelled else { break }
            downloadsChanged(paths)
        }
    }

    func downloadsChanged(_ paths: Set<String>) {
        if activeScans[.folders] != nil { changedDuringFileScan.formUnion(paths) }
        func affected(_ path: String) -> Bool {
            paths.contains(path) || Self.hasAncestor(of: path, in: paths)
        }
        let parents = Set(paths.map { ($0 as NSString).deletingLastPathComponent })
        var stale = Set<String>()
        for (parent, entries) in fileIndex.directories {
            let wholeFolder = affected(parent)
            guard wholeFolder || parents.contains(parent) else { continue }
            let current = entries.filter { entry in
                let path = parent + "/" + entry.name
                guard wholeFolder || paths.contains(path), FileID(path) != entry.fileID else { return true }
                stale.insert(path)
                return false
            }
            if current.count != entries.count { fileIndex.directories[parent] = current.isEmpty ? nil : current }
        }
        for item in items where item.category == .files || item.category == .folders {
            let entry = item.paths[0]
            if affected(entry.path), FileID(entry.path) != entry.fileID { stale.insert(item.id) }
        }
        guard !stale.isEmpty else { return }
        fileSearchID = UUID()
        items.removeAll { ($0.category == .files || $0.category == .folders) && stale.contains($0.id) }
        reviewPaths.subtract(stale)
        resultIDs?.subtract(stale)
        highlightedRows.subtract(stale)
        assistantPicks.subtract(stale)
    }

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

    func findFiles(_ query: FolderScan.FileQuery, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                   isCurrent: () -> Bool = { true }) async -> Bool {
        guard !isConfirming, !isInvestigating(.folders) else { return false }
        if let folder = query.folder {
            let volume = volume(for: folder)
            let root = volume?.url.path ?? home.standardizedFileURL.path
            guard volume?.isMounted != false, !PhotoLibrary.excludesPath(folder),
                  !kept.keys.contains(where: { folder == $0 || folder.hasPrefix($0 + "/") })
            else { return false }
            if volume == nil || folder != root {
                let prefix = root + "/"
                guard folder.hasPrefix(prefix), folder.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
                    .allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") })
                else { return false }
            }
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
        let disconnected = volumes.filter { !$0.isMounted }.map { $0.url.path }
        let excluded = Set(kept.keys.filter { $0.hasPrefix("/") }).union(movedSinceScan).union(disconnected)
        let worker = Task.detached(priority: .userInitiated) { [index] in index.page(query, home: home.path, excluding: excluded) }
        let matches = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, isCurrent(), fileSearchID == id, !isConfirming, !isInvestigating(.folders), key == self.key(for: .files) else { return false }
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

    @ObservationIgnored private var reviewOrder: [String] = []

    /// 체크 상태만 바뀌면 같은 경로들을 Finder 순서로 다시 정렬할 필요가 없다.
    var reviewEntries: [PathEntry] {
        var rows: [String: PathEntry] = [:]
        let cutoff = selectionCutoff
        for item in items where item.paths.contains(where: { $0.included || reviewPaths.contains($0.path) }) {
            let paths = canSelect(item, cutoff: cutoff) ? item.paths[...] : item.paths.prefix(hasDirectAppChoice(item) ? 1 : 0)
            for entry in paths where entry.included || reviewPaths.contains(entry.path) {
                if var previous = rows[entry.path] {
                    previous.included = previous.included || entry.included
                    previous.caution = previous.caution ?? entry.caution
                    rows[entry.path] = previous
                } else { rows[entry.path] = entry }
            }
        }
        if rows.count != reviewOrder.count || reviewOrder.contains(where: { rows[$0] == nil }) {
            reviewOrder = rows.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        return reviewOrder.compactMap { rows[$0] }
    }

    func dismissReviewPath(_ path: String) {
        guard !isConfirming else { return }
        setReviewChecks([path], to: false)
        reviewPaths.remove(path)
    }

    /// AI 캐시는 사람이 그 항목 하나를 직접 고를 때(`direct`)만 담긴다. 전체 체크나 범위 선택으로는 담기지 않는다.
    func setReviewChecks(_ paths: Set<String>, to on: Bool, direct: Bool = false) {
        guard !isConfirming, !paths.isEmpty else { return }
        var updated = items
        var touched = Set<String>()
        var changed = false
        for i in updated.indices {
            let item = updated[i]
            guard item.paths.contains(where: { paths.contains($0.path) }) else { continue }
            let selectable = canSelect(item)
            guard selectable || (!on && hasDirectAppChoice(item)) else { continue }
            for (j, entry) in item.paths.enumerated() where paths.contains(entry.path) && (selectable || j == 0) {
                touched.insert(entry.path)
                if on, !(direct && paths.count == 1), item.category == .aiStorage { continue }
                if entry.included != on {
                    updated[i].paths[j].included = on
                    changed = true
                }
            }
        }
        if changed { items = updated }
        reviewPaths.formUnion(touched)
        assistantPicks.subtract(touched)
    }

    /// nil이면 헤더 체크박스를 비활성화한다.
    func headerCheckState(for rows: [Item]) -> Item.Selection? {
        var hasSelectable = false
        var hasBulkRow = false
        var allChecked = true
        var anyChecked = false
        // AI 캐시는 일괄 선택 대상이 아니라서 헤더 체크 상태에도 넣지 않는다.
        for item in rows where canSelect(item) && item.category != .aiStorage {
            hasSelectable = true
            let state = item.selection
            if item.paths.count == 1 || item.paths.contains(where: { $0.caution == nil }) {
                hasBulkRow = true
                if state != .all { allChecked = false }
            }
            if state != .none { anyChecked = true }
            if anyChecked && !allChecked { return .partial }
        }
        guard hasSelectable else { return nil }
        if hasBulkRow && allChecked { return .all }
        return anyChecked ? .partial : Item.Selection.none
    }

    var visibleCheckState: Item.Selection { headerCheckState(for: unsortedVisible) ?? .none }

    func toggleVisibleChecks() {
        guard !isConfirming else { return }
        let rows = unsortedVisible
        guard let state = headerCheckState(for: rows) else { return }
        setRowChecks(rows, to: state != .all)
    }

    func setRowChecks(_ ids: Set<Item.ID>, to on: Bool) {
        guard !isConfirming else { return }
        setRowChecks(unsortedVisible.filter { ids.contains($0.id) }, to: on)
    }

    private func setRowChecks(_ rows: [Item], to on: Bool) {
        var paths = Set<String>()
        var pending = Set<String>()
        for row in rows where canSelect(row) {
            for entry in row.paths {
                if !on {
                    if entry.included { paths.insert(entry.path) }
                } else if row.category == .aiStorage {
                    // 일괄 체크로는 담지 않는다. 검토 목록에 올려 하나씩 직접 확인하게 한다.
                    pending.insert(entry.path)
                } else if row.paths.count == 1 || entry.caution == nil {
                    paths.insert(entry.path)
                } else {
                    // 한 행 안에 숨은 주의 경로는 검토 목록에 펼쳐 직접 확인하게 한다.
                    pending.insert(entry.path)
                }
            }
        }
        if !pending.isEmpty { reviewPaths.formUnion(pending) }
        setReviewChecks(paths, to: on)
    }

    func addRowsToReview(_ ids: Set<Item.ID>) { setRowChecks(ids, to: true) }

    var focused: Item? {
        guard let focusedID else { return nil }
        let tab = category ?? .overview
        if let resultIDs {
            guard resultIDs.contains(focusedID) else { return nil }
            return items.first { $0.id == focusedID && canSelect($0) }
        }
        if tab == .overview {
            return items.first { $0.id == focusedID && canSelect($0, cutoff: nil, requireSizeFloor: true) }
        }
        return items.first { item in
            guard item.id == focusedID, item.category == tab else { return false }
            if tab == .apps && showAllApps { return true }
            return canSelect(item, cutoff: nil, requireSizeFloor: tab == .files)
        }
    }

    func index(of id: Item.ID) -> Int? { items.firstIndex { $0.id == id } }

    private var selectionCutoff: Date { Date.now.addingTimeInterval(-Double(thresholdDays) * 86_400) }

    func canSelect(_ item: Item) -> Bool { canSelect(item, cutoff: nil) }

    private func canSelect(_ item: Item, cutoff: Date?, requireSizeFloor: Bool = false) -> Bool {
        guard eligible(item, requireSizeFloor: requireSizeFloor) else { return false }
        // 큰 파일과 AI 캐시는 오래됐는지와 상관없이 보여준다.
        if item.category == .files || item.category == .aiStorage { return true }
        let cutoff = cutoff ?? selectionCutoff
        if let activity = item.relatedActivity, activity >= cutoff { return false }
        return item.lastDate.map { $0 < cutoff } ?? true
    }

    private func supportsDirectAppChoice(_ item: Item) -> Bool {
        item.category == .apps && !item.protectedApp && !isKept(item)
    }

    private func hasDirectAppChoice(_ item: Item) -> Bool {
        item.paths[0].appChosenDirectly && item.paths[0].included && supportsDirectAppChoice(item)
    }

    func canPersonSelect(_ item: Item, path: String? = nil) -> Bool {
        if canSelect(item) { return true }
        return (path == nil || path == item.id) && supportsDirectAppChoice(item)
            && (hasDirectAppChoice(item) || (category == .apps && showAllApps && resultIDs == nil))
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
        if volume(for: path) != nil { return .caution(L("외장 저장 장치의 원본일 수 있음", "May be an original on an external drive")) }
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
        guard !isConfirming, let item = index(of: id), canPersonSelect(items[item], path: path),
              items[item].paths.contains(where: { $0.path == path }) else { return }
        if !canSelect(items[item]) {
            guard !on || isExample || !AppUsage.running(path) else { return }
            // A choice outside the recommendations covers only the app bundle.
            for index in items[item].paths.indices { items[item].paths[index].included = on && index == 0 }
            items[item].paths[0].appChosenDirectly = on
            reviewPaths.remove(path)
            forgetStalePicks()
            return
        }
        setReviewChecks([path], to: on, direct: true)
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
        guard !isConfirming, let index = index(of: id), canPersonSelect(items[index]) else { return }
        if !canSelect(items[index]) {
            let bundle = items[index].paths[0]
            personSet(bundle.path, in: id, to: !bundle.included)
            return
        }
        if items[index].paths.count == 1 {
            let entry = items[index].paths[0]
            setReviewChecks([entry.path], to: !entry.included, direct: true)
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

    func scanReadyAtLaunch(home: URL = FileManager.default.homeDirectoryForCurrentUser, roots: [URL]? = nil,
                           indexed: Set<String>? = nil, mounted: () -> [StorageVolume] = StorageVolume.mounted) async {
        let ready = Self.scanGroups.filter { queuedScans.contains($0) && !awaitsAccess($0) }
        guard !ready.isEmpty else { return }
        if ready.contains(.folders) {
            folderAccess.restore()
            updateVolumes(mounted())
        }
        await scanAll(home: home, roots: roots, indexed: indexed, categories: ready)
    }

    func scanAll(home: URL = FileManager.default.homeDirectoryForCurrentUser, roots: [URL]? = nil, indexed: Set<String>? = nil,
                 categories: [Category] = Model.scanGroups) async {
        await withTaskGroup(of: Void.self) { jobs in
            for category in categories {
                jobs.addTask { await self.scan(home: home, roots: roots, indexed: indexed, destination: category) }
            }
        }
    }

    func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser,
              roots: [URL]? = nil, indexed: Set<String>? = nil, destination: Category? = nil, force: Bool = false) async {
        let target = destination ?? category ?? .overview
        let group = group(of: target)
        let key = key(for: target)
        guard !Task.isCancelled, !isConfirming, !isExample, !awaitsAccess(target), investigationTabs.contains(target),
              let lead = group.first, activeScans[lead] == nil, force || finished[lead] != key else { return }
        let volumes = self.volumes
        finished[lead] = nil
        let activity = ScanActivity(deviceCount: lead == .folders ? volumes.count + 1 : 1)
        activeScans[lead] = activity
        queuedScans.remove(lead)
        defer {
            activeScans[lead] = nil
            if lead == .folders, !changedDuringFileScan.isEmpty {
                let changed = changedDuringFileScan
                changedDuringFileScan.removeAll()
                downloadsChanged(changed)
            }
        }
        if lead == .folders {
            fileIndex = FolderScan.FileIndex()
            movedSinceScan.removeAll()
        }
        items.removeAll { group.contains($0.category) }
        reviewPaths.formIntersection(items.flatMap { $0.paths.map(\.path) })
        if group.contains(.files) {
            if fileQuery != nil { clearFilter() }
            else { fileSearchID = UUID() }
        }
        forgetStalePicks()
        if lead == .usage { usage = [] }
        if lead == .aiStorage { aiRows = [] }
        problems[lead] = []
        if let focusedID, !items.contains(where: { $0.id == focusedID }) { self.focusedID = nil }
        let days = thresholdDays
        let minimumBytes = minimumBytes
        let seenFolders = lead == .usage ? Snapshots.ids(prefix: "folders/", defaults: defaults) : []
        // 앱이 켜져 있는지는 메인 스레드에서 미리 읽어 둔다.
        let verified = aiEnvironment.verified
        var owners: [AIStorage.Tool: AIStorage.Owner] = [:]
        if lead == .aiStorage {
            for tool in AIStorage.Tool.allCases { owners[tool] = aiEnvironment.owner(tool) }
            aiBuilds = owners.compactMapValues(\.build)
        }
        let library = home.appending(path: "Library")
        let roots = roots ?? [URL(filePath: "/Applications"), home.appending(path: "Applications")]
        let worker = Task.detached(priority: .utility) { [owners] () -> [String] in
            var unread = Set<String>()
            let issue: (String) -> Void = { unread.insert($0) }
            let report: (ScanProgress) -> Void = { step in
                Task { @MainActor in activity.report(step) }
            }
            switch lead {
            case .folders:
                let profiles = AIStorage.profileIDs(home: home.path)
                let externalSkips = profiles.union([FileID(home.path, followingSymlinks: true)].compactMap { $0 })
                await withTaskGroup(of: VolumeInventory.self) { scans in
                    for volume in [nil] + volumes.map(Optional.some) {
                        scans.addTask {
                            guard !Task.isCancelled, volume?.isMounted != false else { return nil }
                            var issues = Set<String>()
                            let root = volume?.url ?? home
                            // 홈이 이 볼륨 위에 있으면 홈은 홈 조사에 맡긴다. 볼륨 조사는 Library와 숨김 폴더를 가리지 않는다.
                            let inventory = FolderScan.inventory(home: root, days: days,
                                                                 minimumBytes: volume == nil ? minimumBytes : 0, external: volume != nil,
                                                                 skipping: volume == nil ? profiles : externalSkips,
                                                                 issue: { issues.insert($0) }) { step in
                                Task { @MainActor in activity.report(step, device: root.path, name: volume?.name ?? L("이 Mac", "This Mac")) }
                            }
                            return (volume, inventory.items, inventory.index, issues)
                        }
                    }
                    for await result in scans {
                        guard !Task.isCancelled, let (volume, items, index, issues) = result else { continue }
                        let accepted = await MainActor.run {
                            guard !Task.isCancelled else { return false }
                            if let volume, !self.volumes.contains(volume) || !volume.isMounted { return false }
                            self.fileIndex.directories.merge(index.directories) { _, newer in newer }
                            self.items += items
                            return true
                        }
                        if accepted { unread.formUnion(issues) }
                    }
                }
            case .leftovers:
                // 앱 색인이 비어 있으면 무엇이 설치돼 있는지 알 수 없으므로 판단하지 않는다.
                let known = indexed ?? AppInventory.indexedIdentifiers()
                let apps = known.isEmpty ? [] : AppInventory.urls(roots: roots, issue: issue)
                let installed = known.union(apps.compactMap(AppInventory.identifier))
                let found = known.isEmpty ? [] : Leftovers.items(library: library, installed: installed, issue: issue, progress: report)
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    self.leftoversUnavailable = known.isEmpty
                    // Spotlight가 놓친 앱도 LaunchServices는 알 수 있다.
                    self.items += found.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.name) == nil }
                }
            case .aiStorage:
                let found = AIStorage.scan(home: home, verified: verified, owners: owners, issue: issue, progress: report)
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    self.aiHomePaths = found.items.isEmpty ? nil : AIStorage.HomePaths(home, kept: Array(self.kept.keys))
                    self.items += found.items
                    self.aiRows = found.rows
                }
            case .usage:
                let rows = DiskUsage.rows(home: home, extra: seenFolders, minimumBytes: minimumBytes, issue: issue, progress: report)
                await MainActor.run { if !Task.isCancelled { self.usage = rows } }
            default:
                let urls = AppInventory.urls(roots: roots, issue: issue)
                var found: [Item] = []
                for (index, app) in urls.enumerated() {
                    if Task.isCancelled { break }
                    report(ScanProgress(done: index, total: urls.count, current: app.deletingPathExtension().lastPathComponent))
                    let paths = AppInventory.paths(for: app, library: library, issue: issue)
                    guard !paths.isEmpty else { continue }
                    let date = AppUsage.spotlight(app)
                    let identifier = AppInventory.identifier(app)
                    let activity = AppUsage.activity(identifier: identifier, home: home)
                    let protectedApp = identifier?.hasPrefix("com.apple.") == true
                        || Trash.refusal(app.path, home: home.path) != nil
                        || !FileManager.default.isDeletableFile(atPath: app.path)
                    found.append(Item(category: .apps, name: app.deletingPathExtension().lastPathComponent, lastDate: date,
                                      spotlightDate: date, relatedActivity: activity, bundleID: identifier,
                                      protectedApp: protectedApp, paths: paths))
                }
                await MainActor.run { [found] in
                    guard !Task.isCancelled else { return }
                    let activations = self.activations
                    let reports = self.defaults.dictionary(forKey: AppUsage.reportKey) as? [String: Date] ?? [:]
                    let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })
                    let copies = Dictionary(grouping: found.compactMap(\.bundleID), by: { $0 }).filter { $0.value.count > 1 }
                    self.items += found.map { item in
                        var app = item
                        AppUsage.update(&app, report: reports[item.id], running: running.contains(item.id), activation: activations[item.id])
                        // 함께 쓰는 파일에는 목록에서 선택할 수 있게 되기 전에 주의 표시를 단다.
                        if let id = app.bundleID, copies[id] != nil {
                            for index in app.paths.indices.dropFirst() where app.paths[index].caution == nil {
                                app.paths[index].caution = L("같은 앱의 다른 설치본이 쓸 수 있음", "Another copy of this app may use it")
                            }
                        }
                        return app
                    }
                }
            }
            return unread.sorted()
        }
        let unread = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        let removed = Set(volumes).subtracting(self.volumes)
        problems[lead] = unread.filter { path in !removed.contains { $0.contains(path) } }
        guard !Task.isCancelled, key == self.key(for: target) else { return }
        if lead != .folders || Set(self.volumes).isSubset(of: Set(volumes)) { finished[lead] = key }
        if lead == .usage { recordUsageSnapshot() } else if lead != .aiStorage { group.forEach { recordSnapshot(of: $0) } }
    }

    private typealias VolumeInventory = (StorageVolume?, [Item], FolderScan.FileIndex, Set<String>)?

    // MARK: 휴지통

    struct MoveResult {
        var moved: [Trash.Moved] = []
        var failed: [Trash.Failure] = []
        var bytes: Int64 = 0
        /// 되돌리기를 시도한 결과인지. 이때 `failed`는 되돌리지 못한 경로다.
        var undone = false
        var affectedGroups: Set<Category> = []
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
        let groups = selected.map { item in
            // AI 캐시는 홈이 외장 볼륨에 있어도 홈 규칙으로 검사한다.
            let volume = item.category == .aiStorage ? nil : volume(for: item.id)
            let root = volume?.url ?? URL(fileURLWithPath: home, isDirectory: true)
            return Trash.Group(targets: item.paths.filter { $0.included && sizes[$0.path] != nil }.map { target($0, in: item, home: root) },
                               app: item.category == .apps ? item.paths[0].path : nil, volume: volume)
        }
        let outcome = Trash.move(groups, home: home, isRunning: { AppUsage.running($0) }, mover: mover)
        let gone = outcome.moved.map(\.original)
        if !gone.isEmpty {
            movedSinceScan.formUnion(gone)
            fileSearchID = UUID()
        }
        func isGone(_ path: String) -> Bool { gone.contains { path == $0 || path.hasPrefix($0 + "/") } }
        let affectedGroups = Set(items.compactMap { item in
            item.paths.contains { isGone($0.path) } ? group(of: item.category).first : nil
        })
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
                              bytes: gone.reduce(0) { $0 + (sizes[$1] ?? 0) }, affectedGroups: affectedGroups)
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
        case .aiStorage:
            // 스캔한 뒤 앱이 켜졌거나 업데이트됐는지, 크기와 최근 변경이 그대로인지 다시 본다.
            let environment = aiEnvironment
            let scanned = aiBuilds
            target.aiCache = true
            target.blocked = { AIStorage.moveRefusal(entry.path, home: home.path, scanned: scanned, environment: environment) }
            target.changed = { AIStorage.cacheChanged(entry, home: home.path) }
        case .apps where entry.path == item.paths[0].path:
            target.changed = {
                let url = URL(fileURLWithPath: entry.path)
                return AppInventory.identifier(url) != item.bundleID || AppInventory.measure(url, issue: { _ in }) == nil
            }
        default:
            // 앱이 남긴 파일: 스캔한 뒤에 무언가 이곳에 썼다면 그 사이 쓰였다는 뜻이다.
            target.changed = {
                guard let measured = AppInventory.measure(URL(fileURLWithPath: entry.path), issue: { _ in }) else { return true }
                return measured.modified != entry.modified
            }
        }
        return target
    }

    func undoLastMove() {
        guard let move = lastMove else { return }
        let failures = Trash.restore(move.moved)
        lastMove = failures.isEmpty ? nil : MoveResult(failed: failures, undone: true)
        clearFilter()
        for group in move.affectedGroups.union([.usage]) { finished[group] = nil }
    }

    // MARK: 계속 보관

    static let keptKey = "DustoffKept"
    let defaults: UserDefaults
    /// "계속 보관"으로 표시한 항목의 id와 이름. 검토 목록과 합계에서 빠지고 고를 수 없다.
    private(set) var kept: [String: String]

    init(defaults: UserDefaults = .standard, preparingLaunch: Bool = false) {
        self.defaults = defaults
        folderAccess = FolderAccess(defaults: defaults)
        if preparingLaunch { queuedScans = Set(Self.scanGroups) }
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
        let sizes = Dictionary(all(category).filter { volume(for: $0.id) == nil }.map { ($0.id, $0.total) }, uniquingKeysWith: { first, _ in first })
        // 폴더 목록은 기준 기간에 따라 달라지므로 같은 기준끼리만 비교한다.
        let name = category == .folders ? "folders/\(thresholdDays)" : category.rawValue
        let baseline = Snapshots.rotate(name, sizes: sizes, now: now, defaults: defaults)
        baselines[category] = baseline?.date
        var updated = items
        var changed = false
        for (index, item) in items.enumerated() where item.category == category && sizes[item.id] != nil {
            let change: Item.Change? = baseline.map { $0.sizes[item.id].map { .bytes(item.total - $0) } ?? .new }
            if item.change != change {
                updated[index].change = change
                changed = true
            }
        }
        if changed { items = updated }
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
            item.usageSource = L("Dustoff가 확인한 활성화", "Activation seen by Dustoff")
        }
        if let report, report <= now, report >= (item.lastDate ?? .distantPast) {
            item.lastDate = report
            item.usageSource = L("사용자 확인", "Confirmed by you")
        }
        if running {
            item.lastDate = now
            item.usageSource = L("스캔 시 실행 중", "Running during scan")
            item.protectedApp = true
        }
    }
}
