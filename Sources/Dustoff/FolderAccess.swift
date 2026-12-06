import AppKit
import Observation

/// Finder에서 사용자가 직접 고른 위치만 다음 실행에 다시 연다.
@MainActor @Observable final class FolderAccess {
    private let defaults: UserDefaults
    private let setupKey = "DustoffFolderAccessConfigured"
    private let bookmarksKey = "DustoffFolderBookmarks"
    private var bookmarks: [String: Data]
    @ObservationIgnored private(set) var active: [String: URL] = [:]
    var savedCount: Int { bookmarks.count }
    private(set) var configured: Bool
    private(set) var choosing = false
    var notice: String?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        configured = defaults.object(forKey: setupKey) as? Bool ?? false
        bookmarks = defaults.dictionary(forKey: bookmarksKey) as? [String: Data] ?? [:]
    }

    func useCurrentPermissions() {
        defaults.set(true as Any, forKey: setupKey)
        configured = true
    }

    func choose() {
        guard !choosing else { return }
        let panel = NSOpenPanel()
        panel.title = L("조사할 폴더 접근 허용", "Allow Access to Folders")
        panel.message = L("문서·다운로드·데스크탑은 ⌘ 키로 함께 선택할 수 있습니다. 외장 드라이브는 해당 장치를 선택하세요. 다른 위치는 macOS가 별도로 확인할 수 있습니다.", "Command-click Documents, Downloads and Desktop to choose them together. For an external drive, choose the drive. macOS may ask separately about other locations.")
        panel.prompt = L("접근 허용", "Allow Access")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        choosing = true
        let finish: (NSApplication.ModalResponse) -> Void = { [self] response in
            choosing = false
            if response == .OK { remember(panel.urls) }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: finish) }
        else { panel.begin(completionHandler: finish) }
    }

    func remember(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var saved: [String] = []
        for url in urls {
            guard !PhotoLibrary.excludesPath(url.path),
                  let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            else { continue }
            bookmarks[url.path] = data
            active.removeValue(forKey: url.path)?.stopAccessingSecurityScopedResource()
            saved.append(url.path)
        }
        defaults.set(bookmarks, forKey: bookmarksKey)
        restore()
        let restored = saved.count { active[$0] != nil }
        if restored < urls.count { notice = L("일부 위치의 접근을 저장하지 못했습니다. 폴더를 다시 선택하거나 기존 권한을 사용할 수 있습니다.", "Some locations couldn't be saved. Choose the folders again, or use the current permissions.") }
        if restored > 0 { useCurrentPermissions() }
    }

    func restore() {
        var changed = false
        for (key, data) in bookmarks where active[key] == nil {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                     relativeTo: nil, bookmarkDataIsStale: &stale),
                  !PhotoLibrary.excludesPath(url.path), url.startAccessingSecurityScopedResource() else { continue }
            active[key] = url
            if stale, let fresh = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                bookmarks[key] = fresh
                changed = true
            }
        }
        if changed { defaults.set(bookmarks, forKey: bookmarksKey) }
    }

    func release(on volume: URL) {
        let root = volume.path
        // 북마크가 원래 경로의 심볼릭 링크를 해석했을 수도 있다.
        for (key, url) in active where key == root || key.hasPrefix(root + "/") || url.path == root || url.path.hasPrefix(root + "/") {
            url.stopAccessingSecurityScopedResource()
            active[key] = nil
        }
    }

    deinit {
        for url in active.values { url.stopAccessingSecurityScopedResource() }
    }
}
