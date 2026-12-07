import QuickLook
import SwiftUI

private func reveal(_ path: String) {
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
}

struct RootView: View {
    @Bindable var model: Model
    let chat: Chat
    @State private var showingChat: Bool
    @State private var chatDraft = ""
    @State private var showingIssues = false
    @State private var showingStorage = false
    @State private var preview: URL?

    init(model: Model, chat: Chat, showingChat: Bool = false) {
        self.model = model
        self.chat = chat
        _showingChat = State(initialValue: showingChat)
    }

    private var title: String { model.isExample ? L("Dustoff · 예시 데이터", "Dustoff · Sample Data") : "Dustoff" }

    var body: some View {
        NavigationSplitView {
            Sidebar(model: model)
        } detail: {
            VStack(spacing: 0) {
                Summary(model: model)
                Divider()
                if model.needsFolderSetup {
                    HStack(spacing: 10) {
                        Label(L("문서·다운로드·외장 드라이브 접근", "Access to Documents, Downloads and External Drives"), systemImage: "folder")
                        Spacer()
                        Button(L("기존 권한 사용", "Use Current Permissions")) { model.folderAccess.useCurrentPermissions() }
                            .help(L("기존 macOS 권한으로 조사합니다. 새 위치는 macOS에서 확인할 수 있습니다.", "Scans with the access macOS already allows. macOS may ask about new locations."))
                        Button(L("폴더 함께 허용…", "Allow Folders Together…")) { model.folderAccess.choose() }
                            .buttonStyle(.borderedProminent)
                    }
                    .controlSize(.small)
                    .disabled(model.folderAccess.choosing)
                    .padding(.horizontal, 20).padding(.vertical, 9)
                    Divider()
                }
                switch model.category {
                case .usage:
                    UsageTable(model: model)
                case .kept:
                    KeptList(model: model)
                case .aiStorage:
                    AIStoragePrompt()
                    Divider()
                    AIStorageList(model: model)
                default:
                    ItemTable(model: model, preview: $preview)
                    if let item = model.focused {
                        Divider()
                        Detail(model: model, preview: $preview, item: item)
                    }
                }
            }
            .background(Surface.base)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                let rows = model.reviewEntries
                let showMoveStatus = model.lastMove != nil && !rows.contains(where: \.included)
                VStack(spacing: 0) {
                    if !rows.isEmpty {
                        ActionBar(model: model, rows: rows, chosen: model.selectedEntries) { model.isConfirming = true }
                    }
                    if showMoveStatus, let move = model.lastMove {
                        MoveStatus(model: model, move: move)
                    }
                }
            }
            .inspector(isPresented: $showingChat) {
                ChatPane(chat: chat, model: model, draft: $chatDraft)
                    .inspectorColumnWidth(min: 280, ideal: 320, max: 480)
            }
        }
        // 대화를 열면 목록이 좁아지지 않게 창의 최소 너비를 함께 늘린다.
        .frame(minWidth: showingChat ? 1240 : 860, minHeight: 560)
        .navigationTitle(title)
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 10) {
                    Text(title).font(.headline)
                    investigationControl
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.leading, 10)
            }
            // The native title normally leaves room for the trailing controls.
            ToolbarItem(placement: .principal) {
                Spacer(minLength: 0)
            }
            if !model.isExample {
                ToolbarItem(placement: .primaryAction) {
                    Button(L("저장 장치 \(model.volumes.count + 1)개", "Storage (\(model.volumes.count + 1))"), systemImage: "externaldrive") { showingStorage.toggle() }
                        .labelStyle(.titleAndIcon)
                        .help(L("폴더와 파일을 조사할 때 확인하는 장치", "Devices checked when scanning folders and files"))
                        .popover(isPresented: $showingStorage) {
                            VStack(alignment: .leading, spacing: 8) {
                                Label(L("이 Mac", "This Mac"), systemImage: "laptopcomputer")
                                ForEach(model.volumes) { volume in
                                    Label(volume.name, systemImage: "externaldrive")
                                        .help(volume.url.path)
                                }
                                Divider()
                                if model.folderAccess.savedCount > 0 {
                                    Text(L("기억한 폴더 \(model.folderAccess.savedCount)개", "Remembered folders: \(model.folderAccess.savedCount)")).font(.caption)
                                }
                                Button(L("폴더 함께 허용…", "Allow Folders Together…")) {
                                    showingStorage = false
                                    model.folderAccess.choose()
                                }
                                .disabled(model.folderAccess.choosing)
                                .help(L("선택한 위치의 접근을 다음 조사에도 사용합니다.", "Access to the chosen locations is reused in later scans."))
                            }
                            .padding()
                        }
                }
            }
            if model.category == .apps {
                ToolbarItem(placement: .primaryAction) {
                    Picker(L("표시할 앱", "Apps to Show"), selection: $model.showAllApps) {
                        Text(L("휴지통 이동 후보", "Trash Candidates")).tag(false)
                        Text(L("전체 앱", "All Apps")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: model.showAllApps) { model.clearFilter() }
                }
            }
            if !model.issues.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button(L("확인하지 못한 경로", "Unreadable Paths"), systemImage: "exclamationmark.circle") { showingIssues = true }
                        .popover(isPresented: $showingIssues) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(L("확인하지 못한 경로", "Unreadable Paths")).font(.headline)
                                Text(L("접근이 필요한 폴더를 함께 허용한 뒤 해당 탭을 다시 조사하세요.", "Allow access to the folders that need it, then scan the tab again."))
                                Button(L("폴더 함께 허용…", "Allow Folders Together…")) {
                                    showingIssues = false
                                    model.folderAccess.choose()
                                }
                                List(model.issues, id: \.self) { Text(tildePath($0)).textSelection(.enabled) }
                            }
                            .padding().frame(width: 440, height: 250)
                        }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Toggle(L("AI와 정리", "Clean Up with AI"), systemImage: "bubble.left.and.bubble.right", isOn: $showingChat)
                    .help(L("정리 대화 열기 또는 닫기", "Open or close the cleanup chat"))
            }
        }
        // 확인 창이 떠 있는 동안에는 AI가 선택을 바꾸지 못한다. 그래서 창의 표시 여부를 모델이 직접 가진다.
        .sheet(isPresented: $model.isConfirming) {
            Confirm(model: model, chat: chat)
        }
        .alert(L("폴더 접근", "Folder Access"), isPresented: Binding(get: { model.folderAccess.notice != nil },
                                               set: { if !$0 { model.folderAccess.notice = nil } })) {
            Button(L("확인", "OK")) { model.folderAccess.notice = nil }
        } message: { Text(model.folderAccess.notice ?? "") }
        .quickLookPreview($preview)
    }

    @ViewBuilder private var investigationControl: some View {
        let current = model.category ?? .overview
        if current == .overview {
            Menu {
                ForEach(model.investigationTabs, id: \.self) { tab in
                    Button(L("\(tab.title) 조사", "Scan \(tab.title)")) { investigate(tab) }
                        .disabled(model.isInvestigating(tab) || model.awaitsAccess(tab))
                }
            } label: {
                Label(L("조사", "Scan"), systemImage: "magnifyingglass")
            }
            .labelStyle(.titleAndIcon)
            .help(L("조사할 탭 선택", "Choose what to scan"))
            .disabled(model.isConfirming)
        } else if model.investigationTabs.contains(current) {
            Button(model.isInvestigating(current) ? L("조사 중…", "Scanning…") : L("조사", "Scan"), systemImage: "magnifyingglass") {
                investigate(current)
            }
            .labelStyle(.titleAndIcon)
            .help(L("\(current.title) 탭 조사", "Scan the \(current.title) tab"))
            .disabled(model.isConfirming || model.isInvestigating(current) || model.awaitsAccess(current))
        }
    }

    private func investigate(_ category: Category) {
        model.category = category
        model.clearFilter()
        Task { await model.scan(destination: category, force: true) }
    }

}

private struct Sidebar: View {
    @Bindable var model: Model

    var body: some View {
        List(selection: $model.category) {
            Section(L("검토", "Review")) {
                Label(Category.overview.title, systemImage: "tray.full")
                    .tag(Category.overview)
                Label(Category.apps.title, systemImage: "square.grid.2x2")
                    .badge(model.listed(.apps).count)
                    .tag(Category.apps)
                Label(Category.folders.title, systemImage: "folder")
                    .badge(model.listed(.folders).count)
                    .tag(Category.folders)
                Label(Category.files.title, systemImage: "doc")
                    .badge(model.inventoryRows(.files).count)
                    .tag(Category.files)
                Label(Category.leftovers.title, systemImage: "questionmark.folder")
                    .badge(model.listed(.leftovers).count)
                    .tag(Category.leftovers)
                Label(Category.aiStorage.title, systemImage: "cpu")
                    .badge(model.listed(.aiStorage).count)
                    .tag(Category.aiStorage)
            }
            Section(L("기록", "History")) {
                Label(Category.usage.title, systemImage: "chart.bar")
                    .tag(Category.usage)
                Label(Category.kept.title, systemImage: "archivebox")
                    .badge(model.kept.count)
                    .tag(Category.kept)
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("기준 기간", "Older Than"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker(L("기준 기간", "Older Than"), selection: $model.thresholdDays) {
                    Text(L("30일 이상", "30 Days")).tag(30)
                    Text(L("90일 이상", "90 Days")).tag(90)
                    Text(L("180일 이상", "180 Days")).tag(180)
                    Text(L("1년 이상", "1 Year")).tag(365)
                }
                .labelsHidden()
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
    }
}

private struct Summary: View {
    let model: Model

    var body: some View {
        Group {
            if model.scanningVisibleList && model.resultIDs == nil {
                scanSummary
            } else if model.category == .aiStorage && model.resultIDs == nil {
                aiSummary
            } else {
                resultsSummary
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    private var scanSummary: some View {
        let category = model.category ?? .overview
        let title = switch category {
        case .overview: L("전체 조사 중", "Scanning Everything")
        case .apps: L("앱 확인 중", "Checking Apps")
        case .leftovers: L("앱 없는 파일 확인 중", "Checking Leftovers")
        case .aiStorage: L("AI 도구 저장공간 확인 중", "Measuring AI Tool Storage")
        case .usage: L("용량 확인 중", "Measuring Usage")
        default: model.volumes.isEmpty ? L("홈 폴더 확인 중", "Checking Home Folder") : L("이 Mac과 외장 저장 장치 확인 중", "Checking This Mac and External Drives")
        }
        let step = model.progress
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                    .layoutPriority(1)
                if category == .overview {
                    Text(L("\(model.investigationTabs.count { !model.isInvestigating($0) && model.isScanned($0) }) / \(model.investigationTabs.count) 완료", "\(model.investigationTabs.count { !model.isInvestigating($0) && model.isScanned($0) }) of \(model.investigationTabs.count) done"))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else if let step, step.total > 0 {
                    let devices = (category == .folders || category == .files) && !model.volumes.isEmpty
                    let position = devices ? step.done : min(step.done + 1, step.total)
                    Text("\(step.total.formatted()) / \(step.total.formatted())")
                        .hidden()
                        .overlay(alignment: .leading) {
                            Text("\(position.formatted()) / \(step.total.formatted())")
                                .accessibilityLabel(devices ? L("저장 장치 \(step.total)개 중 \(position)개 완료", "\(position) of \(step.total) devices done") : L("\(step.total)개 중 \(position)번째", "\(position) of \(step.total)"))
                        }
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                        .fixedSize()
                }
                if let step, !step.current.isEmpty {
                    Text(step.current)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let step, step.visited > 0 {
                    Text(L("\(step.visited.formatted())개 확인", "\(step.visited.formatted()) checked"))
                        .monospacedDigit()
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                }
            }
            ScanBar(fraction: model.scanFraction)
        }
    }

    /// 전체 사용량(옅은 바탕), 그중 옮길 수 있는 캐시(옅은 강조색), 그중 고른 것(진한 강조색)을 따로 보여준다.
    private var aiSummary: some View {
        let caches = model.inventoryRows(.aiStorage)
        let total = model.aiTotalBytes
        let movable = Model.bytes(caches)
        let caption = model.isScanned(.aiStorage)
            ? L("AI 도구가 쓰는 공간 · 휴지통으로 옮길 수 있는 캐시 \(caches.count)개(\(sizeText(movable)))",
                "Used by AI tools · \(caches.count) caches you can move to the Trash (\(sizeText(movable)))")
            : L("상단 조사 버튼으로 목록을 갱신하세요", "Press Scan at the top to update this list")
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(sizeText(total))
                    .font(.system(size: 30, weight: .semibold))
                    .monospacedDigit()
                Text(caption).foregroundStyle(.secondary)
                Spacer()
                if model.aiRows.contains(where: { $0.bytes == nil }) {
                    Text(L("재지 못한 위치는 합계에서 빠졌습니다", "Unmeasured locations are left out of the total"))
                        .foregroundStyle(.secondary)
                }
            }
            UsageBar(solid: Double(Model.bytes(caches, selectedOnly: true)) / Double(max(1, total)),
                     tinted: Double(movable) / Double(max(1, total)))
        }
    }

    private var resultsSummary: some View {
        let category = model.category ?? .apps
        let showsBar = category != .usage && category != .kept && category != .overview
        let scoped = model.resultIDs != nil
        let inventory = scoped || category == .overview ? model.unsortedVisible : (showsBar ? model.inventoryRows(category) : [])
        let rows = scoped || category == .overview ? inventory : inventory.filter { $0.lastDate != nil }
        let allBytes = showsBar ? Model.bytes(scoped ? rows : model.all(category)) : 0
        let staleBytes = showsBar ? Model.bytes(rows) : 0
        let headline =
            switch category {
            case .overview: L("\(rows.count)개", "\(rows.count) items")
            case .usage: sizeText(model.usageHome?.bytes ?? 0)
            case .kept: L("\(model.kept.count)개", "\(model.kept.count) items")
            default: sizeText(staleBytes)
            }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(headline)
                    .font(.system(size: 30, weight: .semibold))
                    .monospacedDigit()
                Text(caption(category, rowCount: rows.count, inventoryCount: inventory.count))
                    .foregroundStyle(.secondary)
                Spacer()
                if let query = model.fileQuery, scoped {
                    if query.offset > 0 { filePageButton(L("이전", "Previous"), query: query, direction: -1) }
                    if model.moreFileMatches { filePageButton(L("다음", "Next"), query: query, direction: 1) }
                }
                if scoped {
                    Button(L("전체 목록 보기", "Show Full List")) { model.showOverview() }
                } else {
                    Text(trailing(category, allBytes: allBytes))
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if showsBar {
                let selectable = !scoped && category == .files ? model.listed(.files) : inventory
                let selectedBytes = Model.bytes(selectable, selectedOnly: true)
                UsageBar(
                    solid: Double(selectedBytes) / Double(max(1, allBytes)),
                    tinted: Double(staleBytes) / Double(max(1, allBytes)))
            }
        }
    }

    private func filePageButton(_ title: String, query: FolderScan.FileQuery, direction: Int) -> some View {
        Button(title) {
            var next = query
            next.offset += direction * FolderScan.FileQuery.limit
            Task {
                _ = await model.findFiles(next, isCurrent: { model.category == .files && model.fileQuery == query })
            }
        }
    }

    private func caption(_ category: Category, rowCount: Int, inventoryCount: Int) -> String {
        if category == .kept { return L("계속 보관하는 항목 · 검토 목록과 합계에서 빠지고 휴지통으로 옮길 수 없습니다", "Items you keep · left out of review lists and totals, and never moved to the Trash") }
        if model.resultIDs != nil, model.fileQuery == nil { return L("대화에서 찾은 항목 · \(rowCount)개", "Found in chat · \(rowCount) items") }
        if category == .overview { return L("조사한 항목 모아보기", "Everything scanned so far") }
        if model.resultIDs == nil, !model.isScanned(category) { return L("상단 조사 버튼으로 목록을 갱신하세요", "Press Scan at the top to update this list") }
        switch category {
        case .files:
            if let query = model.fileQuery {
                let scope = query.folder.map(tildePath) ?? L("파일 검색", "File search")
                let page = query.offset > 0 || model.moreFileMatches ? L(" · \(query.offset / FolderScan.FileQuery.limit + 1)페이지", " · page \(query.offset / FolderScan.FileQuery.limit + 1)") : ""
                let kind = query.videosOnly ? L("영상 ", "video ") : ""
                return L("\(scope) \(query.name) · \(kind)\(rowCount)개", "\(scope) \(query.name) · \(rowCount) \(kind)files") + page
            }
            return L("파일 \(inventoryCount)개", "\(inventoryCount) files")
        case .aiStorage:
            return L("AI 도구 캐시 \(rowCount)개", "\(rowCount) AI tool caches")
        case .leftovers:
            if model.leftoversUnavailable { return L("Spotlight의 앱 목록을 쓸 수 없어 판단하지 않았습니다", "Spotlight's app list is unavailable, so leftovers were not judged") }
            return L("\(model.thresholdDays)일 넘게 바뀌지 않은, 연결된 앱을 찾지 못한 항목 \(rowCount)개", "\(rowCount) items with no matching app, unchanged for over \(model.thresholdDays) days")
        case .usage:
            guard let home = model.usageHome else { return "" }
            guard let date = model.baselineDate(.usage) else { return L("홈 폴더 전체 · 다음 날 스캔부터 변화를 보여줍니다", "Whole home folder · changes appear from tomorrow's scan") }
            return L("홈 폴더 전체 · \(dayText(date)) 스캔 이후 \(changeText(home.change))", "Whole home folder · \(changeText(home.change)) since the \(dayText(date)) scan")
        default:
            let what = category == .apps ? L("최근 사용 기록이 없는 앱", "apps with no recorded use") : L("변경 기록이 없는 폴더", "folders with no changes")
            var text = L("\(model.thresholdDays)일 넘게 \(what) \(rowCount)개", "\(rowCount) \(what) for over \(model.thresholdDays) days")
            let unknown = inventoryCount - rowCount
            if unknown > 0 { text += L(" · 날짜를 알 수 없는 것 \(unknown)개", " · \(unknown) with unknown dates") }
            return text
        }
    }

    private func trailing(_ category: Category, allBytes: Int64) -> String {
        switch category {
        case .apps: L("앱 스캔 합계 \(sizeText(allBytes))", "All scanned apps \(sizeText(allBytes))")
        case .folders: L("폴더 스캔 합계 \(sizeText(allBytes))", "All scanned folders \(sizeText(allBytes))")
        case .usage where model.usageHome?.complete == false: L("일부 경로는 집계에서 빠졌습니다", "Some paths were left out of the totals")
        default: ""
        }
    }
}

/// 전체 중 오래된 몫(옅은 강조색)과 그중 고른 몫(진한 강조색).
private struct UsageBar: View {
    let solid: Double
    let tinted: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(.primary.opacity(0.08))
                Rectangle().fill(.tint.opacity(0.35)).frame(width: geo.size.width * tinted)
                Rectangle().fill(.tint).frame(width: geo.size.width * solid)
            }
        }
        .frame(height: 6)
        .clipShape(.capsule)
        .accessibilityHidden(true)
    }
}

/// 스캔 진행 막대. 용량 막대와 같은 자리, 같은 모양이라 스캔이 끝날 때 화면이 덜컹거리지 않는다.
private struct ScanBar: View {
    let fraction: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let fraction, fraction > 0 {
                ProgressView(value: fraction).animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: fraction)
            } else if reduceMotion {
                ProgressView(value: 0).overlay(alignment: .leading) {
                    Capsule().fill(.tint).frame(width: 32, height: 4)
                }
            } else {
                ProgressView()
            }
        }
        .progressViewStyle(.linear)
        .frame(maxWidth: .infinity)
        .accessibilityLabel(L("조사 진행", "Scan progress"))
        .accessibilityValue(fraction.map { L("\(Int($0 * 100))퍼센트", "\(Int($0 * 100)) percent") } ?? L("조사 중", "Scanning"))
    }
}

struct Pulse: ViewModifier {
    let active: Bool
    @State private var dim = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(active && dim && !reduceMotion ? 0.68 : 1)
            .animation(active && !reduceMotion ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : nil, value: dim)
            .onAppear { dim = true }
    }
}

/// 스캔 결과가 아직 없을 때 목록 자리를 채우는 자리표시 행.
private struct SkeletonRows: View {
    var body: some View {
        Canvas { context, size in
            let widths: [CGFloat] = [0.44, 0.33, 0.5, 0.38, 0.28]
            let width = size.width - 20
            guard width > 60, size.height >= 36 else { return }
            let rows = Int(min(16, (size.height - 8) / 28))
            for index in 0..<rows {
                let top = 8 + CGFloat(index) * 28
                if index.isMultiple(of: 2) {
                    let stripe = CGRect(x: 10, y: top, width: width, height: 28)
                    context.fill(Path(roundedRect: stripe, cornerRadius: 5), with: .color(.primary.opacity(0.035)))
                }
                for (x, length) in [(20, 13), (45, width * widths[index % widths.count]),
                                    (width * 0.75, width * 0.12), (width * 0.9, width * 0.08)] {
                    let bar = CGRect(x: x, y: top + 8, width: length, height: 11)
                    context.fill(Path(roundedRect: bar, cornerRadius: 3), with: .color(.secondary.opacity(0.36)))
                }
            }
        }
        .background(Surface.base, ignoresSafeAreaEdges: [])
        .clipped()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("조사 결과를 불러오는 중", "Loading scan results"))
    }

}

private struct ItemTable: View {
    @Bindable var model: Model
    @Binding var preview: URL?

    var body: some View {
        let rows = model.visible
        ScrollViewReader { proxy in
            tables(rows)
                .background {
                    let state = model.headerCheckState(for: rows)
                    SelectionHeader(state: state ?? .none, enabled: state != nil, toggle: model.toggleVisibleChecks)
                        .id(model.category)
                }
                .onChange(of: model.focusedID) { _, id in
                    guard let id, rows.contains(where: { $0.id == id }) else { return }
                    // Let NSTableView finish the selection update before scrolling it.
                    DispatchQueue.main.async {
                        if model.focusedID == id { proxy.scrollTo(id) }
                    }
                }
        }
    }

    private func tables(_ rows: [Item]) -> some View {
        Group {
            switch model.category {
            case .overview, nil: overview(rows)
            case .folders: folders(rows)
            case .files: files(rows)
            case .leftovers: leftovers(rows)
            default: apps(rows)
            }
        }
        .contextMenu(forSelectionType: Item.ID.self) { ids in
            if ids.count > 1 {
                Button(L("\(ids.count)개 검토에 담기", "Add \(ids.count) to Review")) { model.addRowsToReview(ids) }
            } else if let item = model.items.first(where: { ids.contains($0.id) }) {
                Button(L("미리 보기", "Quick Look")) { preview = URL(fileURLWithPath: item.paths[0].path) }
                Button(L("Finder에서 보기", "Show in Finder")) { reveal(item.paths[0].path) }
                Divider()
                if model.kept[item.keepKey] != nil {
                    Button(L("보관 해제", "Stop Keeping")) { model.unkeep(item.keepKey) }
                } else {
                    Button(L("계속 보관", "Keep")) { model.keep(item.id) }
                }
            }
        } primaryAction: { ids in
            if ids.count == 1, let item = model.items.first(where: { ids.contains($0.id) }) { reveal(item.paths[0].path) }
        }
        .onKeyPress(.space) {
            guard let item = model.focused else { return .ignored }
            preview = URL(fileURLWithPath: item.paths[0].path)
            return .handled
        }
        .overlay {
            if rows.isEmpty {
                if model.scanningVisibleList && model.resultIDs == nil {
                    SkeletonRows().padding(.top, 26)
                } else {
                    Text(emptyText).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var emptyText: String {
        if model.awaitsAccess(model.category ?? .overview) { return L("폴더 접근을 선택하면 조사를 시작합니다.", "Choose how to allow folder access to start scanning.") }
        if model.resultIDs == nil, !model.isScanned(model.category ?? .overview) {
            return model.category == nil || model.category == .overview
                ? L("조사 결과가 여기에 표시됩니다.", "Scan results appear here.") : L("조사 버튼을 눌러 이 탭을 확인하세요.", "Press Scan to check this tab.")
        }
        switch model.category {
        case .folders: return L("기준보다 오래된 폴더를 찾지 못했습니다.", "No folders are older than the threshold.")
        case .overview, nil: return L("조건에 맞는 정리 후보가 없습니다.", "Nothing matches.")
        case .files: return model.resultIDs == nil ? L("기준 크기 이상의 파일이 없습니다.", "No files are above the size threshold.") : L("조건에 맞는 파일을 찾지 못했습니다.", "No matching files.")
        case .leftovers:
            return model.leftoversUnavailable
                ? L("Spotlight 색인이 켜져 있어야 판단할 수 있습니다.", "Spotlight indexing must be on to judge leftovers.") : L("연결된 앱을 찾지 못한 항목이 없습니다.", "Every item has a matching app.")
        default: return L("기준에 해당하는 앱을 찾지 못했습니다.", "No apps match the threshold.")
        }
    }

    /// 비교할 기준 스캔이 있으면 그 날짜를 열 제목으로 보여준다.
    private var changeTitle: String {
        model.baselineDate(model.category ?? .apps).map { L(dayText($0) + " 이후", "Since " + dayText($0)) } ?? L("지난 스캔 이후", "Since Last Scan")
    }

    private func overview(_ rows: [Item]) -> some View {
        Table(rows, selection: $model.highlightedRows, sortOrder: $model.sortOrder) {
            TableColumn("") { check($0) }.width(18)
            TableColumn(L("이름", "Name"), value: \.name) { item in
                Text(item.name).lineLimit(1).truncationMode(.middle)
            }
            TableColumn(L("종류", "Kind")) { item in Text(item.category.title) }.width(85)
            TableColumn(L("크기", "Size"), value: \.total) { item in Text(sizeText(item.total)).monospacedDigit() }
                .width(86).alignment(.trailing)
        }
    }

    private func apps(_ rows: [Item]) -> some View {
        Table(rows, selection: $model.highlightedRows, sortOrder: $model.sortOrder) {
            TableColumn("") { check($0) }
                .width(18)
            TableColumn(L("이름", "Name"), value: \.name) { name($0) }
            TableColumn(L("최근 사용 기록", "Last Used"), value: \.lastSort) { ago($0) }
                .width(110)
            TableColumn(L("본체", "App"), value: \.bundleBytes) { Text(sizeText($0.bundleBytes)).monospacedDigit() }
                .width(76)
                .alignment(.trailing)
            TableColumn(L("관련 파일", "Related Files"), value: \.relatedBytes) { Text(sizeText($0.relatedBytes)).monospacedDigit() }
                .width(76)
                .alignment(.trailing)
            TableColumn(changeTitle, value: \.changeSort) { change($0.change) }
                .width(96)
                .alignment(.trailing)
            TableColumn(L("합계", "Total"), value: \.total) { Text(sizeText($0.total)).monospacedDigit().fontWeight(.medium) }
                .width(76)
                .alignment(.trailing)
        }
    }

    private func folders(_ rows: [Item]) -> some View {
        Table(rows, selection: $model.highlightedRows, sortOrder: $model.sortOrder) {
            TableColumn("") { check($0) }
                .width(18)
            TableColumn(L("이름", "Name"), value: \.name) { item in
                Text(item.name).lineLimit(1).truncationMode(.middle)
            }
            TableColumn(L("마지막 변경", "Last Changed"), value: \.lastSort) { ago($0) }
                .width(110)
            TableColumn(L("종류", "Kind")) { item in
                Text(item.regenerable ? L("다시 받을 수 있음", "Redownloadable") : L("원본일 수 있음", "May be an original"))
            }
            .width(120)
            TableColumn(changeTitle, value: \.changeSort) { change($0.change) }
                .width(96)
                .alignment(.trailing)
            TableColumn(L("크기", "Size"), value: \.total) { Text(sizeText($0.total)).monospacedDigit().fontWeight(.medium) }
                .width(76)
                .alignment(.trailing)
        }
    }

    private func files(_ rows: [Item]) -> some View {
        Table(rows, selection: $model.highlightedRows, sortOrder: $model.sortOrder) {
            TableColumn("") { check($0) }
                .width(18)
            TableColumn(L("이름", "Name"), value: \.name) { name($0) }
            TableColumn(L("마지막 변경", "Last Changed"), value: \.lastSort) { ago($0) }
                .width(110)
            TableColumn(L("종류", "Kind")) { item in
                Text(item.regenerable ? L("설치 파일", "Installer") : FolderScan.FileKind(name: item.id) == .video ? L("영상", "Video") : L("파일", "File"))
            }
            .width(70)
            TableColumn(changeTitle, value: \.changeSort) { change($0.change) }
                .width(96)
                .alignment(.trailing)
            TableColumn(L("크기", "Size"), value: \.total) { Text(sizeText($0.total)).monospacedDigit().fontWeight(.medium) }
                .width(76)
                .alignment(.trailing)
        }
    }

    private func leftovers(_ rows: [Item]) -> some View {
        Table(rows, selection: $model.highlightedRows, sortOrder: $model.sortOrder) {
            TableColumn("") { check($0) }
                .width(18)
            TableColumn(L("번들 ID", "Bundle ID"), value: \.name) { item in
                Text(item.name).lineLimit(1).truncationMode(.middle)
            }
            TableColumn(L("마지막 변경", "Last Changed"), value: \.lastSort) { ago($0) }
                .width(110)
            TableColumn(L("위치", "Location")) { item in Text(L("\(item.paths.count)곳", "\(item.paths.count)")) }
                .width(50)
                .alignment(.trailing)
            TableColumn(L("크기", "Size"), value: \.total) { Text(sizeText($0.total)).monospacedDigit().fontWeight(.medium) }
                .width(76)
                .alignment(.trailing)
        }
    }

    private func check(_ item: Item) -> some View {
        TriStateCheckbox(state: item.selection, label: L("\(item.name) 정리 대상", "Clean up \(item.name)")) {
            if model.canSelect(item), model.highlightedRows.count > 1, model.highlightedRows.contains(item.id) {
                model.setRowChecks(model.highlightedRows, to: item.selection != .all)
            } else { model.toggle(item.id) }
        }
            .fixedSize()
            .disabled(!model.canPersonSelect(item))
    }

    private func name(_ item: Item) -> some View {
        HStack(spacing: 6) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.paths[0].path))
                .resizable()
                .frame(width: 18, height: 18)
            Text(item.name).lineLimit(1).truncationMode(.middle)
        }
    }

    private func ago(_ item: Item) -> some View {
        Text(item.category == .apps ? dateText(item.lastDate) : agoText(item.lastDate))
            .foregroundStyle(item.lastDate == nil ? .secondary : .primary)
            .help(item.category == .apps ? item.usageSource : L("안에 든 파일의 최근 변경 기록", "Most recent change to a file inside"))
    }

    private func change(_ change: Item.Change?) -> some View {
        let quiet = change == .bytes(0) || change == .incomparable
        return Text(changeText(change))
            .monospacedDigit()
            .foregroundStyle(quiet ? .secondary : .primary)
    }
}

/// SwiftUI의 macOS Table은 열 제목으로 텍스트만 받으므로 실제 헤더에 체크박스를 단다.
private struct SelectionHeader: NSViewRepresentable {
    let state: Item.Selection
    let enabled: Bool
    let toggle: () -> Void

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.button.allowsMixedState = true
        return anchor
    }

    func updateNSView(_ view: Anchor, context: Context) {
        view.action = toggle
        view.button.state = state == .all ? .on : state == .partial ? .mixed : .off
        view.button.isEnabled = enabled
        view.attachAfterLayout()
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) {
        view.button.removeFromSuperview()
        view.action = nil
    }

    final class Anchor: NSView {
        var action: (() -> Void)?
        let button = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        private var queued = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didUpdateNotification, object: nil)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(windowUpdated), name: NSWindow.didUpdateNotification, object: window)
                attachAfterLayout()
            } else { button.removeFromSuperview() }
        }

        @objc private func windowUpdated() {
            if button.window !== window || button.superview == nil { attachAfterLayout() }
        }

        override func layout() {
            super.layout()
            attachAfterLayout()
        }

        func attachAfterLayout() {
            guard !queued else { return }
            queued = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                queued = false
                guard action != nil, let content = window?.contentView else { return }
                func findTable(_ view: NSView) -> NSTableView? {
                    if view.isHidden { return nil }
                    if let table = view as? NSTableView, table.numberOfColumns > 1,
                       table.tableColumns.first?.title == "", table.headerView != nil { return table }
                    for child in view.subviews {
                        if let table = findTable(child) { return table }
                    }
                    return nil
                }
                guard let table = findTable(content), let header = table.headerView else { return }
                if button.superview !== header {
                    // All inventory cells are single-line. Avoid measuring them during a table update.
                    table.usesAutomaticRowHeights = false
                    table.rowHeight = max(table.rowHeight, 24)
                    button.allowsMixedState = true
                    button.target = self
                    button.action = #selector(clicked)
                    button.toolTip = L("현재 목록 전체 선택 또는 해제", "Select or deselect everything in this list")
                    button.setAccessibilityLabel(L("현재 목록 전체 선택", "Select all in this list"))
                    button.sizeToFit()
                    header.addSubview(button)
                }
                let cell = header.headerRect(ofColumn: 0)
                button.setFrameOrigin(NSPoint(x: (cell.midX - button.frame.width / 2).rounded(),
                                              y: (cell.midY - button.frame.height / 2).rounded()))
            }
        }

        @objc private func clicked() { action?() }
    }
}

private struct TriStateCheckbox: View {
    let state: Item.Selection
    let label: String
    let action: () -> Void

    var body: some View {
        let (icon, value) = switch state {
        case .none: ("square", L("선택 안 함", "Unchecked"))
        case .partial: ("minus.square.fill", L("일부 선택", "Partially checked"))
        case .all: ("checkmark.square.fill", L("선택함", "Checked"))
        }
        Button(action: action) {
            Image(systemName: icon)
                .foregroundStyle(state == .none ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

/// 고른 항목의 경로별 용량. 여기서 체크한 경로만 휴지통으로 간다.
private struct Detail: View {
    @Bindable var model: Model
    @Binding var preview: URL?
    let item: Item

    var body: some View {
        VStack(spacing: 0) {
            header(item)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(item.paths) { entry in
                        PathRow(model: model, item: item, entry: entry, preview: $preview)
                    }
                }
                .padding(.bottom, 8)
            }
        }
        .frame(height: min(170, 64 + CGFloat(item.paths.count) * 29))
        .background(Surface.secondary, ignoresSafeAreaEdges: [])
    }

    @State private var findingFilesIn: String?
    @State private var choosingDate = false
    @State private var reportedDay = Date.now

    private func header(_ item: Item) -> some View {
        let lines = explanation(item)
        return HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(lines.0)
                Text(lines.1).foregroundStyle(.secondary)
            }
            Spacer()
            if item.category == .folders {
                Button(findingFilesIn == item.id ? L("파일 찾는 중…", "Finding Files…") : L("안의 파일 보기", "Show Files Inside")) {
                    findingFilesIn = item.id
                    Task {
                        defer { if findingFilesIn == item.id { findingFilesIn = nil } }
                        _ = await model.findFiles(.init(name: "", folder: item.id), isCurrent: { model.focusedID == item.id })
                    }
                }.disabled(findingFilesIn == item.id)
            }
            if item.category == .apps && !model.isExample {
                Button(L("사용일 입력…", "Set Last Used…")) { reportedDay = .now; choosingDate = true }
                    .popover(isPresented: $choosingDate) {
                        VStack {
                            DatePicker(L("사용한 날짜", "Date Used"), selection: $reportedDay, in: ...Date.now, displayedComponents: .date)
                            Button(L("저장", "Save")) {
                                model.reportUse(for: item.id, on: reportedDay)
                                choosingDate = false
                            }
                        }.padding()
                    }
            }
            if model.kept[item.keepKey] != nil {
                Button(L("보관 해제", "Stop Keeping")) { model.unkeep(item.keepKey) }
            } else if !model.isKept(item) {
                Button(L("계속 보관", "Keep")) { model.keep(item.id) }
                    .help(L("다음 스캔부터 검토 목록에 올리지 않고, 휴지통으로 옮길 수 없게 합니다.", "Leaves it out of review lists from the next scan and prevents moving it to the Trash."))
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private func explanation(_ item: Item) -> (String, String) {
        let changed = dateText(item.lastDate)
        switch item.category {
        case .apps:
            let recorded = L("Spotlight 기록 · ", "Spotlight record · ") + dateText(item.spotlightDate, time: .shortened)
            let source = item.usageSource == "Spotlight" ? recorded : recorded + " · " + item.usageSource + " " + changed
            if let activity = item.relatedActivity {
                return (source, L("관련 파일 변경 · " + dateText(activity) + " (백그라운드 활동 포함)", "Related files changed · " + dateText(activity) + " (includes background activity)"))
            }
            return (source, L("명령줄 실행 등 일부 사용은 macOS 기록에서 빠질 수 있습니다.", "macOS may not record some use, such as launches from the command line."))
        case .leftovers:
            return (L("이 번들 ID의 앱을 찾지 못했습니다 · 마지막 변경 ", "No app found for this bundle ID · last changed ") + changed,
                    L("명령줄 도구나 다른 곳에 설치된 앱이 쓰는 것일 수 있습니다. 확실한 것만 직접 고르세요.", "A command-line tool or an app installed elsewhere may still use it. Check only what you're sure about."))
        case .aiStorage:
            return (L("안에 든 파일이 마지막으로 바뀐 날 · ", "Last change to a file inside · ") + changed,
                    L("앱이 다시 만드는 캐시입니다. 주의 문구를 읽고 직접 고르세요.", "The app rebuilds this cache. Read the caution, then decide."))
        case .files:
            return (L("마지막으로 바뀐 날 · ", "Last changed · ") + changed, L("미리 보기로 내용을 확인한 뒤 직접 고르세요.", "Check the contents with Quick Look, then decide."))
        default:
            return (L("안에 든 파일이 마지막으로 바뀐 날 · ", "Last change to a file inside · ") + changed,
                    item.regenerable ? L("다시 내려받거나 만들 수 있는 종류입니다.", "This kind can be downloaded or rebuilt again.") : L("원본일 수 있습니다. 내용을 확인한 뒤 직접 고르세요.", "This may be an original. Check its contents, then decide."))
        }
    }
}

private struct PathRow: View {
    let model: Model
    let item: Item
    let entry: PathEntry
    @Binding var preview: URL?

    var body: some View {
        HStack(spacing: 10) {
            // 사람이 직접 바꾼 체크는 더는 AI가 고른 것이 아니다.
            Toggle(isOn: Binding(get: { entry.included }, set: { model.personSet(entry.path, in: item.id, to: $0) })) {
                Text(tildePath(entry.path))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .disabled(!model.canPersonSelect(item, path: entry.path))
            if model.assistantPicks.contains(entry.path) {
                Text(L("AI가 선택", "Checked by AI"))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let caution = entry.caution {
                Text(caution)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if entry.linkedBytes > 0 {
                Text("Finder " + sizeText(entry.finderBytes))
                    .foregroundStyle(.secondary)
                    .help(L("Finder는 한 파일에 연결된 여러 경로를 각각 셉니다. Dustoff의 합계에서는 한 번만 셉니다.", "Finder counts every path to a hard-linked file. Dustoff counts it once."))
            }
            Button(L("미리 보기", "Quick Look"), systemImage: "eye") { preview = URL(fileURLWithPath: entry.path) }
                .help(L("미리 보기", "Quick Look"))
            Button(L("Finder에서 보기", "Show in Finder"), systemImage: "folder") { reveal(entry.path) }
                .help(L("Finder에서 보기", "Show in Finder"))
            Text(sizeText(entry.bytes))
                .monospacedDigit()
                .foregroundStyle(entry.included ? .primary : .secondary)
                .frame(minWidth: 64, alignment: .trailing)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 20)
        .padding(.vertical, 3)
    }
}

private struct ActionBar: View {
    let model: Model
    let rows: [PathEntry]
    let chosen: [PathEntry]
    let action: () -> Void

    @State private var anchor: String?

    var body: some View {
        let checked = Set(chosen.map(\.path))
        let pending = checked.isEmpty ? rows.count : rows.count { !$0.included && !Model.hasAncestor(of: $0.path, in: checked) }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("휴지통 이동 검토", "Review Before Moving to Trash")).font(.headline)
                Spacer()
                Button(L("\(chosen.count)개 휴지통으로 이동…", "Move \(chosen.count) to Trash…"), action: action)
                    .buttonStyle(.borderedProminent)
                    .disabled(chosen.isEmpty)
            }
            HStack {
                Button(L("전체 체크", "Check All")) { model.setReviewChecks(Set(rows.map(\.path)), to: true) }
                    .disabled(pending == 0)
                    .help(L("AI 도구 캐시는 전체 체크에 들어가지 않습니다. 하나씩 직접 체크하세요.", "AI tool caches are left out of Check All. Check them one at a time."))
                Button(L("전체 해제", "Uncheck All")) { model.setReviewChecks(Set(rows.map(\.path)), to: false) }.disabled(checked.isEmpty)
                Spacer()
                Text(L("선택 \(chosen.count)개 · \(sizeText(chosen.reduce(0) { $0 + $1.bytes }))   확인 대기 \(pending)개", "\(chosen.count) checked · \(sizeText(chosen.reduce(0) { $0 + $1.bytes }))   \(pending) waiting"))
                    .monospacedDigit().foregroundStyle(.secondary)
            }.controlSize(.small)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(rows) { entry in
                        let covered = Model.hasAncestor(of: entry.path, in: checked)
                        HStack {
                            Toggle(isOn: Binding(get: { covered || entry.included }, set: { on in
                                if NSEvent.modifierFlags.contains(.shift), let anchor,
                                   let a = rows.firstIndex(where: { $0.path == anchor }),
                                   let b = rows.firstIndex(where: { $0.path == entry.path }) {
                                    let range = rows[min(a,b)...max(a,b)].filter { !Model.hasAncestor(of: $0.path, in: checked) }
                                    model.setReviewChecks(Set(range.map(\.path)), to: on)
                                } else { model.setReviewChecks([entry.path], to: on, direct: true) }
                                anchor = entry.path
                            })) {
                                Text(tildePath(entry.path)).lineLimit(1).truncationMode(.middle)
                            }
                            .toggleStyle(.checkbox).disabled(covered).help(entry.path)
                            Spacer(minLength: 4)
                            if let note = covered ? L("상위 폴더에 포함", "Inside a checked folder") : (entry.caution ?? (model.assistantPicks.contains(entry.path) ? L("AI가 선택", "Checked by AI") : nil)) {
                                Text(note).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(sizeText(entry.bytes)).monospacedDigit()
                            Button { model.dismissReviewPath(entry.path) } label: {
                                Label(L("검토에서 빼기", "Remove from Review"), systemImage: "xmark").labelStyle(.iconOnly)
                            }.buttonStyle(.borderless).disabled(covered)
                        }
                    }
                }.padding(.trailing, 4)
            }
            .frame(height: CGFloat(min(rows.count, 4)) * 25)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Surface.secondary, ignoresSafeAreaEdges: [])
        .overlay(alignment: .top) { Divider() }
    }
}

/// 방금 한 이동의 결과. 별도 화면으로 넘어가지 않고 같은 자리에서 알리고, 되돌릴 수 있게 한다.
private struct MoveStatus: View {
    let model: Model
    let move: Model.MoveResult
    @State private var showingFailures = false

    var body: some View {
        HStack(spacing: 10) {
            Text(text)
                .monospacedDigit()
            if !move.failed.isEmpty {
                Button(move.undone ? L("되돌리지 못한 경로", "Paths Not Restored") : L("옮기지 못한 경로 \(move.failed.count)개", "\(move.failed.count) Paths Not Moved")) { showingFailures = true }
                    .popover(isPresented: $showingFailures) { failures }
            }
            Spacer()
            if !move.moved.isEmpty {
                Button(L("되돌리기", "Undo")) { model.undoLastMove() }
            }
            Button(L("닫기", "Close"), systemImage: "xmark") { model.lastMove = nil }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Surface.secondary, ignoresSafeAreaEdges: [])
        .overlay(alignment: .top) { Divider() }
    }

    private var text: String {
        if move.undone { return L("\(move.failed.count)개는 되돌리지 못해 휴지통에 그대로 있습니다.", "\(move.failed.count) could not be restored and are still in the Trash.") }
        if move.moved.isEmpty { return L("휴지통으로 옮긴 것이 없습니다.", "Nothing was moved to the Trash.") }
        return L("경로 \(move.moved.count)개(\(sizeText(move.bytes)))를 휴지통으로 옮겼습니다. 공간은 휴지통을 비우면 확보됩니다.", "Moved \(move.moved.count) paths (\(sizeText(move.bytes))) to the Trash. Empty the Trash to free the space.")
    }

    private var failures: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(move.undone ? L("되돌리지 못한 경로", "Paths Not Restored") : L("옮기지 못한 경로", "Paths Not Moved")).font(.headline)
            List(move.failed, id: \.path) { failure in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tildePath(failure.path)).lineLimit(1).truncationMode(.middle)
                        Text(failure.reason.message).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("Finder에서 보기", "Show in Finder"), systemImage: "folder") { reveal(failure.path) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help(L("Finder에서 보기", "Show in Finder"))
                }
            }
        }
        .padding()
        .frame(width: 480, height: 260)
    }
}

/// 최종 확인. 여기 보이는 경로가 옮겨지는 전부다. 빨간색은 이 버튼에만 쓴다.
private struct Confirm: View {
    let model: Model
    let chat: Chat
    @Environment(\.dismiss) private var dismiss
    /// 창을 열 때의 선택. 버튼은 선택이 이 목록 그대로일 때만 옮긴다.
    @State private var entries: [PathEntry]
    @State private var changed = false

    init(model: Model, chat: Chat) {
        self.model = model
        self.chat = chat
        _entries = State(initialValue: model.selectedEntries)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("경로 \(entries.count)개(\(sizeText(entries.reduce(0) { $0 + $1.bytes })))를 휴지통으로 옮길까요?", "Move \(entries.count) paths (\(sizeText(entries.reduce(0) { $0 + $1.bytes }))) to the Trash?"))
                .font(.headline)
            Text(changed ? L("그사이 선택이 바뀌어 목록을 새로 불러왔습니다. 다시 확인하세요.", "The selection changed, so the list was reloaded. Check it again.")
                         : L("휴지통에서 되돌릴 수 있습니다. 공간은 휴지통을 비우면 확보됩니다.", "You can put them back from the Trash. Empty the Trash to free the space."))
                .foregroundStyle(.secondary)
            List(entries) { entry in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        // 경로는 줄이지 않고 전부 보여준다.
                        Text(tildePath(entry.path))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        if let note = note(entry) {
                            Text(note).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Text(sizeText(entry.bytes)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .listStyle(.bordered)
            HStack {
                Spacer()
                Button(L("취소", "Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L("휴지통으로 이동", "Move to Trash")) {
                    if model.isExample || model.trashSelected(expecting: Set(entries.map(\.path))) {
                        chat.noteMove()
                        dismiss()
                    } else {
                        entries = model.selectedEntries
                        changed = true
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(entries.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 580, height: 420)
    }

    private func note(_ entry: PathEntry) -> String? {
        let notes = [model.assistantPicks.contains(entry.path) ? L("AI가 선택", "Checked by AI") : nil, entry.caution].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " · ")
    }
}

/// 홈 폴더가 어디에 얼마나 쓰이는지와 지난 스캔 이후의 변화. 정리 대상이 아니라 살펴보는 용도다.
private struct UsageTable: View {
    let model: Model
    @State private var sortOrder = [KeyPathComparator(\UsageRow.bytes, order: .reverse)]
    @State private var selection: UsageRow.ID?

    var body: some View {
        table
    }

    private var table: some View {
        let home = model.usageHome?.path
        return Table(model.usage.filter { $0.path != home }.sorted(using: sortOrder), selection: $selection, sortOrder: $sortOrder) {
            TableColumn(L("위치", "Location"), value: \.path) { row in
                HStack(spacing: 8) {
                    Text(tildePath(row.path)).lineLimit(1).truncationMode(.middle)
                    if !row.complete {
                        Text(L("일부 읽지 못함", "Partly unreadable")).foregroundStyle(.secondary)
                    }
                }
            }
            TableColumn(model.baselineDate(.usage).map { L(dayText($0) + " 이후", "Since " + dayText($0)) } ?? L("지난 스캔 이후", "Since Last Scan"), value: \.changeSort) { row in
                Text(changeText(row.change))
                    .monospacedDigit()
                    .foregroundStyle(row.change == .bytes(0) || row.change == .incomparable ? .secondary : .primary)
            }
            .width(110)
            .alignment(.trailing)
            TableColumn(L("크기", "Size"), value: \.bytes) { Text(sizeText($0.bytes)).monospacedDigit().fontWeight(.medium) }
                .width(86)
                .alignment(.trailing)
        }
        .contextMenu(forSelectionType: UsageRow.ID.self) { paths in
            if let path = paths.first {
                Button(L("Finder에서 보기", "Show in Finder")) { reveal(path) }
            }
        } primaryAction: { paths in
            if let path = paths.first { reveal(path) }
        }
        .overlay {
            if model.usage.isEmpty && model.scanningVisibleList {
                SkeletonRows().padding(.top, 26)
            } else if model.usage.isEmpty {
                Text(model.awaitsAccess(.usage) ? L("폴더 접근을 선택하면 조사를 시작합니다.", "Choose how to allow folder access to start scanning.") :
                        (model.isScanned(.usage) ? L("홈 폴더를 재지 못했습니다.", "Couldn't measure the home folder.") : L("조사 버튼을 눌러 용량을 확인하세요.", "Press Scan to measure usage.")))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct AIStoragePrompt: View {
    @State private var copied = false

    private static let prompt = """
        Review the completed AI Tool Storage scan in Dustoff. My priority is to keep all current work usable, including projects and conversations that I may reopen later. Look for disk space I can reclaim without losing work, interrupting a task, signing in again, or reinstalling anything.

        1. Read Dustoff’s current AI Tool Storage scan results. If the scan is still running, wait for it to finish. If no results are available, ask me to run Scan in Dustoff.

        2. Explain what is taking up space using the names, sizes, and reasons Dustoff provides. Report unreadable items as unmeasured. Keep total measured usage separate from the size of any items eligible for review.

        3. Keep anything an active or paused project might need. This includes conversation history, login data, settings, project files, worktrees, Cowork task data and virtual machines, and local models or datasets that any project might use. Apply the same rule to shared data and anything whose purpose or owner is uncertain. A folder name containing “cache,” an old modification date, or an app being closed is insufficient evidence that the data is disposable.

        4. Recommend a cache for manual review only if Dustoff explicitly marks that exact location as movable for the installed app version, the owner app and its helper processes are confirmed closed, and there is evidence that current work can resume normally after the cache is rebuilt. If any of these facts are missing, leave the item alone. List each eligible cache separately with its size, the reason it qualifies, and any expected effect such as a slower first launch or a download.

        5. Leave all items unchecked. I will review and confirm any move to the macOS Trash myself in Dustoff. Use only Dustoff’s scan results. Do not open project files, read private data, run shell commands, or perform any cleanup.

        If nothing meets these conditions, say “No items are verified for safe cleanup” and briefly explain the largest items I should keep. A result of zero cleanup candidates is acceptable.
        """

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(L("조사 후 아래 프롬프트를 복사해 오른쪽 대화창에 붙여 넣으세요.",
                       "After scanning, copy the prompt below and paste it into the chat on the right."))
                    .font(.callout)
                Spacer(minLength: 8)
                Button(copied ? L("복사됨", "Copied") : L("복사", "Copy"),
                       systemImage: copied ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(Self.prompt, forType: .string)
                }
                .controlSize(.small)
                .fixedSize()
                .help(L("영어 프롬프트 전체를 복사합니다.", "Copy the full English prompt."))
            }
            ScrollView {
                Text(Self.prompt)
                    .font(.caption)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(height: 48)
            .background(Surface.secondary, in: RoundedRectangle(cornerRadius: 6))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }
}

/// AI 도구가 쓰는 공간. 위는 사람이 하나씩 골라 휴지통으로 옮길 수 있는 캐시, 아래는 용량만 보여주는 위치다.
private struct AIStorageList: View {
    let model: Model

    var body: some View {
        let all = model.inventoryRows(.aiStorage)
        let caches = (model.resultIDs.map { ids in all.filter { ids.contains($0.id) } } ?? all).sorted { $0.total > $1.total }
        if all.isEmpty && model.aiRows.isEmpty {
            if model.scanningVisibleList {
                SkeletonRows()
            } else {
                Text(model.isScanned(.aiStorage) ? L("이 Mac에서 AI 도구가 쓰는 저장공간을 찾지 못했습니다.", "No AI tool storage was found on this Mac.")
                                                 : L("조사 버튼을 눌러 이 탭을 확인하세요.", "Press Scan to check this tab."))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    heading(L("정리할 수 있는 캐시", "Caches You Can Clear"),
                            L("설치된 앱 버전에서 다시 만들어지는 것을 확인한 캐시만 나옵니다. 하나씩 직접 체크하세요. 휴지통으로 옮긴 파일은 휴지통을 비우기 전까지 공간을 차지합니다.",
                              "Only caches verified to be rebuilt by the installed app version appear here. Check them one at a time. Files in the Trash keep using space until you empty it."))
                    if caches.isEmpty {
                        Text(L("지금 휴지통으로 옮길 수 있다고 검증된 캐시가 없습니다.", "No cache is verified as safe to move right now."))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 20).padding(.vertical, 8)
                    }
                    ForEach(caches) { item in
                        let entry = item.paths[0]
                        row(name: item.name, path: entry.path, note: entry.caution ?? "", size: sizeText(entry.bytes)) {
                            Toggle(isOn: Binding(get: { entry.included }, set: { model.personSet(entry.path, in: item.id, to: $0) })) {
                                Text(L("\(item.name) 정리 대상", "Clean up \(item.name)"))
                            }
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                        }
                    }
                    if !model.aiRows.isEmpty {
                        Divider().padding(.top, 8)
                        heading(L("용량만 표시", "Size Only"),
                                L("Dustoff에서 옮기지 않는 위치입니다. 고를 수 없고, 위의 전체 사용량에만 들어갑니다.",
                                  "Dustoff doesn't move these locations. They can't be checked and only count toward the total above."))
                        ForEach(model.aiRows) { entry in
                            row(name: entry.name, path: entry.path, note: [entry.reason, entry.caution].compactMap { $0 }.joined(separator: "\n"),
                                size: size(entry)) { EmptyView() }
                        }
                        guide
                    }
                }
                .padding(.bottom, 12)
            }
        }
    }

    private func size(_ row: AIStorage.Row) -> String {
        switch row.measure {
        case .bytes(let bytes): sizeText(bytes)
        case .unreadable: L("읽지 못함", "Unreadable")
        case .notFollowed: L("재지 않음", "Not measured")
        }
    }

    private func heading(_ title: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.headline)
            Text(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 6)
    }

    private func row(name: String, path: String, note: String, size: String, @ViewBuilder check: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            check()
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(tildePath(path)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Text(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Text(size).monospacedDigit().fontWeight(.medium)
            Button(L("Finder에서 보기", "Show in Finder"), systemImage: "folder") { reveal(path) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(L("Finder에서 보기", "Show in Finder"))
        }
        .padding(.horizontal, 20).padding(.vertical, 7)
    }

    /// 모델은 각 도구의 명령으로 직접 관리한다. Dustoff는 이 명령을 실행하지 않는다.
    private var guide: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("모델을 직접 관리하려면", "To Manage Models Yourself")).font(.headline)
            Text(L("터미널에서 각 도구의 명령을 씁니다. 이 명령으로 지운 것은 휴지통을 거치지 않아 되돌릴 수 없습니다. Dustoff는 이 명령을 실행하지 않습니다.",
                   "Use each tool's own commands in Terminal. What they remove skips the Trash and can't be restored. Dustoff never runs these commands."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach([
                ("ollama list", L("받아 둔 Ollama 모델 보기", "List downloaded Ollama models")),
                ("ollama rm <model>", L("Ollama 모델 하나 지우기", "Remove one Ollama model")),
                ("hf cache ls", L("Hugging Face Hub 저장소 보기", "List Hugging Face Hub storage")),
                ("hf cache rm <repo> --dry-run", L("지워질 대상만 미리 보기(실제로 지우지 않음)", "Preview what would be removed (removes nothing)")),
            ], id: \.0) { command, meaning in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(command).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    Text(meaning).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 14)
    }
}

private struct KeptList: View {
    let model: Model

    var body: some View {
        List(model.kept.sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }, id: \.key) { key, name in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                    Text(detail(key)).foregroundStyle(.secondary)
                }
                Spacer()
                if key.hasPrefix("/") {
                    Button(L("Finder에서 보기", "Show in Finder"), systemImage: "folder") { reveal(key) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help(L("Finder에서 보기", "Show in Finder"))
                }
                Button(L("보관 해제", "Stop Keeping")) { model.unkeep(key) }
            }
            .padding(.vertical, 2)
        }
        .overlay {
            if model.kept.isEmpty {
                Text(L("계속 보관으로 표시한 항목이 없습니다.", "Nothing is marked Keep.")).foregroundStyle(.secondary)
            }
        }
    }

    private func detail(_ key: String) -> String {
        if key.hasPrefix("app:") { return L("앱 · ", "App · ") + key.dropFirst(4) }
        if key.hasPrefix("leftover:") { return L("연결된 앱 없는 파일 · ", "Leftover files · ") + key.dropFirst(9) }
        return L("이 경로 · ", "This path · ") + tildePath(key)
    }
}
