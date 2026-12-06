import Darwin
import Foundation

/// 연결된 앱을 찾지 못한 Library 파일. 지운 앱이 남긴 것일 수도 있고,
/// 명령줄 도구나 찾지 못한 곳에 설치된 앱이 지금 쓰는 것일 수도 있다. 그래서 전부 직접 골라야만 담긴다.
enum Leftovers {
    static let caution = L("사용 중일 수 있음", "May still be in use")

    /// `installed`는 이 맥에서 찾은 모든 앱의 번들 ID다. 오탐을 줄이려고 보수적으로 고른다.
    /// - 이름이 번들 ID 모양인 것만 본다. "Google"처럼 이름만 있는 폴더는 판단하지 않는다.
    /// - 앞 두 마디(예: com.adobe)가 설치된 앱과 같으면 그 개발사의 것으로 보고 뺀다.
    static func items(library: URL, installed: Set<String>, issue: (String) -> Void,
                      progress: (ScanProgress) -> Void = { _ in }) -> [Item] {
        let vendors = Set(installed.compactMap(vendor))
        var groups: [String: (name: String, paths: [PathEntry])] = [:]
        for (index, domain) in AppInventory.domains.enumerated() where !Task.isCancelled {
            progress(ScanProgress(done: index, total: AppInventory.domains.count, current: domain))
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
    /// 제외되거나 읽지 못한 하위 폴더가 있으면 false. 이때 크기는 실제보다 작다.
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
        let root = home.standardizedFileURL.path
        guard !PhotoLibrary.excludesPath(root) else { return [] }
        var rootInfo = stat()
        guard lstat(root, &rootInfo) == 0, rootInfo.st_mode & S_IFMT == S_IFDIR else { issue(root); return [] }
        guard let children = DirectoryEntries.names(at: root, issue: issue) else { return [] }
        let topLevel = children.filter { !PhotoLibrary.excludes($0, in: root) }
        var position = ScanProgress(done: 0, total: topLevel.count, current: "")
        var rows: [UsageRow] = []
        var hardLinks = Set<ino_t>()

        func walk(_ name: String, parent: String, depth: Int) -> UsageRow {
            let path = parent + "/" + name
            // Filter the directory entry before lstat can trigger a macOS privacy request.
            guard !Task.isCancelled, !PhotoLibrary.excludes(name, in: parent) else {
                return UsageRow(path: path, bytes: 0, complete: false)
            }
            position.visited += 1
            if depth == 1 {
                position.current = name
                progress(position)
            } else if position.visited % 2_000 == 0 {
                progress(position)
            }

            var info = stat()
            guard lstat(path, &info) == 0 else {
                issue(path)
                return UsageRow(path: path, bytes: 0, complete: false)
            }
            if info.st_dev != rootInfo.st_dev { return UsageRow(path: path, bytes: 0) }
            let isDirectory = info.st_mode & S_IFMT == S_IFDIR
            if !isDirectory, info.st_nlink > 1, !hardLinks.insert(info.st_ino).inserted {
                return UsageRow(path: path, bytes: 0)
            }
            var row = UsageRow(path: path, bytes: info.st_blocks * 512)
            if isDirectory {
                if let names = DirectoryEntries.names(at: path, issue: issue) {
                    for name in names where !Task.isCancelled {
                        let child = walk(name, parent: path, depth: depth + 1)
                        row.bytes += child.bytes
                        row.complete = row.complete && child.complete
                    }
                } else { row.complete = false }
            }
            if (depth == 1 || (isDirectory && (depth == 2 || extra.contains(path)))),
               row.bytes >= minimumBytes || (isDirectory && extra.contains(path)) { rows.append(row) }
            return row
        }

        var total = UsageRow(path: root, bytes: rootInfo.st_blocks * 512, complete: topLevel.count == children.count)
        for name in topLevel {
            guard !Task.isCancelled else { return [] }
            let row = walk(name, parent: root, depth: 1)
            total.bytes += row.bytes
            total.complete = total.complete && row.complete
            position.done += 1
        }
        guard !Task.isCancelled else { return [] }
        position.current = ""
        progress(position)
        rows.append(total)
        return rows
    }
}
