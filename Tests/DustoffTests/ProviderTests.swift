import Foundation
import NaturalLanguage
import XCTest
@testable import Dustoff

@MainActor final class ProviderTests: XCTestCase {
    func testDefaultChatStartsWithLunaAndUsesTheConnectedProvider() async {
        let both = await ChatModel.resolve(nil) { _ in .ready }
        XCTAssertEqual(both.model, .luna)
        let onlyClaude = await ChatModel.resolve(nil) { $0 == .claude ? .ready : .missing }
        XCTAssertEqual(onlyClaude.model, .sonnet)
        let neither = await ChatModel.resolve(nil) { _ in .signedOut }
        XCTAssertEqual(neither.model, .luna)
        XCTAssertEqual(neither.status, .signedOut)
        let explicit = await ChatModel.resolve(.terra) { $0 == .claude ? .ready : .missing }
        XCTAssertEqual(explicit.model, .terra)
        XCTAssertEqual(explicit.status, .missing)
    }

    func testOnboardingDistinguishesLoginFromBrokenCLI() {
        XCTAssertEqual(AIProvider.claude.loginStatus(code: 1, output: #"{"loggedIn":false}"#), .signedOut)
        XCTAssertEqual(AIProvider.claude.loginStatus(code: 0, output: #"{"loggedIn":true}"#), .ready)
        XCTAssertEqual(AIProvider.claude.loginStatus(code: 1, output: "unknown command"), .checkFailed)
        XCTAssertEqual(AIProvider.codex.loginStatus(code: 1, output: "Not logged in"), .signedOut)
        XCTAssertEqual(AIProvider.codex.loginStatus(code: 0, output: "Logged in using ChatGPT"), .ready)
        XCTAssertEqual(AIProvider.codex.loginStatus(code: 1, output: "Permission denied"), .checkFailed)
    }

    func testFirstRunRechecksAfterInstallAndLoginForBothProviders() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        for provider in AIProvider.allCases {
            let absent = await provider.status(executable: nil)
            XCTAssertEqual(absent, .missing)
            let binary = directory.appending(path: provider.command)
            for signedIn in [false, true] {
                let response = provider == .claude ? "{\"loggedIn\":\(signedIn)}" : (signedIn ? "Logged in using ChatGPT" : "Not logged in")
                try "#!/bin/sh\necho '\(response)'\nexit \(signedIn ? 0 : 1)".write(to: binary, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
                let checked = await provider.status(executable: binary)
                XCTAssertEqual(checked, signedIn ? .ready : .signedOut)
            }
        }
    }

    func testCodexLaunchRequestsTheSelectedModel() throws {
        for model in [ChatModel.luna, .terra] {
            XCTAssertEqual(model.provider, .codex)
            let session = try CodexSession(executable: URL(fileURLWithPath: "/usr/bin/true"), model: model, tools: [], prompt: "") { _ in }
            defer { session.stop() }
            let args = try session.arguments()
            let flag = try XCTUnwrap(args.firstIndex(of: "--model"))
            XCTAssertEqual(args[flag + 1], model.rawValue)
            let host = try XCTUnwrap(args.firstIndex(of: "code_mode_host"))
            XCTAssertEqual(args[host - 1], "--disable")
        }
        XCTAssertEqual(ChatModel.sonnet.provider, .claude)
    }

    func testNativeCodexActionAndIncompleteOutputAreRejected() throws {
        let unexpected = #"{"type":"item.started","item":{"type":"command_execution"}}"#
        XCTAssertThrowsError(try CodexSession.decision(from: .init(code: 0, output: unexpected)))
        XCTAssertThrowsError(try CodexSession.decision(from: .init(code: 0, output: "")))
        XCTAssertThrowsError(try CodexSession.decision(from: .init(code: 1, output: #"{"type":"turn.failed","error":{"message":"No credits"}}"#)))
    }

    func testSelectedModelConversationWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["DUSTOFF_LIVE_CODEX"] == "1" else {
            throw XCTSkip("Opt-in provider check with a synthetic list")
        }
        let codex = await AIProvider.codex.status()
        let claude = await AIProvider.claude.status()
        print("Local CLI checks: Codex=\(codex), Claude=\(claude)")
        let selected = try XCTUnwrap(ChatModel(rawValue: ProcessInfo.processInfo.environment["DUSTOFF_LIVE_MODEL"] ?? ChatModel.luna.rawValue))
        XCTAssertEqual(selected.provider == .claude ? claude : codex, .ready)
        let model = Model(defaults: MemoryDefaults())
        model.isExample = true
        model.items = [Item(category: .apps, name: "Sample Ink", lastDate: Date.now.addingTimeInterval(-200 * 86400),
                            paths: [PathEntry(path: "/Applications/Sample Ink.app", bytes: 200_000_000)])]
        let chat = Chat(model: model)
        defer { chat.reset() }
        func reply() async throws -> String {
            for _ in 0..<900 where chat.isReplying || chat.phase == .starting { try await Task.sleep(for: .milliseconds(200)) }
            XCTAssertFalse(chat.isReplying)
            XCTAssertEqual(chat.phase, .ready)
            let last = try XCTUnwrap(chat.messages.last)
            return try XCTUnwrap(last.role == .assistant ? last.text : nil, last.text)
        }
        await chat.start(firstMessage: "What is the name of the app in my review list? Look it up, without ticking it.", chatModel: selected)
        let first = try await reply()
        print("First actual \(selected.title) reply: " + first)
        XCTAssertEqual(NLLanguageRecognizer.dominantLanguage(for: first), .english)
        XCTAssertTrue(first.contains("Sample Ink"))
        XCTAssertTrue(model.assistantPicks.isEmpty)
        chat.send("방금 말한 앱 본체 하나만 체크해 주세요. 휴지통으로 옮기지는 마세요.")
        let second = try await reply()
        print("Second actual \(selected.title) reply: " + second)
        XCTAssertNotNil(second.range(of: "[가-힣]", options: .regularExpression))
        XCTAssertEqual(model.assistantPicks, ["/Applications/Sample Ink.app"])
        chat.send("What is checked, and who checked it? Use “assistant” or “user” for the person who checked it. Give the path and size.")
        let checked = try await reply()
        print("Selection ownership confirmed: " + checked)
        XCTAssertTrue(checked.localizedCaseInsensitiveContains("assistant"), checked)
        XCTAssertFalse(checked.contains("\\/"), checked)
        XCTAssertTrue(checked.contains("/Applications/Sample Ink.app"), checked)
        XCTAssertNil(model.lastMove)
    }
}
