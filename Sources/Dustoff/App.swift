import CoreServices
import ScreenCaptureKit
import SwiftUI

@main enum Main {
    @MainActor static func main() {
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--snapshot"), arguments.count > flag + 1 {
            Snapshot.run(to: URL(fileURLWithPath: arguments[flag + 1], isDirectory: true))
        } else if let id = Bundle.main.bundleIdentifier,
                  let existing = NSRunningApplication.runningApplications(withBundleIdentifier: id)
                    .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }) {
            let reopen = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
                targetDescriptor: NSAppleEventDescriptor(processIdentifier: existing.processIdentifier),
                returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            _ = try? reopen.sendEvent(options: [.noReply], timeout: 1)
            existing.activate(options: [.activateAllWindows])
        } else {
            DustoffApp.main()
        }
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct DustoffApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model: Model
    @State private var chat: Chat
    init() {
        let model = Model(preparingLaunch: true)
        _model = State(initialValue: model)
        _chat = State(initialValue: Chat(model: model))
    }

    var body: some Scene {
        Window("Dustoff", id: "main") {
            RootView(model: model, chat: chat, showingChat: chat.phase != .idle || CommandLine.arguments.contains("--chat"))
                .onChange(of: model.folderAccess.configured, initial: true) {
                    Task { await model.scanReadyAtLaunch() }
                }
                .onChange(of: model.isConfirming) {
                    if !model.isConfirming { Task { await model.scanReadyAtLaunch() } }
                }
                .task(id: model.folderAccess.configured) {
                    if model.folderAccess.configured { await model.watchDownloads() }
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
                    guard model.folderAccess.configured else { return }
                    model.folderAccess.restore()
                    model.updateVolumes(StorageVolume.mounted())
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { note in
                    guard model.folderAccess.configured else { return }
                    if let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL { model.folderAccess.release(on: url) }
                    model.updateVolumes(StorageVolume.mounted())
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)) { note in
                    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                          app.activationPolicy == .regular, let url = app.bundleURL else { return }
                    model.recordActivation(of: url.standardizedFileURL.path)
                }
        }
        .defaultSize(width: 1040, height: 680)
    }
}

/// Finder와 다른 앱에서 파일을 지우거나 이름을 바꿀 때 이미 조사한 항목만 다시 확인한다.
@MainActor final class DownloadsChanges {
    private let stream: FSEventStreamRef

    init?(directory: URL, receive: @escaping (Set<String>) -> Void) {
        let root = directory.path
        guard let canonical = realpath(root, nil) else { return nil }
        let watched = String(cString: canonical)
        free(canonical)
        let handler = Handler { paths in
            let mapped = paths.compactMap { path -> String? in
                if path == watched { return root }
                guard path.hasPrefix(watched + "/") else { return nil }
                return root + path.dropFirst(watched.count)
            }
            if !mapped.isEmpty { receive(Set(mapped)) }
        }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(handler).toOpaque(),
            retain: { UnsafeRawPointer(Unmanaged<Handler>.fromOpaque($0!).retain().toOpaque()) },
            release: { Unmanaged<Handler>.fromOpaque($0!).release() }, copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes |
                                             kFSEventStreamCreateFlagWatchRoot)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let values = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray
            let interesting = FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed |
                                                      kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
            let changed = Set((0..<count).compactMap { index in
                flags[index] & interesting != 0 ? values[index] as? String : nil
            })
            if !changed.isEmpty { Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue().receive(changed) }
        }
        let stream = withExtendedLifetime(handler) {
            FSEventStreamCreate(nil, callback, &context, [watched] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2, flags)
        }
        guard let stream else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private final class Handler {
        let receive: (Set<String>) -> Void
        init(_ receive: @escaping (Set<String>) -> Void) { self.receive = receive }
    }
}

/// 설정 파일을 만들지 않는 저장소. 예시 화면과 테스트가 쓴다.
/// 값은 실제 `UserDefaults`처럼 속성 목록으로 바꿔 보관하므로, 저장할 수 없는 값을 넣으면 바로 드러난다.
final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]

    init() {
        super.init(suiteName: "io.github.dustoff.Dustoff.memory")!
    }

    override func object(forKey defaultName: String) -> Any? { values[defaultName] }

    override func dictionary(forKey defaultName: String) -> [String: Any]? { values[defaultName] as? [String: Any] }

    override func set(_ value: Any?, forKey defaultName: String) {
        values[defaultName] = value.map {
            let data = try! PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0)
            return try! PropertyListSerialization.propertyList(from: data, format: nil)
        }
    }
}

/// 디자인 확인용. `open -n -W build/Dustoff.app --args --snapshot <폴더>`로 실행하면
/// 가짜 데이터로 채운 화면을 라이트·다크로 찍어 PNG로 저장하고 끝낸다.
/// 자기 창만 찍으므로 화면 기록 권한이 필요 없다. 컨트롤이 활성 상태로 그려지려면
/// 앱이 맨 앞에 있어야 해서, 터미널에서 직접 실행하지 않고 `open`으로 띄운다.
@MainActor enum Snapshot {
    private enum Scene: String, CaseIterable {
        case apps, folders, files, leftovers, aiStorage, usage, kept, confirm, moved, scanning, scanningApps, chatStart, chat, chatWaiting
        /// 목록이 창보다 길 때, AI가 화면에 띄운 항목이 보이는 자리까지 목록이 따라가는지 본다.
        case shown
        /// `--live-chat`를 붙였을 때만 찍는다. 예시 목록을 놓고 진짜 Claude Code 세션과 대화한다.
        case chatLive

        var showsChat: Bool { self == .chatStart || self == .chat || self == .chatWaiting || self == .chatLive }
    }

    static func run(to directory: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Task {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // 진짜 세션은 계정의 사용량을 쓰므로 따로 요청했을 때 한 번만 찍는다.
            let live = CommandLine.arguments.contains("--live-chat")
            for scene in Scene.allCases where (scene == .chatLive) == live {
                for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)].prefix(live ? 1 : 2) {
                    app.appearance = NSAppearance(named: appearance)
                    await capture(scene, to: directory.appending(path: "\(scene.rawValue)-\(name).png"))
                }
            }
            app.terminate(nil)
        }
        app.run()
    }

    /// 예시 모델은 파일을 남기지 않는 저장소를 쓰고, `isExample`이라 스캔도 휴지통 이동도 하지 않는다.
    private static func exampleModel(_ scene: Scene) -> Model {
        let model = Model(defaults: MemoryDefaults())
        model.isExample = true
        model.category = .apps
        // 지난 스캔과 지금을 차례로 기록해, 실제와 같은 방식으로 변화량을 계산한다.
        let lists: [Category] = [.apps, .folders, .files, .leftovers]
        let before = Date.now.addingTimeInterval(-9 * 86_400)
        model.items = MockData.earlierItems
        lists.forEach { model.recordSnapshot(of: $0, now: before) }
        model.usage = MockData.earlierUsage
        model.recordUsageSnapshot(now: before)
        model.items = MockData.items
        lists.forEach { model.recordSnapshot(of: $0) }
        model.usage = MockData.usage
        model.recordUsageSnapshot()

        let home = NSHomeDirectory()
        model.items.first { $0.name.hasSuffix("Obsidian") }.map { model.keep($0.id) }
        model.keep("\(home)/Projects/dashboard")
        switch scene {
        case .chatStart, .chat, .chatWaiting, .chatLive:
            model.category = .folders
            model.focusedID = "\(home)/Projects/old-shop/node_modules"
        case .folders:
            model.category = .folders
            model.toggle("\(home)/Projects/old-shop/node_modules")
            model.focusedID = "\(home)/\(MockData.shoot)"
        case .files:
            model.category = .files
            let pick = "\(home)/Downloads/Xcode_15.dmg"
            let paths = [pick, "\(home)/Downloads/Sample 3D-4.2.dmg"]
            model.showMatches(model.items.filter { paths.contains($0.id) }, forReview: true)
            model.clearFilter()
            model.focusedID = pick
            model.personSet(pick, in: pick, to: true)
        case .leftovers:
            model.category = .leftovers
            model.focusedID = "leftover:com.example.oldgame"
        case .aiStorage:
            model.category = .aiStorage
            model.items += MockData.aiItems
            model.aiRows = MockData.aiRows
            model.toggle(MockData.aiItems[0].id)
        case .usage:
            model.category = .usage
        case .kept:
            model.category = .kept
        case .moved:
            model.lastMove = Model.MoveResult(
                moved: [Trash.Moved(original: "/Applications/Sample 3D.app", trashed: nil),
                        Trash.Moved(original: "\(home)/Library/Application Support/Sample 3D", trashed: nil)],
                failed: [Trash.Failure(path: "/Applications/CLO.app", reason: .noPermission)], bytes: 6_050_000_000)
        case .scanning:
            // 홈 폴더를 훑는 중: 아직 결과가 없다.
            model.category = .folders
            model.items.removeAll { $0.category == .folders || $0.category == .files }
            model.activeScans[.folders] = .init(progress: ScanProgress(done: 5, total: 14, current: "Desktop", visited: 182_340))
        case .scanningApps:
            // 앱을 하나씩 확인하는 중: 찾은 것부터 목록에 채워진다.
            model.items = Array(model.items.filter { $0.category == .apps }.prefix(4))
            model.activeScans[.apps] = .init(progress: ScanProgress(done: 23, total: 78, current: "Google Chrome"))
        case .shown:
            model.showAllApps = true
        case .apps, .confirm:
            ["/Applications/Sample Containers.app", "/Applications/Sample IDE.app"].forEach(model.toggle)
            model.focusedID = "/Applications/Sample IDE.app"
            if scene == .confirm {
                _ = model.assistantSelect("\(home)/Library/Caches/JetBrains/IntelliJIdea2026.2", true)
                model.isConfirming = true
            }
        }
        return model
    }

    /// 대화 화면은 가짜 세션에 실제와 같은 이벤트를 흘려보내 만든다. 진짜 세션은 띄우지 않는다.
    private static func exampleChat(_ scene: Scene, model: Model) async -> Chat {
        var emit: (ClaudeEvent) -> Void = { _ in }
        let chat = Chat(model: model) { _, _, onEvent in
            emit = onEvent
            return Chat.Connection(send: { _ in }, accept: {}, stop: {})
        }
        if scene == .chatLive {
            let chat = Chat(model: model)
            await chat.start()
            await settle(chat)
            chat.send(L("node_modules는 지워도 돼. 그것만 체크해 줘.", "node_modules can go. Check just that one."))
            await settle(chat)
            return chat
        }
        guard scene == .chat || scene == .chatWaiting else { return chat }
        let home = NSHomeDirectory()
        await chat.start(chatModel: .luna)
        emit(.codexHostReady)
        emit(.toolUse("list_candidates"))
        emit(.text(L("""
            촬영 원본은 보관하고, 다시 설치할 수 있는 폴더 두 개부터 검토하시길 권합니다.

            ~/\(MockData.shoot) (22.41GB)은 610일 동안 바뀌지 않았습니다. 이름으로 보아 촬영 원본일 수 있고, 다른 사본이 있는지는 확인할 수 없습니다.

            ~/Projects/old-shop/node_modules (3.79GB)와 ~/Projects/ml-test/.venv (2.36GB)는 프로젝트에서 다시 설치할 수 있는 폴더입니다. 이 두 경로만 체크할까요?
            """, """
            I'd keep the raw footage and start with two folders that can be reinstalled.

            ~/\(MockData.shoot) (22.41 GB) hasn't changed in 610 days. The name suggests original footage, and I can't tell whether another copy exists.

            ~/Projects/old-shop/node_modules (3.79 GB) and ~/Projects/ml-test/.venv (2.36 GB) can be reinstalled from their projects. Shall I check just these two?
            """)))
        emit(.finished(error: nil))
        chat.send(L("응, 그 둘은 체크해 줘", "Yes, check those two."))
        emit(.toolUse("select"))
        if scene == .chatWaiting { return chat }
        _ = model.assistantSelect("\(home)/Projects/old-shop/node_modules", true)
        _ = model.assistantSelect("\(home)/Projects/ml-test/.venv", true)
        emit(.text(L("두 폴더를 체크했습니다. 합쳐서 6.15GB입니다. 아래에서 \"휴지통으로 이동…\"을 누르고 경로를 확인하기 전까지는 아무것도 옮겨지지 않습니다.", "Checked both folders, 6.15 GB together. Nothing moves until you press \"Move to Trash…\" below and confirm the paths.")))
        emit(.finished(error: nil))
        return chat
    }

    private static func settle(_ chat: Chat) async {
        for _ in 0..<1_200 where chat.phase == .starting || chat.isReplying { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private static func capture(_ scene: Scene, to url: URL) async {
        let model = exampleModel(scene)
        let chat = await exampleChat(scene, model: model)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: scene == .shown ? 560 : 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: RootView(model: model, chat: chat, showingChat: scene.showsChat))
        host.sceneBridgingOptions = .all
        window.contentView = host
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        try? await Task.sleep(for: .milliseconds(700))
        // 사용자가 행을 클릭한 직후처럼, 목록이 키보드 초점을 가진 상태로 찍는다.
        if let table = tables(in: host).max(by: { $0.numberOfColumns < $1.numberOfColumns }) {
            window.makeFirstResponder(table)
        }
        try? await Task.sleep(for: .milliseconds(500))
        if scene == .shown {
            // 화면이 뜬 뒤에, 도구가 하는 것과 똑같이 맨 아래 항목을 고른다.
            model.focusedID = "/Applications/Obsidian.app"
            try? await Task.sleep(for: .milliseconds(700))
        }

        // 시트를 찍으면 부모 창까지 함께 담기므로 크기는 부모 창에 맞춘다.
        await save(window.attachedSheet ?? window, size: window.frame.size, to: url)
        chat.reset()
        window.close()
    }

    private static func save(_ window: NSWindow, size: CGSize, to url: URL) async {
        do {
            let content = try await SCShareableContent.currentProcess
            guard let target = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) })
            else { return }
            let filter = SCContentFilter(desktopIndependentWindow: target)
            let configuration = SCStreamConfiguration()
            configuration.width = Int(size.width * window.backingScaleFactor)
            configuration.height = Int(size.height * window.backingScaleFactor)
            configuration.showsCursor = false
            configuration.ignoreShadowsSingleWindow = true
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
        } catch {
            try? "\(error)".write(to: url.appendingPathExtension("error.txt"), atomically: true, encoding: .utf8)
        }
    }

    private static func tables(in view: NSView) -> [NSTableView] {
        (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables)
    }
}
