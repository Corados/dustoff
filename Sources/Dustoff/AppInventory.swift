import CoreServices
import Darwin
import Foundation

enum AppInventory {
    /// ~/Library에서 앱이 자기 파일을 두는 곳. 이 밖의 Library 경로는 찾지도 옮기지도 않는다.
    static let domains = ["Caches", "Application Support", "Containers", "Group Containers",
                          "Preferences", "Logs", "Saved Application State"]

    /// Nested install directories are common, but helpers inside an app belong to its bundle.
    static func urls(roots: [URL], issue: (String) -> Void) -> [URL] {
        var apps = Set<URL>()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey]
        var pending = roots.filter { kind($0, issue: issue) == S_IFDIR }
        while !Task.isCancelled, let directory = pending.popLast() {
            for url in children(of: directory, issue: issue) where !url.lastPathComponent.hasPrefix(".") {
                do {
                    let info = try url.resourceValues(forKeys: Set(keys))
                    guard info.isSymbolicLink != true, info.isDirectory == true, info.isHidden != true else { continue }
                    if url.pathExtension.lowercased() == "app" {
                        apps.insert(url.standardizedFileURL)
                    } else if info.isPackage != true {
                        pending.append(url)
                    }
                } catch { issue(url.path) }
            }
        }
        return apps.sorted { $0.path < $1.path }
    }

    /// 앱의 번들 ID를 디스크에서 바로 읽는다. `Bundle`은 한 번 읽은 값을 기억하므로,
    /// 스캔한 뒤 앱이 바뀌었는지 다시 확인하는 데는 쓸 수 없다.
    static func identifier(_ app: URL) -> String? {
        (CFBundleCopyInfoDictionaryInDirectory(app as CFURL) as? [String: Any])?["CFBundleIdentifier"] as? String
    }

    /// Spotlight가 아는 모든 앱의 번들 ID. 검색에서 제외한 폴더나 색인이 꺼진 볼륨의 앱은 빠질 수 있다.
    static func indexedIdentifiers() -> Set<String> {
        let search = "kMDItemContentType == 'com.apple.application-bundle'" as CFString
        guard let query = MDQueryCreate(nil, search, nil, nil),
              MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        var ids = Set<String>()
        for index in 0..<MDQueryGetResultCount(query) {
            guard let pointer = MDQueryGetResultAtIndex(query, index) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(pointer).takeUnretainedValue()
            if let id = MDItemCopyAttribute(item, kMDItemCFBundleIdentifier) as? String { ids.insert(id) }
        }
        return ids
    }

    static func paths(for app: URL, library: URL, issue: (String) -> Void) -> [PathEntry] {
        guard kind(app, issue: issue) == S_IFDIR,
              let bundleEntry = measure(app, issue: issue) else { return [] }
        var result = [bundleEntry]
        guard kind(library, issue: issue) == S_IFDIR else { return result }
        let bundle = Bundle(url: app)
        let identifier = bundle?.bundleIdentifier.flatMap(safeComponent)
        let names = Set([app.deletingPathExtension().lastPathComponent,
                         bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String,
                         bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String]
            .compactMap { $0.flatMap(safeComponent)?.lowercased() })
        let nameOnly = L("이름만 일치", "Name match only")
        let shared = L("다른 앱과 공유될 수 있음", "May be shared with other apps")
        // 번들 ID가 정확히 맞아도 문서나 데이터베이스가 들어 있을 수 있는 곳이다.
        let data = L("앱 데이터일 수 있음", "May hold app data")
        let home = library.deletingLastPathComponent().path
        func append(_ url: URL, caution: String?) {
            // AI 도구의 프로필 폴더에는 로그인과 작업 데이터가 들어 있다. 앱 관련 파일로 통째로 내놓지 않는다.
            guard !Task.isCancelled, !AIStorage.protects(url.path, home: home), let type = kind(url, issue: issue),
                  type == S_IFREG || type == S_IFDIR,
                  var entry = measure(url, issue: issue) else { return }
            entry.caution = caution
            result.append(entry)
        }

        for domain in domains where !Task.isCancelled {
            let directory = library.appendingPathComponent(domain)
            guard kind(directory, issue: issue) == S_IFDIR else { continue }
            for entry in children(of: directory, issue: issue) {
                let suffix = domain == "Preferences" ? ".plist" : domain == "Saved Application State" ? ".savedstate" : ""
                let filename = entry.lastPathComponent.lowercased()
                guard filename.hasSuffix(suffix) else { continue }
                let stem = String(filename.dropLast(suffix.count))
                let id = identifier?.lowercased()
                if stem == id {
                    append(entry, caution: domain == "Group Containers" ? shared
                        : domain == "Application Support" || domain == "Containers" ? data : nil)
                } else if domain == "Group Containers", let id, stem.hasSuffix("." + id) {
                    append(entry, caution: shared)
                } else if names.contains(stem) {
                    append(entry, caution: nameOnly)
                } else if ["Application Support", "Caches", "Logs"].contains(domain),
                          let rule = ideDirectory(for: identifier), stem == rule.vendor,
                          kind(entry, issue: issue) == S_IFDIR {
                    for child in children(of: entry, issue: issue) {
                        if child.lastPathComponent.range(of: rule.pattern, options: .regularExpression) != nil {
                            append(child, caution: nameOnly)
                        }
                    }
                }
            }
        }
        return result
    }

    static func children(of url: URL, issue: (String) -> Void) -> [URL] {
        let path = url.path
        guard !PhotoLibrary.excludesPath(path), let names = DirectoryEntries.names(at: path, issue: issue) else { return [] }
        return names.filter { !PhotoLibrary.excludes($0, in: path) }.map {
            url.appendingPathComponent($0, isDirectory: false)
        }
    }

    private static func safeComponent(_ value: String) -> String? {
        value.isEmpty || value == "." || value == ".." || value.contains("/") ? nil : value
    }

    private static func ideDirectory(for identifier: String?) -> (vendor: String, pattern: String)? {
        switch identifier?.lowercased() {
        case "com.google.android.studio":
            ("google", #"^AndroidStudio(?:Preview)?[0-9]+(?:\.[0-9]+)*$"#)
        case "com.jetbrains.intellij":
            ("jetbrains", #"^IntelliJIdea[0-9]+(?:\.[0-9]+)*$"#)
        case "com.jetbrains.intellij.ce":
            ("jetbrains", #"^IdeaIC[0-9]+(?:\.[0-9]+)*$"#)
        default: nil
        }
    }

    static func kind(_ url: URL, issue: (String) -> Void) -> mode_t? {
        guard !PhotoLibrary.excludesPath(url.path) else { return nil }
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno != ENOENT { issue(url.path) }
            return nil
        }
        return info.st_mode & S_IFMT
    }

    /// Physical traversal counts allocated 512-byte blocks once per inode on this volume.
    /// AI 저장공간은 허용된 폴더를 열어 넘긴다. 경로는 표시와 서명에만 쓰고 다른 볼륨은 측정 실패로 본다.
    static func measure(_ url: URL, openedDirectory: Int32? = nil, issue: (String) -> Void) -> PathEntry? {
        let strict = openedDirectory != nil
        let root = strict ? url.path : url.standardizedFileURL.path
        guard !PhotoLibrary.excludesPath(root) else { return nil }
        let parent = openedDirectory ?? AT_FDCWD
        let name = strict ? "." : root
        var rootInfo = stat()
        guard fstatat(parent, name, &rootInfo, AT_SYMLINK_NOFOLLOW) == 0 else { issue(root); return nil }
        var bytes: Int64 = 0
        var linkedBytes: Int64 = 0
        var newest: Date?
        var hardLinks = Set<ino_t>()
        // strict일 때만: 안에 든 모든 항목의 이름·크기·변경 시각을 합친 값. 순서와 무관하게 더한다.
        var signature: UInt64 = 0
        func sign(_ path: String, _ info: stat) {
            var hash: UInt64 = 14_695_981_039_346_656_037
            func mix(_ value: UInt64) {
                for shift in stride(from: 0, to: 64, by: 8) { hash = (hash ^ ((value >> UInt64(shift)) & 0xff)) &* 1_099_511_628_211 }
            }
            for byte in path.dropFirst(root.count).utf8 { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
            mix(UInt64(info.st_ino)); mix(UInt64(bitPattern: Int64(info.st_size))); mix(UInt64(info.st_mode))
            mix(UInt64(bitPattern: Int64(info.st_mtimespec.tv_sec))); mix(UInt64(bitPattern: Int64(info.st_mtimespec.tv_nsec)))
            signature &+= hash
        }

        func count(_ path: String, parent: Int32, name: String, info: stat) -> Bool {
            guard !Task.isCancelled else { return false }
            if info.st_dev != rootInfo.st_dev { return !strict }
            if strict { sign(path, info) }
            let time = info.st_mtimespec
            let modified = Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
            if info.st_mode & S_IFMT == S_IFDIR {
                if strict, newest.map({ modified > $0 }) ?? true { newest = modified }
                guard let directory = DirectoryEntries.openDirectory(name, at: parent) else { issue(path); return false }
                defer { closedir(directory) }
                let fd = dirfd(directory)
                var opened = stat()
                guard fstat(fd, &opened) == 0, FileID(opened) == FileID(info),
                      let names = DirectoryEntries.names(in: directory) else { issue(path); return false }
                // Do not propose moving a parent folder that contains a photo library.
                for name in names {
                    guard !Task.isCancelled, !PhotoLibrary.excludes(name, in: path) else { return false }
                    let child = path + "/" + name
                    var childInfo = stat()
                    guard fstatat(fd, name, &childInfo, AT_SYMLINK_NOFOLLOW) == 0 else { issue(child); return false }
                    guard count(child, parent: fd, name: name, info: childInfo) else { return false }
                }
                if strict {
                    // 하위 폴더가 교체되거나 열거 중 항목이 바뀌었으면 이전 트리의 합계를 버린다.
                    var current = stat()
                    guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0, FileID(current) == FileID(info),
                          current.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
                          current.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec else { issue(path); return false }
                }
            } else {
                if newest.map({ modified > $0 }) ?? true { newest = modified }
                if info.st_nlink > 1, !hardLinks.insert(info.st_ino).inserted {
                    linkedBytes += info.st_blocks * 512
                    return true
                }
            }
            bytes += info.st_blocks * 512
            return true
        }

        guard count(root, parent: parent, name: name, info: rootInfo), !Task.isCancelled else { return nil }
        return PathEntry(path: root, bytes: bytes, fileID: FileID(rootInfo), modified: newest, linkedBytes: linkedBytes,
                         signature: strict ? signature : nil)
    }
}
