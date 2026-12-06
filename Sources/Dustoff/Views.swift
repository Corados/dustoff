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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: Model, chat: Chat, showingChat: Bool = false) {
        self.model = model
        self.chat = chat
        _showingChat = State(initialValue: showingChat)
    }

    private var motion: Animation? { reduceMotion ? nil : .snappy(duration: 0.25) }
    private var title: String { model.isExample ? "Dustoff · 예시 데이터" : "Dustoff" }

    var body: some View {
        NavigationSplitView {
            Sidebar(model: model)
        } detail: {
            VStack(spacing: 0) {
                Summary(model: model)
                Divider()
                if model.needsFolderSetup {
                    HStack(spacing: 10) {
                        Label("문서·다운로드·외장 드라이브 접근", systemImage: "folder")
                        Spacer()
                        Button("기존 권한 사용") { model.folderAccess.useCurrentPermissions() }
                            .help("기존 macOS 권한으로 조사합니다. 새 위치는 macOS에서 확인할 수 있습니다.")
                        Button("폴더 함께 허용…") { model.folderAccess.choose() }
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
                default:
                    ItemTable(model: model, preview: $preview)
                    if model.focused != nil {
                        Divider()
                        Detail(model: model, preview: $preview)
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
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if showMoveStatus, let move = model.lastMove {
                        MoveStatus(model: model, move: move)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(motion, value: rows.isEmpty)
                .animation(motion, value: showMoveStatus)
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
                    Button("저장 장치 \(model.volumes.count + 1)개", systemImage: "externaldrive") { showingStorage.toggle() }
                        .labelStyle(.titleAndIcon)
                        .help("폴더와 파일을 조사할 때 확인하는 장치")
                        .popover(isPresented: $showingStorage) {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("이 Mac", systemImage: "laptopcomputer")
                                ForEach(model.volumes) { volume in
                                    Label(volume.name, systemImage: "externaldrive")
                                        .help(volume.url.path)
                                }
                                Divider()
                                if model.folderAccess.savedCount > 0 {
                                    Text("기억한 폴더 \(model.folderAccess.savedCount)개").font(.caption)
                                }
                                Button("폴더 함께 허용…") {
                                    showingStorage = false
                                    model.folderAccess.choose()
                                }
                                .disabled(model.folderAccess.choosing)
                                .help("선택한 위치의 접근을 다음 조사에도 사용합니다.")
                            }
                            .padding()
                        }
                }
            }
            if model.category == .apps {
                ToolbarItem(placement: .primaryAction) {
                    Picker("표시할 앱", selection: $model.showAllApps) {
                        Text("검토할 앱").tag(false)
                        Text("전체 앱").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
            }
            if !model.issues.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("확인하지 못한 경로", systemImage: "exclamationmark.circle") { showingIssues = true }
                        .popover(isPresented: $showingIssues) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("확인하지 못한 경로").font(.headline)
                                Text("접근이 필요한 폴더를 함께 허용한 뒤 해당 탭을 다시 조사하세요.")
                                Button("폴더 함께 허용…") {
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
                Toggle("AI와 정리", systemImage: "bubble.left.and.bubble.right", isOn: $showingChat)
                    .help("정리 대화 열기 또는 닫기")
            }
        }
        // 확인 창이 떠 있는 동안에는 AI가 선택을 바꾸지 못한다. 그래서 창의 표시 여부를 모델이 직접 가진다.
        .sheet(isPresented: $model.isConfirming) {
            Confirm(model: model, chat: chat)
        }
        .alert("폴더 접근", isPresented: Binding(get: { model.folderAccess.notice != nil },
                                               set: { if !$0 { model.folderAccess.notice = nil } })) {
            Button("확인") { model.folderAccess.notice = nil }
        } message: { Text(model.folderAccess.notice ?? "") }
        .quickLookPreview($preview)
    }

    @ViewBuilder private var investigationControl: some View {
        let current = model.category ?? .overview
        if current == .overview {
            Menu {
                ForEach(model.investigationTabs, id: \.self) { tab in
                    Button("\(tab.title) 조사") { investigate(tab) }
                        .disabled(model.isInvestigating(tab) || model.awaitsAccess(tab))
                }
            } label: {
                Label("조사", systemImage: "magnifyingglass")
            }
            .labelStyle(.titleAndIcon)
            .help("조사할 탭 선택")
            .disabled(model.isConfirming)
        } else if model.investigationTabs.contains(current) {
            Button(model.isInvestigating(current) ? "조사 중…" : "조사", systemImage: "magnifyingglass") {
                investigate(current)
            }
            .labelStyle(.titleAndIcon)
            .help("\(current.title) 탭 조사")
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
            Section("검토") {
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
            }
            Section("기록") {
                Label(Category.usage.title, systemImage: "chart.bar")
                    .tag(Category.usage)
                Label(Category.kept.title, systemImage: "archivebox")
                    .badge(model.kept.count)
                    .tag(Category.kept)
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text("기준 기간")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("기준 기간", selection: $model.thresholdDays) {
                    Text("30일 이상").tag(30)
                    Text("90일 이상").tag(90)
                    Text("180일 이상").tag(180)
                    Text("1년 이상").tag(365)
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
        case .overview: "전체 조사 중"
        case .apps: "앱 확인 중"
        case .leftovers: "앱 없는 파일 확인 중"
        case .usage: "용량 확인 중"
        default: model.volumes.isEmpty ? "홈 폴더 확인 중" : "이 Mac과 외장 저장 장치 확인 중"
        }
        let step = model.progress
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                    .layoutPriority(1)
                if category == .overview {
                    Text("\(model.investigationTabs.count { !model.isInvestigating($0) && model.isScanned($0) }) / \(model.investigationTabs.count) 완료")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else if let step, step.total > 0 {
                    let devices = (category == .folders || category == .files) && !model.volumes.isEmpty
                    let position = devices ? step.done : min(step.done + 1, step.total)
                    Text("\(step.total.formatted()) / \(step.total.formatted())")
                        .hidden()
                        .overlay(alignment: .leading) {
                            Text("\(position.formatted()) / \(step.total.formatted())")
                                .accessibilityLabel(devices ? "저장 장치 \(step.total)개 중 \(position)개 완료" : "\(step.total)개 중 \(position)번째")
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
                    Text("\(step.visited.formatted())개 확인")
                        .monospacedDigit()
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                }
            }
            ScanBar(fraction: model.scanFraction)
        }
    }

    private var resultsSummary: some View {
        let category = model.category ?? .apps
        let showsBar = category != .usage && category != .kept && category != .overview
        let scoped = model.resultIDs != nil
        let rows = scoped || category == .overview ? model.unsortedVisible : model.inventoryRows(category).filter { $0.lastDate != nil }
        let allBytes = showsBar ? Model.bytes(scoped ? rows : model.all(category)) : 0
        let staleBytes = showsBar ? Model.bytes(rows) : 0
        let headline =
            switch category {
            case .overview: "\(rows.count)개"
            case .usage: sizeText(model.usageHome?.bytes ?? 0)
            case .kept: "\(model.kept.count)개"
            default: sizeText(staleBytes)
            }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(headline)
                    .font(.system(size: 30, weight: .semibold))
                    .monospacedDigit()
                Text(caption(category, rowCount: rows.count))
                    .foregroundStyle(.secondary)
                Spacer()
                if let query = model.fileQuery, scoped {
                    if query.offset > 0 { filePageButton("이전", query: query, direction: -1) }
                    if model.moreFileMatches { filePageButton("다음", query: query, direction: 1) }
                }
                if scoped {
                    Button("전체 목록 보기") { model.showOverview() }
                } else {
                    Text(trailing(category, allBytes: allBytes))
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if showsBar {
                let selectedBytes = Model.bytes(scoped ? rows : model.listed(category), selectedOnly: true)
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

    private func caption(_ category: Category, rowCount: Int) -> String {
        if category == .kept { return "계속 보관하는 항목 · 검토 목록과 합계에서 빠지고 휴지통으로 옮길 수 없습니다" }
        if model.resultIDs != nil, model.fileQuery == nil { return "대화에서 찾은 항목 · \(rowCount)개" }
        if category == .overview { return "조사한 항목 모아보기" }
        if model.resultIDs == nil, !model.isScanned(category) { return "상단 조사 버튼으로 목록을 갱신하세요" }
        switch category {
        case .files:
            if let query = model.fileQuery {
                let scope = query.folder.map(tildePath) ?? "파일 검색"
                let page = query.offset > 0 || model.moreFileMatches ? " · \(query.offset / FolderScan.FileQuery.limit + 1)페이지" : ""
                let kind = query.videosOnly ? "영상 " : ""
                return "\(scope) \(query.name) · \(kind)\(rowCount)개" + page
            }
            return "파일 \(model.inventoryRows(.files).count)개"
        case .leftovers:
            if model.leftoversUnavailable { return "Spotlight의 앱 목록을 쓸 수 없어 판단하지 않았습니다" }
            return "\(model.thresholdDays)일 넘게 바뀌지 않은, 연결된 앱을 찾지 못한 항목 \(model.stale(category).count)개"
        case .usage:
            guard let home = model.usageHome else { return "" }
            guard let date = model.baselineDate(.usage) else { return "홈 폴더 전체 · 다음 날 스캔부터 변화를 보여줍니다" }
            return "홈 폴더 전체 · \(dayText(date)) 스캔 이후 \(changeText(home.change))"
        default:
            let what = category == .apps ? "최근 사용 기록이 없는 앱" : "변경 기록이 없는 폴더"
            var text = "\(model.thresholdDays)일 넘게 \(what) \(model.stale(category).count)개"
            let unknown = model.unknown(category).count
            if unknown > 0 { text += " · 날짜를 알 수 없는 것 \(unknown)개" }
            return text
        }
    }

    private func trailing(_ category: Category, allBytes: Int64) -> String {
        switch category {
        case .apps: "앱 스캔 합계 \(sizeText(allBytes))"
        case .folders: "폴더 스캔 합계 \(sizeText(allBytes))"
        case .usage where model.usageHome?.complete == false: "일부 경로는 집계에서 빠졌습니다"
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
        .accessibilityLabel("조사 진행")
        .accessibilityValue(fraction.map { "\(Int($0 * 100))퍼센트" } ?? "조사 중")
    }
}

/// 불러오는 중임을 알리는 느린 깜박임. 단색의 투명도만 바꾸고, 동작 줄이기가 켜져 있으면 멈춘다.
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
        GeometryReader { area in
            let widths: [CGFloat] = [0.44, 0.33, 0.5, 0.38, 0.28]
            let rows = min(16, max(1, Int(area.size.height / 28)))
            VStack(spacing: 0) {
                ForEach(0..<rows, id: \.self) { index in
                    HStack(spacing: 12) {
                        bar(13)
                        bar(area.size.width * widths[index % widths.count])
                        Spacer(minLength: 4)
                        bar(area.size.width * 0.12)
                        bar(area.size.width * 0.08)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(index.isMultiple(of: 2) ? Color.primary.opacity(0.035) : .clear,
                                in: RoundedRectangle(cornerRadius: 5))
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .modifier(Pulse(active: true))
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("조사 결과를 불러오는 중")
    }

    private func bar(_ width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3).fill(.secondary.opacity(0.36)).frame(width: width, height: 11)
    }
}

private struct ItemTable: View {
    @Bindable var model: Model
    @Binding var preview: URL?

    var body: some View {
        let rows = model.visible
        if rows.isEmpty && model.scanningVisibleList {
            SkeletonRows()
        } else {
            ScrollViewReader { proxy in
                tables(rows)
                    .background {
                        let state = model.headerCheckState(for: rows)
                        SelectionHeader(state: state ?? .none, enabled: state != nil, toggle: model.toggleVisibleChecks)
                            .id(model.category)
                    }
                    .overlay {
                        if rows.count < 8 && model.resultIDs == nil && model.scanningVisibleList {
                            SkeletonRows().padding(.top, 32 + CGFloat(rows.count) * 28)
                        }
                    }
                    .onChange(of: model.focusedID) { _, id in
                        if let id { proxy.scrollTo(id) }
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
                Button("\(ids.count)개 검토에 담기") { model.addRowsToReview(ids) }
            } else if let item = model.items.first(where: { ids.contains($0.id) }) {
                Button("미리 보기") { preview = URL(fileURLWithPath: item.paths[0].path) }
                Button("Finder에서 보기") { reveal(item.paths[0].path) }
                Divider()
                if model.kept[item.keepKey] != nil {
                    Button("보관 해제") { model.unkeep(item.keepKey) }
                } else {
                    Button("계속 보관") { model.keep(item.id) }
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
            if rows.isEmpty && !model.scanningVisibleList {
                Text(emptyText)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var emptyText: String {
        if model.awaitsAccess(model.category ?? .overview) { return "폴더 접근을 선택하면 조사를 시작합니다." }
        if model.resultIDs == nil, !model.isScanned(model.category ?? .overview) {
            return model.category == nil || model.category == .overview
                ? "조사 결과가 여기에 표시됩니다." : "조사 버튼을 눌러 이 탭을 확인하세요."
        }
        switch model.category {
        case .folders: return "기준보다 오래된 폴더를 찾지 못했습니다."
        case .overview, nil: return "조건에 맞는 정리 후보가 없습니다."
        case .files: return model.resultIDs == nil ? "기준 크기 이상의 파일이 없습니다." : "조건에 맞는 파일을 찾지 못했습니다."
        case .leftovers:
            return model.leftoversUnavailable
                ? "Spotlight 색인이 켜져 있어야 판단할 수 있습니다." : "연결된 앱을 찾지 못한 항목이 없습니다."
        default: return "기준에 해당하는 앱을 찾지 못했습니다."
        }
    }

    /// 비교할 기준 스캔이 있으면 그 날짜를 열 제목으로 보여준다.
    private var changeTitle: String {
        model.baselineDate(model.category ?? .apps).map { dayText($0) + " 이후" } ?? "지난 스캔 이후"
    }

    private func overview(_ rows: [Item]) -> some View {
        Table(rows, selection: $model.highlightedRows, sortOrder: $model.sortOrder) {
            TableColumn("") { check($0) }.width(18)
            TableColumn("이름", value: \.name) { item in
                Text(item.name).lineLimit(1).truncationMode(.middle)
            }
            TableColumn("종류") { item in Text(item.category.title) }.width(85)
            TableColumn("크기", value: \.total) { item in Text(sizeText(item.total)).monospacedDigit() }
                .width(86).alignment(.trailing)
        }
    }

    private func apps(_ rows: [Item]) -> some View {
        Table(rows, selection: $model.highlightedRows, sortOrder: $model.sortOrder) {
            TableColumn("") { check($0) }
                .width(18)
            TableColumn("이름", value: \.name) { name($0) }
            TableColumn("최근 사용 기록", value: \.lastSort) { ago($0) }
                .width(110)
            TableColumn("본체", value: \.bundleBytes) { Text(sizeText($0.bundleBytes)).monospacedDigit() }
                .width(76)
                .alignment(.trailing)
            TableColumn("관련 파일", value: \.relatedBytes) { Text(sizeText($0.relatedBytes)).monospacedDigit() }
                .width(76)
                .alignment(.trailing)
            TableColumn(changeTitle, value: \.changeSort) { change($0.change) }
                .width(96)
                .alignment(.trailing)
            TableColumn("합계", value: \.total) { Text(sizeText($0.total)).monospacedDigit().fontWeight(.medium) }
                .width(76)
                .alignment(.trailing)
        }
    }

    private func folders(_ rows: [Item]) -> some View {
        Table(rows, selection: $model.highlightedRows, sortOrder: $model.sortOrder) {
            TableColumn("") { check($0) }
                .width(18)
            TableColumn("이름", value: \.name) { item in
                Text(item.name).lineLimit(1).truncationMode(.middle)
            }
            TableColumn("마지막 변경", value: \.lastSort) { ago($0) }
                .width(110)
            TableColumn("종류") { item in
                Text(item.regenerable ? "다시 받을 수 있음" : "원본일 수 있음")
            }
            .width(120)
            TableColumn(changeTitle, value: \.changeSort) { change($0.change) }
                .width(96)
                .alignment(.trailing)
            TableColumn("크기", value: \.total) { Text(sizeText($0.total)).monospacedDigit().fontWeight(.medium) }
                .width(76)
                .alignment(.trailing)
        }
    }

    private func files(_ rows: [Item]) -> some View {
        Table(rows, selection: $model.highlightedRows, sortOrder: $model.sortOrder) {
            TableColumn("") { check($0) }
                .width(18)
            TableColumn("이름", value: \.name) { name($0) }
            TableColumn("마지막 변경", value: \.lastSort) { ago($0) }
                .width(110)
            TableColumn("종류") { item in
                Text(item.regenerable ? "설치 파일" : FolderScan.FileKind(name: item.id) == .video ? "영상" : "파일")
            }
            .width(70)
            TableColumn(changeTitle, value: \.changeSort) { change($0.change) }
                .width(96)
                .alignment(.trailing)
            TableColumn("크기", value: \.total) { Text(sizeText($0.total)).monospacedDigit().fontWeight(.medium) }
                .width(76)
                .alignment(.trailing)
        }
    }

    private func leftovers(_ rows: [Item]) -> some View {
        Table(rows, selection: $model.highlightedRows, sortOrder: $model.sortOrder) {
            TableColumn("") { check($0) }
                .width(18)
            TableColumn("번들 ID", value: \.name) { item in
                Text(item.name).lineLimit(1).truncationMode(.middle)
            }
            TableColumn("마지막 변경", value: \.lastSort) { ago($0) }
                .width(110)
            TableColumn("위치") { item in Text("\(item.paths.count)곳") }
                .width(50)
                .alignment(.trailing)
            TableColumn("크기", value: \.total) { Text(sizeText($0.total)).monospacedDigit().fontWeight(.medium) }
                .width(76)
                .alignment(.trailing)
        }
    }

    private func check(_ item: Item) -> some View {
        TriStateCheckbox(state: item.selection, label: "\(item.name) 정리 대상") {
            if model.highlightedRows.count > 1, model.highlightedRows.contains(item.id) {
                model.setRowChecks(model.highlightedRows, to: item.selection != .all)
            } else { model.toggle(item.id) }
        }
            .fixedSize()
            .disabled(!model.canSelect(item))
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
            .help(item.category == .apps ? item.usageSource : "안에 든 파일의 최근 변경 기록")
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
                    button.allowsMixedState = true
                    button.target = self
                    button.action = #selector(clicked)
                    button.toolTip = "현재 목록 전체 선택 또는 해제"
                    button.setAccessibilityLabel("현재 목록 전체 선택")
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

/// 일부만 담긴 상태(–)를 보여줘야 해서 SwiftUI Toggle 대신 AppKit 체크박스를 쓴다.
private struct TriStateCheckbox: NSViewRepresentable {
    let state: Item.Selection
    let label: String
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(checkboxWithTitle: "", target: context.coordinator, action: #selector(Coordinator.clicked))
        button.allowsMixedState = true
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.view = self
        button.state = nsState
        button.setAccessibilityLabel(label)
    }

    private var nsState: NSControl.StateValue {
        switch state {
        case .none: .off
        case .partial: .mixed
        case .all: .on
        }
    }

    final class Coordinator: NSObject {
        var view: TriStateCheckbox?

        @objc func clicked(_ sender: NSButton) {
            // 버튼이 스스로 바꾼 상태는 버리고, 모델이 정한 상태를 다시 받는다.
            if let view { sender.state = view.nsState }
            view?.action()
        }
    }
}

/// 고른 항목의 경로별 용량. 여기서 체크한 경로만 휴지통으로 간다.
private struct Detail: View {
    @Bindable var model: Model
    @Binding var preview: URL?

    var body: some View {
        Group {
            if let item = model.focused, let index = model.index(of: item.id) {
                VStack(spacing: 0) {
                    header(item)
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(model.items[index].paths) { entry in
                                PathRow(model: model, item: item, entry: entry, preview: $preview)
                            }
                        }
                        .padding(.bottom, 8)
                    }
                }
            } else {
                Text("항목을 고르면 그 항목의 경로가 여기에 표시됩니다.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: min(170, 64 + CGFloat(model.focused?.paths.count ?? 0) * 29))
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
                Button(findingFilesIn == item.id ? "파일 찾는 중…" : "안의 파일 보기") {
                    findingFilesIn = item.id
                    Task {
                        defer { if findingFilesIn == item.id { findingFilesIn = nil } }
                        _ = await model.findFiles(.init(name: "", folder: item.id), isCurrent: { model.focusedID == item.id })
                    }
                }.disabled(findingFilesIn == item.id)
            }
            if item.category == .apps && !model.isExample {
                Button("사용일 입력…") { reportedDay = .now; choosingDate = true }
                    .popover(isPresented: $choosingDate) {
                        VStack {
                            DatePicker("사용한 날짜", selection: $reportedDay, in: ...Date.now, displayedComponents: .date)
                            Button("저장") {
                                model.reportUse(for: item.id, on: reportedDay)
                                choosingDate = false
                            }
                        }.padding()
                    }
            }
            if model.kept[item.keepKey] != nil {
                Button("보관 해제") { model.unkeep(item.keepKey) }
            } else if !model.isKept(item) {
                Button("계속 보관") { model.keep(item.id) }
                    .help("다음 스캔부터 검토 목록에 올리지 않고, 휴지통으로 옮길 수 없게 합니다.")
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
            let recorded = "Spotlight 기록 · " + dateText(item.spotlightDate, time: .shortened)
            let source = item.usageSource == "Spotlight" ? recorded : recorded + " · " + item.usageSource + " " + changed
            if let activity = item.relatedActivity {
                return (source, "관련 파일 변경 · " + dateText(activity) + " (백그라운드 활동 포함)")
            }
            return (source, "명령줄 실행 등 일부 사용은 macOS 기록에서 빠질 수 있습니다.")
        case .leftovers:
            return ("이 번들 ID의 앱을 찾지 못했습니다 · 마지막 변경 " + changed,
                    "명령줄 도구나 다른 곳에 설치된 앱이 쓰는 것일 수 있습니다. 확실한 것만 직접 고르세요.")
        case .files:
            return ("마지막으로 바뀐 날 · " + changed, "미리 보기로 내용을 확인한 뒤 직접 고르세요.")
        default:
            return ("안에 든 파일이 마지막으로 바뀐 날 · " + changed,
                    item.regenerable ? "다시 내려받거나 만들 수 있는 종류입니다." : "원본일 수 있습니다. 내용을 확인한 뒤 직접 고르세요.")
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
            .disabled(!model.canSelect(item))
            if model.assistantPicks.contains(entry.path) {
                Text("AI가 선택")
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
                    .help("Finder는 한 파일에 연결된 여러 경로를 각각 셉니다. Dustoff의 합계에서는 한 번만 셉니다.")
            }
            Button("미리 보기", systemImage: "eye") { preview = URL(fileURLWithPath: entry.path) }
                .help("미리 보기")
            Button("Finder에서 보기", systemImage: "folder") { reveal(entry.path) }
                .help("Finder에서 보기")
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
                Text("휴지통 이동 검토").font(.headline)
                Spacer()
                Button("\(chosen.count)개 휴지통으로 이동…", action: action)
                    .buttonStyle(.borderedProminent)
                    .disabled(chosen.isEmpty)
            }
            HStack {
                Button("전체 체크") { model.setReviewChecks(Set(rows.map(\.path)), to: true) }.disabled(pending == 0)
                Button("전체 해제") { model.setReviewChecks(Set(rows.map(\.path)), to: false) }.disabled(checked.isEmpty)
                Spacer()
                Text("선택 \(chosen.count)개 · \(sizeText(chosen.reduce(0) { $0 + $1.bytes }))   확인 대기 \(pending)개")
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
                                } else { model.setReviewChecks([entry.path], to: on) }
                                anchor = entry.path
                            })) {
                                Text(tildePath(entry.path)).lineLimit(1).truncationMode(.middle)
                            }
                            .toggleStyle(.checkbox).disabled(covered).help(entry.path)
                            Spacer(minLength: 4)
                            if let note = covered ? "상위 폴더에 포함" : (entry.caution ?? (model.assistantPicks.contains(entry.path) ? "AI가 선택" : nil)) {
                                Text(note).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(sizeText(entry.bytes)).monospacedDigit()
                            Button { model.dismissReviewPath(entry.path) } label: {
                                Label("검토에서 빼기", systemImage: "xmark").labelStyle(.iconOnly)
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
                Button(move.undone ? "되돌리지 못한 경로" : "옮기지 못한 경로 \(move.failed.count)개") { showingFailures = true }
                    .popover(isPresented: $showingFailures) { failures }
            }
            Spacer()
            if !move.moved.isEmpty {
                Button("되돌리기") { model.undoLastMove() }
            }
            Button("닫기", systemImage: "xmark") { model.lastMove = nil }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Surface.secondary, ignoresSafeAreaEdges: [])
        .overlay(alignment: .top) { Divider() }
    }

    private var text: String {
        if move.undone { return "\(move.failed.count)개는 되돌리지 못해 휴지통에 그대로 있습니다." }
        if move.moved.isEmpty { return "휴지통으로 옮긴 것이 없습니다." }
        return "경로 \(move.moved.count)개(\(sizeText(move.bytes)))를 휴지통으로 옮겼습니다. 공간은 휴지통을 비우면 확보됩니다."
    }

    private var failures: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(move.undone ? "되돌리지 못한 경로" : "옮기지 못한 경로").font(.headline)
            List(move.failed, id: \.path) { failure in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tildePath(failure.path)).lineLimit(1).truncationMode(.middle)
                        Text(failure.reason.message).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Finder에서 보기", systemImage: "folder") { reveal(failure.path) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Finder에서 보기")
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
            Text("경로 \(entries.count)개(\(sizeText(entries.reduce(0) { $0 + $1.bytes })))를 휴지통으로 옮길까요?")
                .font(.headline)
            Text(changed ? "그사이 선택이 바뀌어 목록을 새로 불러왔습니다. 다시 확인하세요."
                         : "휴지통에서 되돌릴 수 있습니다. 공간은 휴지통을 비우면 확보됩니다.")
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
                Button("취소", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("휴지통으로 이동") {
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
        let notes = [model.assistantPicks.contains(entry.path) ? "AI가 선택" : nil, entry.caution].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " · ")
    }
}

/// 홈 폴더가 어디에 얼마나 쓰이는지와 지난 스캔 이후의 변화. 정리 대상이 아니라 살펴보는 용도다.
private struct UsageTable: View {
    let model: Model
    @State private var sortOrder = [KeyPathComparator(\UsageRow.bytes, order: .reverse)]
    @State private var selection: UsageRow.ID?

    var body: some View {
        if model.usage.isEmpty && model.scanningVisibleList {
            SkeletonRows()
        } else {
            table
        }
    }

    private var table: some View {
        let home = model.usageHome?.path
        return Table(model.usage.filter { $0.path != home }.sorted(using: sortOrder), selection: $selection, sortOrder: $sortOrder) {
            TableColumn("위치", value: \.path) { row in
                HStack(spacing: 8) {
                    Text(tildePath(row.path)).lineLimit(1).truncationMode(.middle)
                    if !row.complete {
                        Text("일부 읽지 못함").foregroundStyle(.secondary)
                    }
                }
            }
            TableColumn(model.baselineDate(.usage).map { dayText($0) + " 이후" } ?? "지난 스캔 이후", value: \.changeSort) { row in
                Text(changeText(row.change))
                    .monospacedDigit()
                    .foregroundStyle(row.change == .bytes(0) || row.change == .incomparable ? .secondary : .primary)
            }
            .width(110)
            .alignment(.trailing)
            TableColumn("크기", value: \.bytes) { Text(sizeText($0.bytes)).monospacedDigit().fontWeight(.medium) }
                .width(86)
                .alignment(.trailing)
        }
        .contextMenu(forSelectionType: UsageRow.ID.self) { paths in
            if let path = paths.first {
                Button("Finder에서 보기") { reveal(path) }
            }
        } primaryAction: { paths in
            if let path = paths.first { reveal(path) }
        }
        .overlay {
            if model.usage.isEmpty && !model.scanningVisibleList {
                Text(model.awaitsAccess(.usage) ? "폴더 접근을 선택하면 조사를 시작합니다." :
                        (model.isScanned(.usage) ? "홈 폴더를 재지 못했습니다." : "조사 버튼을 눌러 용량을 확인하세요."))
                    .foregroundStyle(.secondary)
            }
        }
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
                    Button("Finder에서 보기", systemImage: "folder") { reveal(key) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Finder에서 보기")
                }
                Button("보관 해제") { model.unkeep(key) }
            }
            .padding(.vertical, 2)
        }
        .overlay {
            if model.kept.isEmpty {
                Text("계속 보관으로 표시한 항목이 없습니다.").foregroundStyle(.secondary)
            }
        }
    }

    private func detail(_ key: String) -> String {
        if key.hasPrefix("app:") { return "앱 · " + key.dropFirst(4) }
        if key.hasPrefix("leftover:") { return "연결된 앱 없는 파일 · " + key.dropFirst(9) }
        return "이 경로 · " + tildePath(key)
    }
}
