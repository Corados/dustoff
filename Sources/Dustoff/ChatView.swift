import SwiftUI

/// 목록 옆에서 AI와 대화하며 정리하는 자리. AI는 목록을 읽고 체크를 제안할 뿐이고, 옮기는 것은 언제나 사람이 한다.
struct ChatPane: View {
    let chat: Chat
    let model: Model
    @Binding var draft: String
    @AppStorage("DustoffChatModel") private var savedModel: ChatModel?
    @State private var resolved: (model: ChatModel, status: AIProvider.Status)?
    @State private var revision = 0
    @State private var showingModels = false

    private var selection: ChatModel {
        if chat.phase != .idle { return chat.chatModel }
        return savedModel ?? resolved?.model ?? .luna
    }

    private var status: AIProvider.Status {
        guard let resolved, resolved.model == selection else { return .checking }
        return resolved.status
    }

    private var showsIntro: Bool {
        switch chat.phase {
        case .idle: true
        case .failed: chat.messages.isEmpty
        default: false
        }
    }

    private func start() {
        guard showsIntro, status == .ready else { return }
        let first = draft
        let choice = selection
        Task {
            await chat.start(firstMessage: first, chatModel: choice)
            if draft == first, chat.phase == .starting || chat.phase == .ready { draft = "" }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(L("AI와 정리", "Clean Up with AI")).font(.headline)
                Button { showingModels.toggle() } label: {
                    HStack(spacing: 4) {
                        ProviderMark(provider: selection.provider)
                        Text(selection.title)
                        Image(systemName: "chevron.down").font(.caption2)
                    }.font(.callout).fixedSize()
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L("대화 모델, ", "Chat model, ") + selection.title)
                .popover(isPresented: $showingModels) {
                    ChatModelMenu(selected: selection, inConversation: chat.phase == .starting || chat.phase == .ready) { choice in
                        showingModels = false
                        guard choice != selection else { return }
                        chat.reset()
                        savedModel = choice
                    }
                }
                Spacer(minLength: 2)
                if chat.phase == .starting || chat.phase == .ready {
                    Button(L("대화 끝내기", "End Chat")) { chat.reset() }.buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            Divider()
            switch chat.phase {
            case .idle:
                ChatIntro(model: model, selection: selection, status: status, recheck: { revision += 1 }, opening: $draft, failure: nil, start: start)
            case .failed(let reason) where chat.messages.isEmpty:
                ChatIntro(model: model, selection: selection, status: status, recheck: { revision += 1 }, opening: $draft, failure: reason, start: start)
            case .failed(let reason):
                transcript
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text(reason).textSelection(.enabled)
                    Button(L("새 대화 시작", "New Chat")) { chat.reset() }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            case .starting, .ready:
                transcript
                Divider()
                composer
            }
        }
        .background(Surface.secondary)
        .task(id: "\(savedModel?.rawValue ?? "auto")/\(revision)/\(showsIntro)") {
            guard showsIntro else { return }
            // 예시 화면은 설치된 CLI에 로그인 상태를 묻지 않는다.
            if model.isExample {
                resolved = (savedModel ?? .luna, .ready)
                return
            }
            let result = await ChatModel.resolve(savedModel)
            if !Task.isCancelled { resolved = result }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if showsIntro { revision += 1 }
        }
    }

    private var transcript: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(chat.messages) { MessageRow(message: $0) }
                if let status = chat.status {
                    Waiting(text: status)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom)
    }

    private var canSend: Bool {
        chat.phase == .ready && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        chat.send(draft)
        draft = ""
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(chat.phase == .ready ? L("메시지", "Message") : L("연결하는 중…", "Connecting…"), text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .onSubmit(send)
                .disabled(chat.phase != .ready)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Surface.base, in: .rect(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) }
            Button(L("보내기", "Send"), systemImage: "arrow.up", action: send)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .disabled(!canSend)
                .help(L("보내기", "Send"))
        }
        .padding(12)
    }
}

private struct MessageRow: View {
    let message: Chat.Message

    var body: some View {
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch message.role {
        case .person:
            Text(text)
                .textSelection(.enabled)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.primary.opacity(0.08), in: .rect(cornerRadius: 10))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 36)
        case .assistant:
            Text(text)
                .textSelection(.enabled)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .notice:
            // 앱이 한 말. AI에게 보낸 알림도 여기에 같은 글로 남는다.
            Label(text, systemImage: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 답을 기다리는 동안: 지금 무엇을 하는지와, 곧 글이 놓일 자리.
private struct Waiting: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
            // 글은 또렷하게 두고 자리표시만 깜박인다.
            VStack(alignment: .leading, spacing: 8) {
                ForEach([190, 240, 150] as [CGFloat], id: \.self) { width in
                    RoundedRectangle(cornerRadius: 3).fill(.primary.opacity(0.12)).frame(width: width, height: 10)
                }
            }
            .modifier(Pulse(active: true))
        }
        .accessibilityElement()
        .accessibilityLabel(text)
    }
}

/// 대화를 시작하기 전에, AI가 무엇을 할 수 있고 무엇이 이 Mac 밖으로 나가는지 알린다.
private struct ChatIntro: View {
    let model: Model
    let selection: ChatModel
    private var provider: AIProvider { selection.provider }
    let status: AIProvider.Status
    let recheck: () -> Void
    @Binding var opening: String
    let failure: String?
    let start: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("앱 정리 메이드", "Cleaning Maid"))
                        .font(.title3)
                        .fontWeight(.semibold)
                    Text(L("정리하고 싶은 앱이나 파일을 말씀해 주세요.", "Tell me which apps or files you'd like to clean up."))
                        .foregroundStyle(.secondary)
                }
                setup
                if status == .ready {
                    fact(L("대화와 정리", "Chat and cleanup"), L("원하는 항목을 말하면 왼쪽 목록에 모아 보여드립니다. ‘전체 목록 보기’로 돌아갈 수 있습니다. 휴지통 이동은 직접 확인한 뒤 진행합니다.", "Ask for what you're after and it gathers the items in the list on the left. ‘Show Full List’ takes you back. Nothing moves to the Trash until you confirm it."))
                    fact(L(provider.service + "으로 보내는 정보", "What goes to " + provider.service), L("질문과 대화에 필요한 스캔 결과(이름·경로·크기·날짜)를 보냅니다. 홈 경로는 ~로 표시합니다. 선택한 서비스 계정의 사용량에 포함됩니다.", "Your questions and the scan results the chat needs (names, paths, sizes, dates). Your home folder appears as ~. Usage counts toward your account with that service."))
                    if let sample { Text(sample).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.circle")
                        .textSelection(.enabled)
                }
                TextField(L("무엇을 정리하고 싶으세요?", "What would you like to clean up?"), text: $opening, axis: .vertical)
                    .lineLimit(1...4)
                    .onSubmit { if status == .ready { start() } }
                Button(failure == nil ? L("대화 시작", "Start Chat") : L("다시 시도", "Try Again"), action: start)
                    .disabled(status != .ready)
                    .buttonStyle(.borderedProminent)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }

    }

    @ViewBuilder private var setup: some View {
        switch status {
        case .checking:
            Text(L("설치와 로그인 확인 중…", "Checking installation and sign-in…"))
        case .ready:
            Label(L("\(provider.rawValue) 설치 및 로그인 확인됨", "\(provider.rawValue) installed and signed in"), systemImage: "checkmark.circle")
        case .missing, .signedOut, .checkFailed:
            VStack(alignment: .leading, spacing: 8) {
                if status == .missing {
                    Text(L("\(provider.rawValue) 설치", "Install \(provider.rawValue)")).font(.headline)
                    Text(L("Mac에 도구를 한 번 설치하면 됩니다. 설치 후 이 창으로 돌아오세요.", "Install the tool on your Mac once, then come back to this window."))
                    Link(L("공식 설치 안내 열기", "Open the Official Install Guide"), destination: provider.installGuide)
                    if FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/brew") ||
                        FileManager.default.isExecutableFile(atPath: "/usr/local/bin/brew") {
                        Text(L("이 Mac의 Homebrew로 설치", "Install with Homebrew on this Mac")).font(.caption).foregroundStyle(.secondary)
                        commandRow("brew install --cask " + (provider == .codex ? "codex" : "claude-code"))
                    }
                } else if status == .signedOut {
                    Text(L("\(provider.service) 계정 로그인", "Sign In to \(provider.service)")).font(.headline)
                    Text(L("명령을 복사하고 터미널에서 ⌘V와 Return을 누르세요. 브라우저에서 로그인한 뒤 이 창으로 돌아오면 됩니다.", "Copy the command, then press ⌘V and Return in Terminal. Sign in in your browser and come back to this window."))
                    commandRow(provider.loginCommand)
                } else {
                    Text(L("로그인 상태를 확인하지 못했습니다. CLI 버전과 계정을 확인하세요.", "Couldn't check the sign-in status. Check the CLI version and your account."))
                    Link(L("공식 설정 안내", "Official Setup Guide"), destination: provider.installGuide)
                }
                HStack {
                    Button(L("터미널 열기", "Open Terminal")) {
                        if let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                            NSWorkspace.shared.openApplication(at: terminal, configuration: .init())
                        }
                    }
                    Button(L("다시 확인", "Check Again"), action: recheck)
                }
            }
        }
    }

    private func commandRow(_ command: String) -> some View {
        HStack {
            Text(command).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            Button(L("복사", "Copy")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
        }
    }

    /// 지금 목록의 한 줄을 실제로 보내는 모양대로 보여준다.
    private var sample: String? {
        guard let item = ChatTools.lists.lazy.flatMap(model.listed).first, let entry = item.paths.first else { return nil }
        return L("예: \(tildePath(entry.path)) · \(sizeText(entry.bytes)) · \(dateText(item.lastDate))", "Example: \(tildePath(entry.path)) · \(sizeText(entry.bytes)) · \(dateText(item.lastDate))")
    }

    private func fact(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).fontWeight(.medium)
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ProviderMark: View {
    let provider: AIProvider
    // CLI-built apps keep SwiftPM resources in Contents/Resources when distributed.
    private static let resources = Bundle.main.url(forResource: "Dustoff_Dustoff", withExtension: "bundle").flatMap(Bundle.init(url:)) ?? Bundle.module

    var body: some View {
        let name = provider == .claude ? "claude" : "openai"
        if let url = Self.resources.url(forResource: name, withExtension: "svg", subdirectory: "ProviderIcons"),
           let icon = NSImage(contentsOf: url) {
            Image(nsImage: icon)
                .renderingMode(provider == .claude ? .original : .template)
                .resizable().scaledToFit()
                .frame(width: 17, height: 17)
                .accessibilityHidden(true)
        }
    }
}

struct ChatModelMenu: View {
    let selected: ChatModel
    let inConversation: Bool
    let choose: (ChatModel) -> Void
    @State private var hovered: ChatModel?
    @State private var statuses: [AIProvider: AIProvider.Status] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("대화 모델 변경", "Change Chat Model")).font(.headline)
            ForEach(AIProvider.allCases, id: \.self) { provider in
                HStack {
                    Text(provider.service).fontWeight(.semibold)
                    Spacer()
                    Text(statusText(statuses[provider]))
                }
                .font(.caption).foregroundStyle(.secondary)
                .task {
                    let status = await provider.status()
                    if !Task.isCancelled { statuses[provider] = status }
                }
                ForEach(ChatModel.allCases.filter { $0.provider == provider }, id: \.self) { model in
                    Button {
                        choose(model)
                    } label: {
                        HStack(spacing: 9) {
                            ProviderMark(provider: provider)
                            Text(model.title)
                            Spacer()
                            if selected == model { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(hovered == model ? Color.primary.opacity(0.08) : .clear, in: .rect(cornerRadius: 5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { over in hovered = over ? model : (hovered == model ? nil : hovered) }
                    .accessibilityLabel(provider.service + " " + model.title)
                    .accessibilityAddTraits(selected == model ? .isSelected : [])
                }
            }
            if inConversation {
                Divider()
                Text(L("모델을 바꾸면 새 대화를 준비합니다. 체크한 항목은 유지됩니다.", "Changing the model starts a new chat. Checked items stay checked."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14).frame(width: 254)
    }

    private func statusText(_ status: AIProvider.Status?) -> String {
        switch status {
        case .ready: L("연결됨", "Connected")
        case .missing: L("설치 필요", "Not Installed")
        case .signedOut: L("로그인 필요", "Sign-in Needed")
        case .checkFailed: L("연결 확인 필요", "Check Connection")
        case .checking, nil: L("확인 중…", "Checking…")
        }
    }
}
