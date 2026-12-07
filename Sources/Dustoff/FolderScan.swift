import Darwin
import Foundation

/// 스캔이 어디까지 왔는지.
struct ScanProgress: Equatable {
    /// 끝낸 최상위 항목 수와 전체 수. 앱 스캔에서는 앱의 수다.
    var done: Int
    var total: Int
    /// 지금 보고 있는 최상위 항목의 이름.
    var current: String
    /// 지금까지 확인한 파일과 폴더 수.
    var visited = 0
    var fraction: Double? { total > 0 ? min(1, max(0, Double(done) / Double(total))) : nil }
}

enum FolderScan {
    private struct Subtree {
        var bytes: Int64 = 0
        var newest: Date?
        // An excluded or unreadable descendant makes moving the containing folder unsafe.
        var complete = true
        static var excluded: Self { Self(complete: false) }
    }

    private static let homeContainers = Set(["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public"])
    private static let syncMarkers = Set([".dropbox", ".dropbox.cache", ".stfolder", ".sync", ".owncloudsync.log"])
    private static let cloudNames = [
        "icloud drive", "dropbox", "onedrive", "google drive", "googledrive", "box", "box sync",
        "nextcloud", "owncloud", "synologydrive", "megasync", "pcloud drive",
    ]

    /// 폴더나 파일의 크기와, 안에 든 파일 중 가장 최근 변경일.
    struct Fingerprint: Equatable {
        let bytes: Int64
        let newest: Date?
    }

    /// 오래된 폴더(`.folders`)와, 나이와 상관없이 기준보다 큰 파일(`.files`)을 함께 돌려준다.
    static func items(home: URL, days: Int, minimumBytes: Int64, issue: (String) -> Void,
                      progress: (ScanProgress) -> Void = { _ in }) -> [Item] {
        scan(home: home, days: days, minimumBytes: minimumBytes, from: nil, issue: issue, progress: progress).items
    }

    /// 스캔과 같은 규칙으로 한 곳만 다시 훑는다. 옮기기 직전에 스캔 때와 달라졌는지 확인하는 데 쓴다.
    /// 통째로 옮기면 안 되는 것(숨김 항목, 링크, 읽지 못한 곳 등)이 들어 있으면 nil이다.
    static func fingerprint(of path: String, home: URL) -> Fingerprint? {
        guard !PhotoLibrary.excludesPath(path) else { return nil }
        let tree = scan(home: home, days: 0, minimumBytes: .max, from: path, issue: { _ in }, progress: { _ in }).tree
        return tree.complete ? Fingerprint(bytes: tree.bytes, newest: tree.newest) : nil
    }

    enum FileKind: Int {
        case video, other, companion

        private static let videos: Set<String> = ["mp4", "mov", "mkv", "webm", "m4v", "avi", "mpeg", "mpg", "m2ts", "mts", "flv", "wmv", "ogv", "3gp", "vob", "mxf"]
        private static let companions: Set<String> = ["vtt", "srt", "ass", "ssa", "json"]
        init(name: String) {
            let ext = (name as NSString).pathExtension.lowercased()
            self = Self.videos.contains(ext) ? .video : Self.companions.contains(ext) ? .companion : .other
        }
    }

    struct FileQuery: Equatable {
        let name: String
        let folder: String?
        var offset = 0
        var videosOnly = false
        static let limit = 200

        // 한글 이름과 이를 로마자로 표기한 경로를 함께 찾는다.
        var terms: [String] {
            let text = name.precomposedStringWithCanonicalMapping
            guard text.range(of: "[가-힣]", options: .regularExpression) != nil,
                  let roman = text.applyingTransform(.toLatin, reverse: false), roman != text else { return [text] }
            return [text, roman]
        }
    }

    struct IndexedFile {
        let name: String
        let bytes: Int64
        let modified: Date
        let fileID: FileID?
        let kind: FileKind

        func item(in parent: String, home: String?, requested: Bool) -> Item {
            let path = parent + "/" + name
            let installer = ["dmg", "pkg"].contains((name as NSString).pathExtension.lowercased())
            let entry = PathEntry(path: path, bytes: bytes, fileID: fileID,
                                  caution: installer ? L("다시 받을 수 있는지 확인하세요", "Check you can download it again") : L("원본일 수 있음", "May be an original"))
            return Item(category: .files, name: display(path, home: home), lastDate: modified,
                        paths: [entry], regenerable: installer, requestedFile: requested)
        }
    }

    struct FileIndex {
        // 같은 폴더의 긴 절대 경로는 한 번만 보관한다.
        var directories: [String: [IndexedFile]] = [:]

        func page(_ query: FileQuery, home: String, excluding roots: Set<String>) -> [Item] {
            let terms = query.terms
            let pathQuery = terms.contains { $0.contains("/") }
            func containsTerm(_ text: String) -> Bool { terms.contains { text.localizedCaseInsensitiveContains($0) } }
            var hits: [(parent: String, file: IndexedFile)] = []
            for (parent, files) in directories {
                if Task.isCancelled { return [] }
                if query.videosOnly && !files.contains(where: { $0.kind == .video }) { continue }
                if let scope = query.folder, parent != scope && !parent.hasPrefix(scope + "/") { continue }
                if !roots.isEmpty, roots.contains(parent) || Model.hasAncestor(of: parent, in: roots) { continue }
                let relative = display(parent, home: home)
                let entireFolder = query.name.isEmpty || containsTerm(relative)
                for file in files where !query.videosOnly || file.kind == .video {
                    if entireFolder || containsTerm(pathQuery ? relative + "/" + file.name : file.name) {
                        if !roots.isEmpty, roots.contains(parent + "/" + file.name) { continue }
                        hits.append((parent, file))
                    }
                }
            }
            hits.sort { lhs, rhs in
                if lhs.file.kind != rhs.file.kind { return lhs.file.kind.rawValue < rhs.file.kind.rawValue }
                if lhs.file.bytes != rhs.file.bytes { return lhs.file.bytes > rhs.file.bytes }
                return lhs.parent == rhs.parent ? lhs.file.name < rhs.file.name : lhs.parent < rhs.parent
            }
            return hits.dropFirst(query.offset).prefix(FileQuery.limit + 1).map { $0.file.item(in: $0.parent, home: home, requested: true) }
        }
    }

    private static func display(_ path: String, home: String?) -> String {
        guard let home, path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }

    /// `skipping`의 폴더는 들어가지 않고, 그 폴더를 품은 상위 폴더도 후보로 내놓지 않는다.
    static func inventory(home: URL, days: Int, minimumBytes: Int64, external: Bool = false, skipping: Set<FileID> = [],
                          issue: (String) -> Void, progress: (ScanProgress) -> Void) -> (items: [Item], index: FileIndex) {
        let result = scan(home: home, days: days, minimumBytes: minimumBytes, from: nil, buildIndex: true, external: external, skipping: skipping,
                          issue: issue, progress: progress)
        return (result.items, result.index)
    }

    private static func scan(home: URL, days: Int, minimumBytes: Int64, from start: String?, buildIndex: Bool = false, external: Bool = false,
                             skipping: Set<FileID> = [],
                             issue: (String) -> Void, progress: (ScanProgress) -> Void) -> (items: [Item], tree: Subtree, index: FileIndex) {
        var index = FileIndex()
        let cutoff = Date.now.addingTimeInterval(-Double(days) * 86_400)
        let homePath = home.standardizedFileURL.path
        // 홈 자체는 시스템이 지정한 출발점이다. 결과에는 사용자가 아는 홈 경로를 남긴다.
        let rootPath = external ? homePath : home.resolvingSymlinksInPath().path
        let displayHome = external ? nil : homePath
        guard !PhotoLibrary.excludesPath(homePath), !PhotoLibrary.excludesPath(rootPath) else { return ([], .excluded, index) }
        var root = stat()
        guard lstat(rootPath, &root) == 0 else {
            issue(homePath)
            return ([], .excluded, index)
        }
        var found: [Item] = []
        // 큰 파일은 상위 폴더가 목록에 올라도 지워지지 않게 따로 모은다.
        var files: [Item] = []

        func record(_ path: String, _ tree: Subtree, regenerable: Bool) {
            let entry = PathEntry(path: path, bytes: tree.bytes, fileID: FileID(path),
                                  caution: regenerable ? nil : L("원본일 수 있음", "May be an original"))
            let displayPath = display(path, home: displayHome)
            found.append(Item(category: .folders, name: displayPath, lastDate: tree.newest,
                              paths: [entry], regenerable: regenerable))
        }

        // 홈 바로 아래 항목을 몇 번째 보고 있는지 알리고, 큰 폴더 안에서는 확인한 개수로 움직임을 보여준다.
        var visited = 0
        var position = ScanProgress(done: 0, total: 0, current: "")

        func walk(_ path: String, parent: String, name: String, depth: Int) -> Subtree {
            guard !Task.isCancelled, !PhotoLibrary.excludes(name, in: parent) else { return .excluded }
            if depth > 0 {
                visited += 1
                if visited % 2_000 == 0 {
                    position.visited = visited
                    progress(position)
                }
            }
            let diskPath = depth == 0 ? rootPath : path
            var info = stat()
            guard lstat(diskPath, &info) == 0 else {
                issue(path)
                return .excluded
            }
            guard info.st_dev == root.st_dev, info.st_flags & UInt32(SF_DATALESS | SF_FIRMLINK) == 0 else { return .excluded }
            if !skipping.isEmpty, skipping.contains(FileID(info)) { return .excluded }

            if depth > 0 && (name.hasPrefix(".") || info.st_flags & UInt32(UF_HIDDEN) != 0) { return .excluded }
            let bytes = info.st_blocks * 512
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                guard info.st_nlink == 1, !name.hasSuffix(".icloud") else { return .excluded }
                let mtime = info.st_mtimespec
                let modified = Date(timeIntervalSince1970: Double(mtime.tv_sec) + Double(mtime.tv_nsec) / 1e9)
                if buildIndex || bytes >= minimumBytes {
                    let file = IndexedFile(name: name, bytes: bytes, modified: modified, fileID: FileID(info), kind: FileKind(name: name))
                    if buildIndex { index.directories[parent, default: []].append(file) }
                    if bytes >= minimumBytes {
                        files.append(file.item(in: parent, home: displayHome, requested: false))
                    }
                }
                return Subtree(bytes: bytes, newest: modified)
            case S_IFDIR:
                break
            default:
                return .excluded
            }

            if depth > 0 {
                let lower = name.lowercased()
                guard !(depth == 1 && ["library", "applications"].contains(lower)),
                      !lower.hasSuffix(".app"),
                      !cloudNames.contains(where: { lower == $0 || lower.hasPrefix($0 + " ") || lower.hasPrefix($0 + "-") })
                else { return .excluded }
            }
            let url = URL(fileURLWithPath: diskPath, isDirectory: true)
            do {
                let flags = try url.resourceValues(forKeys: [.isPackageKey, .isUbiquitousItemKey, .isHiddenKey])
                guard flags.isPackage != true, flags.isUbiquitousItem != true, flags.isHidden != true else { return .excluded }
            } catch {
                issue(path)
                return .excluded
            }
            guard let children = DirectoryEntries.names(at: diskPath, issue: issue) else { return .excluded }
            guard syncMarkers.isDisjoint(with: children) else { return .excluded }

            var tree = Subtree(bytes: bytes)
            let firstChild = found.endIndex
            for (index, child) in children.enumerated() {
                guard !Task.isCancelled else { return .excluded }
                if depth == 0, !PhotoLibrary.excludes(child, in: path) {
                    position = ScanProgress(done: index, total: children.count, current: child, visited: visited)
                    progress(position)
                }
                let sub = walk(path + "/" + child, parent: path, name: child, depth: depth + 1)
                tree.complete = tree.complete && sub.complete
                tree.bytes += sub.bytes
                if let date = sub.newest, tree.newest.map({ date > $0 }) ?? true { tree.newest = date }
            }
            if depth == 0 {
                progress(ScanProgress(done: children.count, total: children.count, current: "", visited: visited))
            }
            if depth > 0, !(depth == 1 && homeContainers.contains(name)),
               tree.complete, tree.bytes >= minimumBytes, let newest = tree.newest, newest < cutoff {
                found.removeSubrange(firstChild...)
                let regenerable = ["node_modules", "__pycache__"].contains(name)
                    || (children.contains("CMakeCache.txt") && children.contains("CMakeFiles"))
                    || (name == "_cacache" && children.contains("content-v2") && children.contains("index-v5"))
                record(path, tree, regenerable: regenerable)
            }
            return tree
        }

        let tree: Subtree
        if let start {
            let parts = start.hasPrefix(homePath + "/") ? start.dropFirst(homePath.count + 1).split(separator: "/") : []
            tree = parts.isEmpty ? .excluded : walk(start, parent: (start as NSString).deletingLastPathComponent, name: String(parts[parts.count - 1]), depth: parts.count)
        } else {
            tree = walk(homePath, parent: home.deletingLastPathComponent().path, name: home.lastPathComponent, depth: 0)
        }
        return (Task.isCancelled ? [] : found + files, tree, index)
    }
}
