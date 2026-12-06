import Darwin
import Foundation

/// 연결된 앱을 찾지 못한 Library 파일. 지운 앱이 남긴 것일 수도 있고,
/// 명령줄 도구나 찾지 못한 곳에 설치된 앱이 지금 쓰는 것일 수도 있다. 그래서 전부 직접 골라야만 담긴다.
enum Leftovers {
    static let caution = "사용 중일 수 있음"

    /// `installed`는 이 맥에서 찾은 모든 앱의 번들 ID다. 오탐을 줄이려고 보수적으로 고른다.
    /// - 이름이 번들 ID 모양인 것만 본다. "Google"처럼 이름만 있는 폴더는 판단하지 않는다.
    /// - 앞 두 마디(예: com.adobe)가 설치된 앱과 같으면 그 개발사의 것으로 보고 뺀다.
    static func items(library: URL, installed: Set<String>, issue: (String) -> Void) -> [Item] {
        let vendors = Set(installed.compactMap(vendor))
        var groups: [String: (name: String, paths: [PathEntry])] = [:]
        for domain in AppInventory.domains where !Task.isCancelled {
            let directory = library.appendingPathComponent(domain)
            guard AppInventory.kind(directory, issue: issue) == S_IFDIR else { continue }
            for url in AppInventory.children(of: directory, issue: issue) {
                guard let id = identifier(url.lastPathComponent, domain: domain),
                      let owner = vendor(id), !vendors.contains(owner),
                      let type = AppInventory.kind(url, issue: issue), type == S_IFREG || type == S_IFDIR,
                      var entry = AppInventory.measure(url, issue: issue) else { continue }
                entry.caution = caution
                groups[id.lowercased(), default: (id, [])].paths.append(entry)
            }
        }
        return groups.map { key, group in
            Item(category: .leftovers, name: group.name, lastDate: group.paths.compactMap(\.modified).max(),
                 paths: group.paths.sorted { $0.bytes > $1.bytes }, stableID: "leftover:" + key)
        }.sorted { $0.name < $1.name }
    }

    /// 항목 이름에서 번들 ID를 꺼낸다. 번들 ID 모양(점으로 나뉜 세 마디 이상)이 아니거나 Apple 것이면 nil.
    static func identifier(_ name: String, domain: String) -> String? {
        let suffix = domain == "Preferences" ? ".plist" : domain == "Saved Application State" ? ".savedstate" : ""
        guard name.lowercased().hasSuffix(suffix) else { return nil }
        var parts = name.dropLast(suffix.count).split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        // Group Containers의 팀 ID(대문자와 숫자 10자)와 group. 접두사는 어느 순서로 오든 떼고 본다.
        while let first = parts.first,
              ["group", "groups"].contains(first.lowercased())
                || (first.count == 10 && first.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }) {
            parts.removeFirst()
        }
        guard parts.count >= 3, parts.allSatisfy({ part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        }) else { return nil }
        let id = parts.joined(separator: ".")
        return id.lowercased().contains("com.apple.") ? nil : id
    }

    private static func vendor(_ id: String) -> String? {
        let parts = id.lowercased().split(separator: ".")
        return parts.count >= 2 ? parts[0] + "." + parts[1] : nil
    }
}

struct UsageRow: Identifiable {
    let path: String
    var bytes: Int64
    /// 읽지 못한 하위 폴더가 있으면 false. 이때 크기는 실제보다 작다.
    var complete = true
    var change: Item.Change?
    var id: String { path }
    var changeSort: Int64 { change?.sortKey(size: bytes) ?? 0 }
}

/// 홈 폴더가 어디에 얼마나 쓰이는지. 정리 후보를 고르는 스캔과 달리 숨김 폴더와 Library도 잰다.
enum DiskUsage {
    /// 홈, 그 바로 아래 항목, 한 단계 더 아래 폴더의 할당 크기를 한 번 훑어서 잰다.
    /// `extra`(지난번에 본 폴더)는 더 깊이 있어도 따로 잰다. 그 밖에 `minimumBytes`보다 작은 행은 뺀다.
    static func rows(home: URL, extra: Set<String>, minimumBytes: Int64, issue: (String) -> Void,
                     progress: (ScanProgress) -> Void = { _ in }) -> [UsageRow] {
        let root = strdup(home.standardizedFileURL.path)
        defer { free(root) }
        var paths = [root, nil]
        guard let tree = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
            issue(home.path)
            return []
        }
        defer { fts_close(tree) }

        var rows: [UsageRow] = []
        // 지금 들어가 있는 폴더 가운데 행으로 내보낼 것들. 안쪽 폴더가 뒤에 있다.
        var open: [(row: UsageRow, level: Int)] = []
        var hardLinks = Set<ino_t>()
        let topLevel = (try? FileManager.default.contentsOfDirectory(atPath: home.standardizedFileURL.path).count) ?? 0
        var position = ScanProgress(done: 0, total: topLevel, current: "")

        /// 홈 바로 아래 항목에 들어갈 때, 그리고 2,000개를 확인할 때마다 알린다.
        /// 폴더는 들어갈 때 한 번 세고, 다 훑고 나올 때 그 최상위 항목을 마친 것으로 친다.
        func step(_ node: FTSENT, kind: Int32) {
            let level = Int(node.fts_level)
            guard level >= 1, kind != FTS_DC else { return }
            let leaving = kind == FTS_DP || kind == FTS_DNR
            if !leaving {
                position.visited += 1
                if level == 1 {
                    position.current = (String(cString: node.fts_path) as NSString).lastPathComponent
                    progress(position)
                } else if position.visited % 2_000 == 0 {
                    progress(position)
                }
            }
            if level == 1 && (leaving || kind != FTS_D) { position.done += 1 }
        }

        /// 폴더를 다 훑었으면 행을 닫고, 그 크기를 바깥 행에 더한다.
        func leave(level: Int, bytes: Int64, readable: Bool) {
            guard let last = open.last, last.level == level else {
                if !open.isEmpty { open[open.count - 1].row.bytes += bytes }
                return
            }
            var row = open.removeLast().row
            row.bytes += bytes
            row.complete = row.complete && readable
            if !open.isEmpty {
                open[open.count - 1].row.bytes += row.bytes
                open[open.count - 1].row.complete = open[open.count - 1].row.complete && row.complete
            }
            if level == 0 || row.bytes >= minimumBytes || extra.contains(row.path) { rows.append(row) }
        }

        while !Task.isCancelled {
            errno = 0
            guard let node = fts_read(tree)?.pointee else {
                if errno == 0 {
                    progress(ScanProgress(done: topLevel, total: topLevel, current: "", visited: position.visited))
                    return rows
                }
                issue(home.path)
                return []
            }
            let level = Int(node.fts_level)
            let kind = Int32(node.fts_info)
            step(node, kind: kind)
            switch kind {
            case FTS_D:
                if level > 2 && extra.isEmpty { continue }
                let path = String(cString: node.fts_path)
                if level <= 2 || extra.contains(path) { open.append((UsageRow(path: path, bytes: 0), level)) }
            case FTS_DP:
                leave(level: level, bytes: node.fts_statp.pointee.st_blocks * 512, readable: true)
            case FTS_DNR:
                issue(String(cString: node.fts_path))
                leave(level: level, bytes: 0, readable: false)
            case FTS_ERR, FTS_NS:
                issue(String(cString: node.fts_path))
                if !open.isEmpty { open[open.count - 1].row.complete = false }
            case FTS_DC:
                continue
            default:
                let info = node.fts_statp.pointee
                if info.st_nlink > 1, !hardLinks.insert(info.st_ino).inserted { continue }
                let bytes = info.st_blocks * 512
                if level == 1, bytes >= minimumBytes {
                    rows.append(UsageRow(path: String(cString: node.fts_path), bytes: bytes))
                }
                if !open.isEmpty { open[open.count - 1].row.bytes += bytes }
            }
        }
        return []
    }
}
