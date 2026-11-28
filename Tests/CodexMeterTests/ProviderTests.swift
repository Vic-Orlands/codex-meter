import AppKit
import XCTest

@testable import CodexMeter

final class ProviderTests: XCTestCase {
    func testClaudeReadsNewestSampleWithoutMixingOrganizations() throws {
        let snapshot = try ClaudeUsageClient.decode(
            Data(
                #"{"version":2,"samples":[{"t":2000,"org":"new","u":{"fh":12.5,"sd":36,"sn":20}},{"t":1000,"org":"old","u":{"fh":99,"so":80}}]}"#
                    .utf8))
        XCTAssertEqual(snapshot.fiveHourPercent, 12.5)
        XCTAssertEqual(snapshot.weeklyPercent, 36)
        XCTAssertEqual(snapshot.sonnetPercent, 20)
        XCTAssertNil(snapshot.opusPercent)
        XCTAssertEqual(snapshot.recordedAt, Date(timeIntervalSince1970: 2))
    }

    func testClaudeReadsLegacyHistoryAndPreservesUnavailableLimits() throws {
        let snapshot = try ClaudeUsageClient.decode(
            Data(#"{"version":1,"samples":[{"t":1000,"fh":0,"sd":null}]}"#.utf8))
        XCTAssertEqual(snapshot.fiveHourPercent, 0)
        XCTAssertNil(snapshot.weeklyPercent)
    }

    func testClaudeRejectsMissingEmptyAndUnsupportedHistory() {
        XCTAssertThrowsError(
            try ClaudeUsageClient.snapshot(historyURL: URL(fileURLWithPath: "/nonexistent/claude-history.json")))
        for json in [
            #"{"version":2,"samples":[]}"#, #"{"version":3,"samples":[]}"#, "invalid",
            #"{"version":2,"samples":[{"t":1000,"u":{}}]}"#,
        ] {
            XCTAssertThrowsError(try ClaudeUsageClient.decode(Data(json.utf8)))
        }
    }

    func testClaudeDoesNotDisplayInvalidPercentages() throws {
        let snapshot = try ClaudeUsageClient.decode(
            Data(#"{"version":2,"samples":[{"t":1000,"u":{"fh":-2,"sd":101}}]}"#.utf8))
        XCTAssertNil(snapshot.fiveHourPercent)
        XCTAssertNil(snapshot.weeklyPercent)
    }

    func testLiveClaudeUsageWhenEnabled() throws {
        guard ProcessInfo.processInfo.environment["CLAUDE_METER_LIVE_TEST"] == "1" else {
            throw XCTSkip("Set CLAUDE_METER_LIVE_TEST=1 to read Claude desktop’s local usage history.")
        }
        let snapshot = try ClaudeUsageClient.snapshot()
        XCTAssertNotNil(snapshot.fiveHourPercent)
        XCTAssertNotNil(snapshot.weeklyPercent)
        XCTAssertLessThanOrEqual(snapshot.recordedAt, Date())
    }

    func testClaudeReadsHistoryFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"version":2,"samples":[{"t":1795861726912,"u":{"fh":0,"sd":0}}]}"#.utf8).write(to: url)
        let snapshot = try ClaudeUsageClient.snapshot(historyURL: url)
        XCTAssertEqual(snapshot.fiveHourPercent, 0)
        XCTAssertEqual(snapshot.weeklyPercent, 0)
    }

    @MainActor
    func testRestartOfRealApplicationThatRefusesGracefulQuit() async throws {
        guard ProcessInfo.processInfo.environment["CODEX_METER_DESKTOP_TEST"] == "1" else {
            throw XCTSkip("Set CODEX_METER_DESKTOP_TEST=1 to launch a temporary restart fixture in a desktop session.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("refuse-quit.applescript")
        let bundle = root.appendingPathComponent("Meter Restart Fixture.app")
        try "on quit\nreturn\nend quit\n".write(to: script, atomically: true, encoding: .utf8)
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
        compiler.arguments = ["-s", "-o", bundle.path, script.path]
        try compiler.run()
        compiler.waitUntilExit()
        XCTAssertEqual(compiler.terminationStatus, 0)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        let app = try await NSWorkspace.shared.openApplication(at: bundle, configuration: config)
        defer { app.forceTerminate() }
        let firstPID = app.processIdentifier
        try await DesktopAppController.stop([app], gracePeriod: .milliseconds(200), forcePeriod: .seconds(5))
        XCTAssertTrue(app.isTerminated)
        let reopened = try await DesktopAppController.open(bundle)
        defer { reopened?.forceTerminate() }
        XCTAssertNotNil(reopened)
        XCTAssertEqual(reopened?.isTerminated, false)
        XCTAssertNotEqual(reopened?.processIdentifier, firstPID)
    }

    @MainActor
    func testGracefulExitDoesNotForceQuit() async throws {
        let app = FakeApplication(exitsGracefully: true, exitsWhenForced: true)
        try await DesktopAppController.stop([app], gracePeriod: .zero, forcePeriod: .zero)
        XCTAssertTrue(app.isTerminated)
        XCTAssertEqual(app.terminateCalls, 1)
        XCTAssertEqual(app.forceCalls, 0)
    }

    @MainActor
    func testStuckAppIsForcedBeforeRestart() async throws {
        let app = FakeApplication(exitsGracefully: false, exitsWhenForced: true)
        try await DesktopAppController.stop([app], gracePeriod: .zero, forcePeriod: .zero)
        XCTAssertTrue(app.isTerminated)
        XCTAssertEqual(app.forceCalls, 1)
    }

    @MainActor
    func testFailureToStopThrowsInsteadOfReopeningOldProcess() async {
        let app = FakeApplication(exitsGracefully: false, exitsWhenForced: false)
        do {
            try await DesktopAppController.stop([app], gracePeriod: .zero, forcePeriod: .zero)
            XCTFail("A running old process must prevent account switching")
        } catch {
            XCTAssertFalse(app.isTerminated)
        }
    }

    @MainActor
    func testAlreadyExitedApplicationIsNotTerminatedAgain() async throws {
        let app = FakeApplication(exitsGracefully: true, exitsWhenForced: true)
        app.isTerminated = true
        try await DesktopAppController.stop([app], gracePeriod: .zero, forcePeriod: .zero)
        XCTAssertEqual(app.terminateCalls, 0)
        XCTAssertEqual(app.forceCalls, 0)
    }
}

@MainActor
private final class FakeApplication: DesktopApplicationInstance {
    var isTerminated = false
    var terminateCalls = 0
    var forceCalls = 0
    let exitsGracefully: Bool
    let exitsWhenForced: Bool

    init(exitsGracefully: Bool, exitsWhenForced: Bool) {
        self.exitsGracefully = exitsGracefully
        self.exitsWhenForced = exitsWhenForced
    }

    func terminate() -> Bool {
        terminateCalls += 1
        isTerminated = exitsGracefully
        return exitsGracefully
    }

    func forceTerminate() -> Bool {
        forceCalls += 1
        isTerminated = exitsWhenForced
        return exitsWhenForced
    }
}
