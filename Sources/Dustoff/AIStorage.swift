import AppKit
import Darwin

/// AI 도구가 쓰는 저장공간. 여기 적어 둔 경로만 보고, 파일 내용은 열지 않는다.
/// 대화 기록·로그인·설정이 든 폴더는 훑지 않는다. 금지 목록으로 걸러 내는 방식이 아니라
/// 허용한 경로만 찾아가는 방식이라, 도구가 새 파일을 만들어도 기본으로 보호된다.
enum AIStorage {
    enum Tool: String, CaseIterable, Sendable {
        case claude, codex

        /// `~/Library/Application Support` 아래의 프로필 폴더 이름.
        var profile: String { self == .claude ? "Claude" : "Codex" }
        var profileComponents: [String] { ["Library", "Application Support", profile] }
        var bundleID: String { self == .claude ? "com.anthropic.claudefordesktop" : "com.openai.codex" }
    }

    /// 휴지통으로 옮길 수 있는지 검증해 볼 캐시 폴더. 프로필 폴더 바로 아래에 있다.
    struct Cache: Hashable, Sendable {
        let tool: Tool
        let folder: String

        var components: [String] { tool.profileComponents + [folder] }

        var name: String {
            switch folder {
            case "Cache": L("\(tool.profile) 웹 캐시", "\(tool.profile) web cache")
            case "GPUCache": L("\(tool.profile) 그래픽 캐시", "\(tool.profile) graphics cache")
            default: L("\(tool.profile) 코드 캐시", "\(tool.profile) code cache")
            }
        }

        var caution: String {
            folder == "Cache"
                ? L("다음에 화면을 열 때 일부 데이터를 다시 다운로드할 수 있습니다. 연결이 느리면 로딩이 늦어지고, 오프라인에서는 일부 화면을 불러오지 못할 수 있습니다.",
                    "Some data may be downloaded again the next time you open a screen. Loading is slower on a slow connection, and some screens may not load offline.")
                : L("다음 실행 때 다시 만들며 첫 로딩이 잠시 느려질 수 있음", "Rebuilt on the next launch; the first load may be a little slower")
        }
    }

    static let caches = [
        Cache(tool: .claude, folder: "Code Cache"), Cache(tool: .claude, folder: "GPUCache"), Cache(tool: .claude, folder: "Cache"),
        Cache(tool: .codex, folder: "Code Cache"), Cache(tool: .codex, folder: "GPUCache"),
    ]

    /// 사람이 직접 검증한 앱 버전과 캐시 폴더의 조합.
    struct Verified: Hashable, Sendable {
        let tool: Tool
        let build: String
        let folder: String
    }

    /// 여기 있는 조합만 휴지통으로 옮길 수 있다. 나머지는 용량만 보여준다.
    /// 별도 macOS 사용자나 일회용 VM에서 `docs/ai-storage-verification.md`의 절차를 통과한 조합만 추가한다.
    static let verified: Set<Verified> = []

    /// 캐시를 쓰는 앱의 지금 상태.
    struct Owner: Equatable, Sendable {
        /// 설치된 앱의 버전. 읽지 못했으면 nil.
        var build: String?
        /// 앱이나 그 도우미 프로세스가 떠 있는지.
        var running: Bool
    }

    /// 테스트에서 검증 목록과 앱 상태를 바꿔 끼운다.
    struct Environment {
        var verified = AIStorage.verified
        /// 앱을 찾지 못해 상태를 알 수 없으면 nil.
        var owner: @MainActor (Tool) -> Owner? = AIStorage.installedOwner
    }

    @MainActor static func installedOwner(_ tool: Tool) -> Owner? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: tool.bundleID) else { return nil }
        // `Bundle`은 값을 기억하므로, 앱이 업데이트된 뒤에도 맞게 읽으려고 디스크에서 바로 읽는다.
        let info = CFBundleCopyInfoDictionaryInDirectory(app as CFURL) as? [String: Any]
        let applications = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
            .map { (id: $0.bundleIdentifier, path: $0.bundleURL?.standardizedFileURL.path) }
        guard let running = isRunning(app: app.standardizedFileURL.path, bundleID: tool.bundleID, applications: applications,
                                      processes: processPaths()) else { return nil }
        return Owner(build: build(version: info?["CFBundleShortVersionString"] as? String, number: info?["CFBundleVersion"] as? String),
                     running: running)
    }

    /// 검증 목록과 맞춰 보는 이름. 표시 버전이 같아도 빌드 번호가 다르면 다른 빌드다.
    /// 앱이 적어 둔 글자를 화면과 AI에게 그대로 넘기지 않도록, 버전에 쓰는 글자만 받는다.
    static func build(version: String?, number: String?) -> String? {
        func clean(_ text: String?) -> String? {
            guard let text, !text.isEmpty, text.count <= 32,
                  text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }) else { return nil }
            return text
        }
        guard let version = clean(version), let number = clean(number) else { return nil }
        return version == number ? version : "\(version) (\(number))"
    }

    /// 앱이나 그 도우미가 떠 있는지. 도우미는 앱 목록에 안 나올 수 있어서 프로세스의 실행 파일 위치도 본다.
    /// 프로세스 목록을 얻지 못하면 알 수 없다(nil).
    static func isRunning(app: String, bundleID: String, applications: [(id: String?, path: String?)], processes: Processes?) -> Bool? {
        guard let processes else { return nil }
        let inside = app + "/"
        // 다른 자리에 있는 같은 앱의 도우미도 막으려고 앱 폴더 이름으로도 찾는다.
        let folder = "/" + (app as NSString).lastPathComponent + "/"
        if processes.paths.contains(where: { $0.hasPrefix(inside) || $0.contains(folder) }) { return true }
        // 실행 파일 위치를 읽지 못한 프로세스(예: 업데이트로 지워진 실행 파일)는 이름이 앱 이름으로 시작하면 그 앱의 것으로 본다.
        let title = ((app as NSString).lastPathComponent as NSString).deletingPathExtension
        if processes.names.contains(where: { $0.hasPrefix(title) }) { return true }
        return applications.contains { application in
            if let id = application.id, id == bundleID || id.hasPrefix(bundleID + ".") { return true }
            return application.path.map { ($0 + "/").hasPrefix(inside) } ?? false
        }
    }

    /// 지금 떠 있는 프로세스들의 실행 파일 경로. 열린 파일을 훑는 것이 아니라 실행 파일의 위치만 읽는다.
    struct Processes: Equatable {
        /// 실행 파일의 경로.
        var paths: [String] = []
        /// 경로를 읽지 못한 프로세스의 이름.
        var names: [String] = []
    }

    /// 이 사용자의 프로세스만 본다. 캐시를 쓰는 도우미는 같은 사용자로 돈다.
    static func processPaths() -> Processes? {
        let user = UInt32(getuid())
        let capacity = proc_listpids(UInt32(PROC_UID_ONLY), user, nil, 0)
        guard capacity > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(capacity) / MemoryLayout<pid_t>.size + 64)
        let bytes = proc_listpids(UInt32(PROC_UID_ONLY), user, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard bytes > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        var title = [CChar](repeating: 0, count: 256)
        return paths(of: pids.prefix(Int(bytes) / MemoryLayout<pid_t>.size).filter { $0 > 0 }, path: { pid in
            errno = 0
            return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? (String(cString: buffer), 0) : (nil, errno)
        }, name: { pid in
            proc_name(pid, &title, UInt32(title.count)) > 0 ? String(cString: title) : nil
        })
    }

    /// 그사이 끝난 프로세스(ESRCH)는 건너뛴다. 실행 파일 위치를 읽지 못한 프로세스는 이름으로 남긴다.
    /// 위치도 이름도 알 수 없는 프로세스가 하나라도 있으면, 그것이 도우미일 수 있으므로 알 수 없는 것으로 본다(nil).
    static func paths(of pids: [pid_t], path: (pid_t) -> (path: String?, error: Int32), name: (pid_t) -> String?) -> Processes? {
        var found = Processes()
        for pid in pids {
            let result = path(pid)
            if let path = result.path {
                found.paths.append(path)
            } else if result.error != ESRCH {
                guard let name = name(pid), !name.isEmpty else { return nil }
                found.names.append(name)
            }
        }
        return found
    }

    /// 용량만 보여주는 행. 고를 수 없고, 휴지통 이동 목록과 합계에 들어가지 않는다.
    struct Row: Identifiable, Equatable {
        enum Measure: Equatable {
            case bytes(Int64)
            /// 읽지 못한 곳이 있다. 0이나 일부 합계로 보여주지 않는다.
            case unreadable
            /// 링크이거나 다른 볼륨이라 따라가지 않았다.
            case notFollowed
        }

        let name: String
        let path: String
        var measure: Measure
        let reason: String
        /// 캐시만 해당: 옮기면 어떻게 되는지. 지금은 옮길 수 없는 캐시에도 같은 안내를 보여준다.
        var caution: String?
        var id: String { path }
        var bytes: Int64? { if case .bytes(let bytes) = measure { bytes } else { nil } }
    }

    private struct Store {
        let name: String
        let components: [String]
        let reason: String
    }

    private static var stores: [Store] {
        [
            Store(name: L("Ollama 모델", "Ollama models"), components: [".ollama", "models"],
                  reason: L("오프라인 작업이나 다른 프로젝트가 쓰는 모델일 수 있고, 직접 만든 모델은 다시 받을 수 없어 Dustoff에서 옮기지 않습니다.",
                            "Offline work or other projects may depend on these models, and models you built cannot be downloaded again, so Dustoff doesn't move them.")),
            Store(name: L("Hugging Face Hub 저장소", "Hugging Face Hub storage"), components: [".cache", "huggingface", "hub"],
                  reason: L("모델과 데이터셋, 함께 쓰는 파일이 섞여 있고 다른 프로젝트가 쓸 수 있어 Dustoff에서 옮기지 않습니다.",
                            "It mixes models, datasets and shared files that other projects may use, so Dustoff doesn't move it.")),
            Store(name: L("Claude 작업용 가상 머신", "Claude virtual machine"), components: ["Library", "Application Support", "Claude", "vm_bundles"],
                  reason: L("Claude 작업용 가상 디스크가 포함되어 있어 Dustoff에서 옮기지 않습니다.",
                            "It contains the virtual disk Claude works in, so Dustoff doesn't move it.")),
        ]
    }

    /// 캐시를 지금 옮길 수 없는 이유.
    enum Hold: Equatable {
        case unknownOwner, unverified, running, unexpected

        func reason(_ tool: Tool) -> String {
            switch self {
            case .unknownOwner:
                L("이 캐시를 쓰는 앱을 찾지 못해 상태를 확인할 수 없습니다. 용량만 표시합니다.", "The app that uses this cache wasn't found, so its state can't be checked. Size only.")
            case .unverified:
                // 앱이 적어 둔 버전 글자는 화면과 AI에게 내보내지 않는다. 검증 목록과 맞춰 보는 데만 쓴다.
                L("설치된 앱 버전에서는 옮겨도 되는지 아직 검증되지 않아 용량만 표시합니다.",
                  "Moving it hasn't been verified for the installed app version, so only its size is shown.")
            case .running:
                L("\(tool.profile) 앱이 실행 중입니다. 앱을 완전히 종료하고 다시 조사하면 옮길 수 있습니다.",
                  "\(tool.profile) is running. Quit it completely and scan again to move this.")
            case .unexpected:
                L("예상하지 못한 항목이 들어 있어 옮기지 않습니다.", "It contains something unexpected, so Dustoff doesn't move it.")
            }
        }
    }

    static func path(_ home: String, _ components: [String]) -> String { home + "/" + components.joined(separator: "/") }

    static func hold(_ cache: Cache, home: String, verified: Set<Verified>, owner: Owner?) -> Hold? {
        guard let owner else { return .unknownOwner }
        guard let build = owner.build, verified.contains(Verified(tool: cache.tool, build: build, folder: cache.folder)) else {
            return .unverified
        }
        if owner.running { return .running }
        if cache.folder == "Cache", !hasWebCacheLayout(cache, home: home) { return .unexpected }
        return nil
    }

    /// 웹 캐시 폴더 바로 아래에는 캐시 데이터와 확인된 부속 항목만 있어야 한다. 숨김 항목도 본다.
    private static func hasWebCacheLayout(_ cache: Cache, home: String) -> Bool {
        (try? withDirectory(home: home, cache.components) { fd, _ in
            guard let directory = DirectoryEntries.openDirectory(".", at: fd) else { return false }
            defer { closedir(directory) }
            guard let names = DirectoryEntries.names(in: directory), names.contains("Cache_Data") else { return false }
            return names.allSatisfy { name in
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
                switch name {
                case "Cache_Data", "No_Vary_Search": return info.st_mode & S_IFMT == S_IFDIR
                case ".DS_Store": return info.st_mode & S_IFMT == S_IFREG
                default: return false
                }
            }
        }) ?? false
    }

    private enum DirectoryError: Error { case missing, notFollowed, unreadable }

    /// `path`가 홈 아래에 있고, 홈에서 거기까지 모든 마디가 같은 볼륨의 진짜 폴더인지.
    static func isPlainDirectory(_ path: String, under home: String) -> Bool {
        guard path.hasPrefix(home + "/") else { return false }
        let parts = path.dropFirst(home.count + 1).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return (try? withDirectory(home: home, parts) { _, _ in true }) ?? false
    }

    /// 대소문자만 다른 표기도 같은 캐시로 본다.
    static func cache(at path: String, home: String) -> Cache? {
        caches.first { self.path(home, $0.components).lowercased() == path.lowercased() }
    }

    /// 시스템이 알려 준 홈만 링크일 수 있다. 그 아래에서는 항상 열린 부모를 기준으로 한 마디씩 연다.
    private static func withDirectory<T>(home: String, _ components: [String], _ read: (Int32, stat) throws -> T) throws -> T {
        var fd = open(home, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw DirectoryError.unreadable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw DirectoryError.unreadable }
        let device = info.st_dev
        for part in components {
            guard !part.isEmpty, part != ".", part != "..", !part.contains("/") else { throw DirectoryError.notFollowed }
            let next = openat(fd, part, DirectoryEntries.openFlags)
            guard next >= 0 else {
                switch errno {
                case ENOENT: throw DirectoryError.missing
                case ENOTDIR, ELOOP: throw DirectoryError.notFollowed
                default: throw DirectoryError.unreadable
                }
            }
            close(fd)
            fd = next
            guard fstat(fd, &info) == 0 else { throw DirectoryError.unreadable }
            guard info.st_dev == device else { throw DirectoryError.notFollowed }
        }
        return try read(fd, info)
    }

    private static func measure(home: String, _ components: [String]) throws -> PathEntry {
        let url = URL(fileURLWithPath: path(home, components), isDirectory: true)
        let entry = try withDirectory(home: home, components) { fd, _ in
            guard let entry = AppInventory.measure(url, openedDirectory: fd, issue: { _ in }) else { throw DirectoryError.unreadable }
            return entry
        }
        let current = try withDirectory(home: home, components) { _, info in FileID(info) }
        guard current == entry.fileID else { throw DirectoryError.notFollowed }
        return entry
    }

    static func cacheChanged(_ entry: PathEntry, home: String) -> Bool {
        guard let cache = cache(at: entry.path, home: home), let current = try? measure(home: home, cache.components) else { return true }
        return current.fileID != entry.fileID || current.bytes != entry.bytes || current.modified != entry.modified
            || current.signature != entry.signature
    }

    struct Found {
        var items: [Item] = []
        var rows: [Row] = []
    }

    /// `owners`에 없는 도구는 앱 상태를 알 수 없는 것으로 본다.
    /// 읽지 못한 곳은 고정 경로만 `issue`로 알린다. 안쪽 파일 이름은 밖으로 내보내지 않는다.
    static func scan(home: URL, verified: Set<Verified>, owners: [Tool: Owner], issue: (String) -> Void,
                     progress: (ScanProgress) -> Void = { _ in }) -> Found {
        let realHome = home.resolvingSymlinksInPath().path
        let home = home.standardizedFileURL.path
        var found = Found()
        let total = caches.count + stores.count

        func result(for components: [String]) -> (path: String, entry: PathEntry?, measure: Row.Measure)? {
            let target = path(home, components)
            do {
                let entry = try measure(home: home, components)
                return (target, entry, .bytes(entry.bytes))
            } catch DirectoryError.missing {
                return nil
            } catch DirectoryError.notFollowed {
                return (target, nil, .notFollowed)
            } catch {
                issue(target)
                return (target, nil, .unreadable)
            }
        }

        for (index, cache) in caches.enumerated() where !Task.isCancelled {
            progress(ScanProgress(done: index, total: total, current: cache.name))
            guard let result = result(for: cache.components) else { continue }
            let notFollowed = L("링크이거나 다른 볼륨에 있어 따라가지 않았습니다.", "It's a link or on another volume, so Dustoff didn't follow it.")
            let unreadable = L("읽지 못한 곳이 있어 옮기지 않습니다.", "Part of it couldn't be read, so Dustoff doesn't move it.")
            guard var entry = result.entry else {
                found.rows.append(Row(name: cache.name, path: result.path, measure: result.measure,
                                      reason: result.measure == .notFollowed ? notFollowed : unreadable, caution: cache.caution))
                continue
            }
            if let hold = hold(cache, home: home, verified: verified, owner: owners[cache.tool]) {
                found.rows.append(Row(name: cache.name, path: result.path, measure: result.measure, reason: hold.reason(cache.tool),
                                      caution: cache.caution))
                continue
            }
            entry.caution = cache.caution
            found.items.append(Item(category: .aiStorage, name: cache.name, lastDate: entry.modified, paths: [entry], regenerable: true,
                                    canonicalKeepPath: path(realHome, cache.components)))
        }
        for (index, store) in stores.enumerated() where !Task.isCancelled {
            progress(ScanProgress(done: caches.count + index, total: total, current: store.name))
            guard let result = result(for: store.components) else { continue }
            found.rows.append(Row(name: store.name, path: result.path, measure: result.measure, reason: store.reason))
        }
        return found
    }

    /// 일반 파일 조사에서 프로필의 실제 위치를 건너뛴다. 링크 대상의 식별자만 읽는다.
    static func profileIDs(home: String) -> Set<FileID> {
        Set(Tool.allCases.compactMap { FileID(path(home, $0.profileComponents), followingSymlinks: true) })
    }

    static func overlaps(_ path: String, _ other: String) -> Bool {
        path == other || path == "/" || other == "/" || path.hasPrefix(other + "/") || other.hasPrefix(path + "/")
    }

    /// 같은 홈의 여러 표기. 이전 보관 경로에서는 Library 앞의 홈만 확인한다.
    struct HomePaths {
        private var roots: Set<String>

        init(_ home: URL, kept: [String] = []) {
            roots = [home.path.lowercased(), home.standardizedFileURL.path.lowercased(), home.resolvingSymlinksInPath().path.lowercased()]
            guard !kept.isEmpty, let id = FileID(home.path, followingSymlinks: true) else { return }
            for path in kept where path.hasPrefix("/") {
                let parts = (path as NSString).pathComponents
                for index in parts.indices where parts[index].lowercased() == "library" {
                    let prefix = NSString.path(withComponents: Array(parts[..<index]))
                    if roots.contains(prefix.lowercased()) { break }
                    if FileID(prefix, followingSymlinks: true) == id {
                        roots.insert(prefix.lowercased())
                        break
                    }
                }
            }
        }

        func spellings(of path: String) -> [String] {
            let lower = path.lowercased()
            let matches = roots.filter { lower == $0 || lower.hasPrefix($0 + "/") }
            guard let root = matches.max(by: { $0.count < $1.count }) else { return [lower] }
            let suffix = lower.dropFirst(root.count)
            return roots.map { $0 + suffix }
        }
    }

    /// 프로필과 그 상위 폴더는 홈이나 프로필을 이전한 뒤에도 보호한다.
    static func protects(_ path: String, home: String) -> Bool {
        let homes = HomePaths(URL(fileURLWithPath: home, isDirectory: true))
        let spellings = homes.spellings(of: path)
        let allowedTool = cache(at: path, home: home)?.tool
        for tool in Tool.allCases where tool != allowedTool {
            let profile = self.path(home, tool.profileComponents)
            let resolved = URL(fileURLWithPath: profile, isDirectory: true).resolvingSymlinksInPath().path
            for root in homes.spellings(of: profile) + [resolved.lowercased()] {
                if spellings.contains(where: { overlaps($0, root) }) { return true }
            }
        }
        return false
    }

    /// 옮기기 직전에 다시 본다. 스캔한 뒤 앱이 켜졌거나 빌드가 바뀌었으면 옮기지 않는다.
    /// `scanned`는 스캔할 때 본 빌드다. 그사이 다른 빌드로 바뀌었으면 그 빌드가 검증된 것이어도 다시 조사하게 한다.
    @MainActor static func moveRefusal(_ path: String, home: String, scanned: [Tool: String], environment: Environment) -> Trash.Refusal? {
        guard let cache = cache(at: path, home: home) else { return .notAllowed }
        let owner = environment.owner(cache.tool)
        if let owner, owner.build != scanned[cache.tool] { return .changed }
        switch hold(cache, home: home, verified: environment.verified, owner: owner) {
        case nil: return nil
        case .running: return .running
        case .unknownOwner, .unverified, .unexpected: return .changed
        }
    }
}
