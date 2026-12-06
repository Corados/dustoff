import XCTest
@testable import Dustoff

@MainActor final class AppUsageTests: XCTestCase {
    private func item(date: Date?) -> Item {
        Item(category: .apps, name: "Example", lastDate: date, spotlightDate: date,
             paths: [PathEntry(path: "/example/UsageFixture.app", bytes: 110_000_000)])
    }

    func testReportedUseSurvivesRescanAndOverridesOldSpotlight() async throws {
        let prefs = MemoryDefaults()
        let model = Model(defaults: prefs)
        model.thresholdDays = 30
        let old = Date.now.addingTimeInterval(-240 * 86400)
        let fixture = item(date: old)
        model.items = [fixture]
        XCTAssertEqual(model.stale(.apps).count, 1)
        model.toggle(fixture.id)
        model.reportUse(for: fixture.id)
        XCTAssertEqual(model.items.first?.usageSource, "사용자 확인")
        XCTAssertEqual(model.items.first?.spotlightDate, old)
        XCTAssertTrue(model.stale(.apps).isEmpty)
        XCTAssertEqual(model.selectedBytes, 0)
        var rescanned = fixture
        let reports = try XCTUnwrap(prefs.dictionary(forKey: AppUsage.reportKey) as? [String: Date])
        AppUsage.update(&rescanned, report: reports[fixture.id], running: false)
        XCTAssertTrue(Calendar.current.isDateInToday(try XCTUnwrap(rescanned.lastDate)))
        model.items = [rescanned]
        XCTAssertEqual(Model.bytes(model.stale(.apps)), 0)
    }

    func testUnknownAndRunningAreNeverCountedAsStale() async {
        let model = Model()
        var app = item(date: nil)
        model.items = [app]
        XCTAssertEqual(model.unknown(.apps).count, 1)
        XCTAssertTrue(model.stale(.apps).isEmpty)
        AppUsage.update(&app, report: nil, running: true)
        model.items = [app]
        XCTAssertTrue(model.listed(.apps).isEmpty)
        XCTAssertEqual(app.usageSource, "스캔 시 실행 중")
    }

    func testObservedActivationSurvivesRestartAndSupersedesOlderReport() throws {
        let prefs = MemoryDefaults()
        let model = Model(defaults: prefs)
        let old = Date.now.addingTimeInterval(-240 * 86400)
        var fixture = Item(category: .apps, name: "Fixture", lastDate: old, spotlightDate: old,
                           paths: [PathEntry(path: "/Applications/Fixture.app", bytes: 200_000_000)])
        model.items = [fixture]
        model.toggle(fixture.id)
        model.recordActivation(of: fixture.id)
        XCTAssertTrue(model.selected.isEmpty)
        let dates = try XCTUnwrap(prefs.dictionary(forKey: AppUsage.activationKey) as? [String: Date])
        model.reportUse(for: fixture.id, on: old)
        XCTAssertEqual(model.items.first?.usageSource, "Dustoff가 확인한 활성화")
        AppUsage.update(&fixture, report: old, running: false, activation: dates[fixture.id])
        XCTAssertTrue(Calendar.current.isDateInToday(try XCTUnwrap(fixture.lastDate)))
    }

    func testBackgroundActivitySuppressesCandidatesWithoutChangingUsageDate() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let model = Model(defaults: MemoryDefaults())
        let old = Date.now.addingTimeInterval(-240 * 86400)
        for (id, relative) in [("com.docker.docker", "Library/Containers/com.docker.docker/Data/log/host/docker-desktop.log"),
                               ("org.blenderfoundation.blender", "Library/Application Support/Blender/4.5/config/recent-files.txt")] {
            let file = home.appending(path: relative)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
            for date in [old, nil] {
                var app = item(date: date)
                app.relatedActivity = try XCTUnwrap(AppUsage.activity(identifier: id, home: home))
                model.items = [app]
                XCTAssertTrue(model.listed(.apps).isEmpty)
                XCTAssertFalse(model.canSelect(app))
                XCTAssertEqual(app.lastDate, date)
            }
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
            var app = item(date: old)
            app.relatedActivity = AppUsage.activity(identifier: id, home: home)
            model.items = [app]
            XCTAssertTrue(model.canSelect(app))
        }
    }

    func testLiveAndroidStudioWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["DUSTOFF_LIVE_CHECK"] == "1" else {
            throw XCTSkip("Local read-only integration check")
        }
        let app = URL(filePath: "/Applications/Android Studio.app")
        // 앱의 실제 설정은 읽기만 한다. 스캔이 남기는 기록은 파일을 남기지 않는 저장소에 쓴다.
        let prefs = MemoryDefaults()
        prefs.set(UserDefaults(suiteName: "io.github.dustoff.Dustoff")?.dictionary(forKey: AppUsage.reportKey), forKey: AppUsage.reportKey)
        let model = Model(defaults: prefs)
        await model.scan()
        for url in [URL(filePath: "/Applications/Docker.app"), URL(filePath: "/Applications/Blender.app"),
                    FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications/Blender.app")]
            where FileManager.default.fileExists(atPath: url.path) {
            let scanned = try XCTUnwrap(model.all(.apps).first { $0.id == url.path })
            XCTAssertEqual(scanned.spotlightDate, AppUsage.spotlight(url))
            for days in [30, 90] {
                model.thresholdDays = days
                let cutoff = Date.now.addingTimeInterval(-Double(days) * 86400)
                if [scanned.lastDate, scanned.relatedActivity].compactMap({ $0 }).contains(where: { $0 >= cutoff }) {
                    XCTAssertFalse(model.listed(.apps).contains { $0.id == url.path })
                }
                print("Live \(url.lastPathComponent) threshold=\(days) candidate=\(model.listed(.apps).contains { $0.id == url.path }) activity=\(String(describing: scanned.relatedActivity))")
            }
        }
        let live = try XCTUnwrap(model.items.first { $0.id == app.path })
        let recordedDate = try XCTUnwrap(AppUsage.spotlight(app))
        XCTAssertEqual(live.spotlightDate, recordedDate)
        let reports = prefs.dictionary(forKey: AppUsage.reportKey) as? [String: Date]
        let expectedDate = max(recordedDate, reports?[app.path] ?? .distantPast)
        if !live.protectedApp { XCTAssertEqual(live.lastDate, expectedDate) }
        XCTAssertGreaterThan(live.bundleBytes, 0)
        for days in [30, 90, 180, 365] {
            model.thresholdDays = days
            let cutoff = Date.now.addingTimeInterval(-Double(days) * 86_400)
            let expected = !live.protectedApp && live.total >= model.minimumBytes && expectedDate < cutoff
            XCTAssertEqual(model.listed(.apps).contains { $0.id == app.path }, expected)
        }
        print("Live apps=\(model.items.count) flaggedPaths=\(model.issues.count) AndroidStudio=\(live.usageSource) bytes=\(live.total) spotlight=\(recordedDate)")
    }
}
