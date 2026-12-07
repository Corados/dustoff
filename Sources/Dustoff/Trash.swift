import Darwin
import Foundation

struct StorageVolume: Hashable, Identifiable {
    let url: URL
    let name: String
    private let root: FileID
    private let uuid: String?
    private let rootPath: String
    private let descendantPrefix: String

    var id: URL { url }
    func contains(_ path: String) -> Bool { path == rootPath || path.hasPrefix(descendantPrefix) }

    var isMounted: Bool {
        guard FileID(url.path) == root else { return false }
        return (try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) == uuid
    }

    init?(url: URL) {
        let clean = url.standardizedFileURL
        guard let root = FileID(clean.path), root.kind == S_IFDIR else { return nil }
        self.url = clean
        self.root = root
        rootPath = clean.path
        descendantPrefix = rootPath + "/"
        let details = try? clean.resourceValues(forKeys: [.volumeNameKey, .volumeUUIDStringKey])
        name = details?.volumeName ?? clean.lastPathComponent
        uuid = details?.volumeUUIDString
    }

    static func mounted() -> [StorageVolume] {
        let keys: [URLResourceKey] = [.volumeIsLocalKey, .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard url.deletingLastPathComponent().path == "/Volumes",
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.volumeIsLocal == true,
                  values.volumeIsInternal == false || values.volumeIsRemovable == true || values.volumeIsEjectable == true
            else { return nil }
            return StorageVolume(url: url)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// 선택한 경로를 휴지통으로 옮긴다. 영구 삭제는 하지 않는다.
enum Trash {
    enum Refusal: Equatable {
        case notAllowed, missing, notFileOrFolder, changed, running, appNotMoved, noPermission, volumeUnavailable
        case failed(String)

        var message: String {
            switch self {
            case .notAllowed: L("Dustoff가 옮기지 않는 위치입니다.", "Dustoff doesn't move items from this location.")
            case .volumeUnavailable: L("저장 장치의 연결이 바뀌었습니다. 다시 연결하고 스캔하세요.", "The drive's connection changed. Reconnect it and scan again.")
            case .missing: L("스캔한 뒤에 없어졌습니다.", "It's gone since the scan.")
            case .notFileOrFolder: L("일반 파일이나 폴더가 아닙니다.", "It isn't a regular file or folder.")
            case .changed: L("스캔한 뒤에 바뀌었습니다. 다시 스캔해서 확인하세요.", "It changed since the scan. Scan again to check it.")
            case .running: L("앱이 실행 중입니다.", "The app is running.")
            case .appNotMoved: L("앱 본체를 옮기지 못해 그대로 두었습니다.", "Left in place because the app itself couldn't be moved.")
            case .noPermission: L("옮길 권한이 없습니다. Finder에서 직접 휴지통으로 옮길 수 있습니다.", "Dustoff isn't allowed to move it. You can move it to the Trash in Finder.")
            case .failed(let reason): reason
            }
        }
    }

    struct Target {
        let path: String
        /// 스캔할 때의 기록. 옮기기 직전에 대조하고, 기록이 없거나 다르면 옮기지 않는다.
        let fileID: FileID?
        /// 스캔한 뒤 내용이 달라졌는지 다시 확인한다. 달라졌으면 옮기지 않는다.
        var changed: () -> Bool = { false }
        /// 옮기기 직전에 따로 확인할 조건(예: 캐시를 쓰는 앱이 켜져 있는지). 이유를 돌려주면 옮기지 않는다.
        var blocked: () -> Refusal? = { nil }
        /// AI 도구의 캐시. 이 표시가 없으면 캐시 경로는 옮기지 않고, 있으면 실제로 옮기는 바로 그 순간에 한 번 더 검사한다.
        var aiCache = false
    }

    /// 한 항목에서 고른 경로들. `app`이 있으면 옮기기 직전에 실행 중인지 다시 확인하고,
    /// 앱 본체를 옮기지 못하면 그 앱의 나머지 경로는 그대로 둔다.
    struct Group {
        var targets: [Target]
        var app: String?
        var volume: StorageVolume?
    }

    struct Moved: Equatable {
        let original: String
        /// 휴지통 안의 위치. 되돌릴 때 쓴다.
        let trashed: URL?
        var volume: StorageVolume?
        /// AI 캐시만 해당: 되돌릴 때 이 홈에서 원래 자리까지가 여전히 진짜 폴더인지 확인한다.
        var guardedHome: String?
    }

    struct Failure: Equatable {
        let path: String
        let reason: Refusal
    }

    struct Outcome {
        var moved: [Moved] = []
        var failed: [Failure] = []
    }

    private static let protectedTop: Set = [
        "desktop", "documents", "downloads", "movies", "music", "pictures", "public", "library", "applications",
    ]

    /// 스캔 결과를 믿지 않고, 이 경로를 옮겨도 되는지 처음부터 다시 판단한다.
    /// 스캔이 만들 수 없는 경로는 전부 거절한다.
    static func refusal(_ path: String, home: String, volume: StorageVolume? = nil) -> Refusal? {
        guard !PhotoLibrary.excludesPath(path), !AIStorage.protects(path, home: home) else { return .notAllowed }
        if let volume, !volume.isMounted { return .volumeUnavailable }
        let root: String?
        if let volume { root = path.hasPrefix(volume.url.path + "/") ? volume.url.path : nil }
        else { root = path.hasPrefix(home + "/") ? home : path.hasPrefix("/Applications/") ? "/Applications" : nil }
        guard let root else { return .notAllowed }
        let parts = path.dropFirst(root.count + 1).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // 빈 마디(//, 끝의 /), ".", "..", 숨김 이름을 한 번에 막는다.
        guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0.hasPrefix(".") }) else { return .notAllowed }

        let lower = parts.map { $0.lowercased() }
        let isApp = lower.last!.hasSuffix(".app") && !lower.dropLast().contains { $0.hasSuffix(".app") }
        let allowed: Bool =
            if volume != nil {
                !lower.contains { $0.hasSuffix(".app") }
            } else if root != home || lower[0] == "applications" {
                isApp
            } else if lower[0] == "library" {
                // 도메인 폴더 자신은 옮기지 않는다. 스캔은 그 바로 아래나 개발사 폴더 한 단계 아래만 찾는다.
                (parts.count == 3 || parts.count == 4) && AppInventory.domains.contains(parts[1])
            } else {
                !(parts.count == 1 && protectedTop.contains(lower[0])) && !lower.contains { $0.hasSuffix(".app") }
            }
        guard allowed else { return .notAllowed }

        // 심볼릭 링크를 거쳐 다른 곳을 가리키지 않는지, 경로의 모든 마디를 직접 확인한다.
        // 선택한 볼륨을 벗어난 마운트나 심볼릭 링크는 허용하지 않는다.
        var volume = stat()
        guard stat(root, &volume) == 0 else { return .missing }
        var current = root
        for (index, part) in parts.enumerated() {
            current += "/" + part
            var info = stat()
            guard lstat(current, &info) == 0 else { return .missing }
            let type = info.st_mode & S_IFMT
            guard type == S_IFDIR || (type == S_IFREG && index == parts.count - 1) else { return .notFileOrFolder }
            guard info.st_dev == volume.st_dev else { return .notAllowed }
        }
        return nil
    }

    private static func verdict(_ target: Target, home: String, volume: StorageVolume?) -> Refusal? {
        if let reason = refusal(target.path, home: home, volume: volume) { return reason }
        // 캐시 경로는 AI 저장공간 조사가 만든 대상만 옮긴다. 다른 조사가 같은 경로를 내놓아도 거절한다.
        if AIStorage.cache(at: target.path, home: home) != nil, !target.aiCache { return .notAllowed }
        guard let scanned = target.fileID, FileID(target.path) == scanned else { return .changed }
        // 내용을 다시 재는 데는 시간이 걸린다. 앱이 켜졌는지는 그 뒤, 옮기기 바로 전에 본다.
        if target.changed() { return .changed }
        return target.blocked()
    }

    static func move(_ groups: [Group], home: String, isRunning: (String) -> Bool = { _ in false },
                     mover: (URL) throws -> URL? = systemTrash) -> Outcome {
        // 경로마다 한 번만 검사한다. 통과한 것만 "함께 옮겨질 상위 폴더"가 될 수 있다.
        var refused: [String: Refusal] = [:]
        var valid = Set<String>()
        for group in groups {
            for target in group.targets where refused[target.path] == nil && !valid.contains(target.path) {
                if let reason = verdict(target, home: home, volume: group.volume) { refused[target.path] = reason }
                else { valid.insert(target.path) }
            }
        }

        var outcome = Outcome()
        var seen = Set<String>()
        for group in groups {
            let running = group.app.map(isRunning) ?? false
            var appFailed = false
            for target in group.targets where seen.insert(target.path).inserted {
                let path = target.path
                var reason = running ? Refusal.running : appFailed ? .appNotMoved : refused[path]
                // 앞의 항목을 옮기는 동안 앱이 켜졌거나 경로가 바뀌었을 수 있다.
                if reason == nil, target.aiCache { reason = verdict(target, home: home, volume: group.volume) }
                if reason == nil {
                    // 함께 고른 상위 폴더가 있으면 그 폴더와 같이 옮겨진다.
                    if valid.contains(where: { path.hasPrefix($0 + "/") }) { continue }
                    if let volume = group.volume, !volume.isMounted {
                        outcome.failed.append(Failure(path: path, reason: .volumeUnavailable))
                        continue
                    }
                    do {
                        outcome.moved.append(Moved(original: path, trashed: try mover(URL(fileURLWithPath: path)), volume: group.volume,
                                                   guardedHome: target.aiCache ? home : nil))
                    } catch {
                        // 관리자 소유 앱은 다른 폴더로 옮길 권한이 없다. Finder는 인증을 거쳐 옮길 수 있으므로 따로 알린다.
                        let code = (error as NSError).code
                        let denied = error is CocoaError ? code == CocoaError.fileWriteNoPermission.rawValue
                            : (error as NSError).domain == NSPOSIXErrorDomain && (code == Int(EACCES) || code == Int(EPERM))
                        reason = denied ? .noPermission : .failed(error.localizedDescription)
                    }
                }
                if let reason {
                    outcome.failed.append(Failure(path: path, reason: reason))
                    if path == group.app { appFailed = true }
                }
            }
        }
        return outcome
    }

    /// 방금 옮긴 것을 원래 자리로 되돌린다. 그 자리에 이미 무언가 있으면 덮어쓰지 않고 실패로 알린다.
    static func restore(_ moved: [Moved]) -> [Failure] {
        moved.reversed().compactMap { item in
            if let volume = item.volume {
                guard volume.isMounted else { return Failure(path: item.original, reason: .volumeUnavailable) }
                let parent = (item.original as NSString).deletingLastPathComponent
                if parent != volume.url.path, let reason = refusal(parent, home: volume.url.path, volume: volume) {
                    return Failure(path: item.original, reason: reason)
                }
            }
            guard let trashed = item.trashed else { return Failure(path: item.original, reason: .missing) }
            // 원래 자리의 상위 폴더가 링크로 바뀌었으면 엉뚱한 곳에 되돌려 놓게 된다.
            if let home = item.guardedHome, !AIStorage.isPlainDirectory((item.original as NSString).deletingLastPathComponent, under: home) {
                return Failure(path: item.original, reason: .changed)
            }
            do {
                try FileManager.default.moveItem(at: trashed, to: URL(fileURLWithPath: item.original))
                return nil
            } catch {
                return Failure(path: item.original, reason: .failed(error.localizedDescription))
            }
        }
    }

    static func systemTrash(_ url: URL) throws -> URL? {
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        return trashed as URL?
    }
}
