import Foundation

enum ChatModel: String, CaseIterable {
    case sonnet = "sonnet"
    case luna = "gpt-6-luna"
    case terra = "gpt-6.1-terra"

    var provider: AIProvider { self == .sonnet ? .claude : .codex }

    static func resolve(_ preference: ChatModel?, status: (AIProvider) async -> AIProvider.Status = { await $0.status() }) async -> (model: ChatModel, status: AIProvider.Status) {
        let choice = preference ?? .luna
        let availability = await status(choice.provider)
        if preference == nil, availability != .ready, await status(.claude) == .ready {
            return (.sonnet, .ready)
        }
        return (choice, availability)
    }

    var title: String {
        switch self {
        case .sonnet: "Claude Sonnet"
        case .luna: "GPT-6 Luna"
        case .terra: "GPT-6.1 Terra"
        }
    }
}

enum AIProvider: String, CaseIterable {
    case claude = "Claude Code"
    case codex = "Codex"

    var service: String { self == .claude ? "Anthropic" : "OpenAI" }
    var command: String { self == .claude ? "claude" : "codex" }
    var loginCommand: String { self == .claude ? "claude auth login" : "codex login" }
    var installGuide: URL {
        URL(string: self == .claude ? "https://code.claude.com/docs/en/quickstart" : "https://developers.openai.com/codex/cli/")!
    }

    var executable: URL? {
        let home = NSHomeDirectory()
        var directories = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.volta/bin",
                           home + "/.npm-global/bin", home + "/.bun/bin"]
        directories += (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        let node = home + "/.nvm/versions/node"
        directories += ((try? FileManager.default.contentsOfDirectory(atPath: node)) ?? []).sorted {
            $0.localizedStandardCompare($1) == .orderedDescending
        }.map { node + "/" + $0 + "/bin" }
        if self == .claude { directories.append(home + "/.claude/local") }
        return ClaudeSession.locate(in: directories.map { $0 + "/" + command })
    }

    enum Status: Equatable { case checking, missing, signedOut, ready, checkFailed }

    func status() async -> Status { await status(executable: executable) }

    func status(executable: URL?) async -> Status {
        guard let executable else { return .missing }
        do {
            let result = try await LocalCLI.run(executable, arguments: self == .claude ? ["auth", "status", "--json"] : ["login", "status"], timeout: 10)
            return loginStatus(code: result.code, output: result.output)
        } catch { return .checkFailed }
    }

    func loginStatus(code: Int32, output: String) -> Status {
        if self == .claude {
            guard let json = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
                  let loggedIn = json["loggedIn"] as? Bool else { return .checkFailed }
            return loggedIn ? (code == 0 ? .ready : .checkFailed) : .signedOut
        }
        if code == 0 { return .ready }
        return output.localizedCaseInsensitiveContains("not logged in") ? .signedOut : .checkFailed
    }
}

enum LocalCLI {
    struct Result { let code: Int32; let output: String }

    /// Input stays off argv. Unlink the private stdin file before starting the child.
    static func run(_ executable: URL, arguments: [String], directory: URL = FileManager.default.temporaryDirectory,
                    input: Data? = nil, timeout: TimeInterval = 120) async throws -> Result {
        let process = Process()
        let task = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            process.executableURL = executable
            process.arguments = arguments
            process.currentDirectoryURL = directory
            process.environment = ["HOME": NSHomeDirectory(), "USER": NSUserName(), "TMPDIR": NSTemporaryDirectory(),
                                   "PATH": executable.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
                                   "NO_COLOR": "1"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            var handle: FileHandle?
            defer { try? handle?.close() }
            if let input {
                let file = directory.appending(path: UUID().uuidString)
                try input.write(to: file, options: .withoutOverwriting)
                defer { try? FileManager.default.removeItem(at: file) }
                handle = try FileHandle(forReadingFrom: file)
                process.standardInput = handle
            }
            try process.run()
            if Task.isCancelled, process.isRunning { process.terminate() }
            let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
            defer { timer.cancel() }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try Task.checkCancellation()
            return Result(code: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: {
            task.cancel()
            if process.isRunning { process.terminate() }
        }
    }
}
