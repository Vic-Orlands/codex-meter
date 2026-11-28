import AppKit

@MainActor
protocol DesktopApplicationInstance {
    var isTerminated: Bool { get }
    @discardableResult func terminate() -> Bool
    @discardableResult func forceTerminate() -> Bool
}

extension NSRunningApplication: DesktopApplicationInstance {}

@MainActor
enum DesktopAppController {
    static func stopCodex() async throws -> URL? {
        let identifier = "com.openai.codex"
        let applications = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        // Keep the running bundle's location: Codex can also ship inside ChatGPT.app.
        let url =
            applications.first?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
        try await stop(applications)
        return url
    }

    static func stop(
        _ applications: [DesktopApplicationInstance],
        gracePeriod: Duration = .seconds(15),
        forcePeriod: Duration = .seconds(5)
    ) async throws {
        for application in applications where !application.isTerminated {
            application.terminate()
        }
        if try await waitForExit(applications, timeout: gracePeriod) { return }
        for application in applications where !application.isTerminated {
            application.forceTerminate()
        }
        guard try await waitForExit(applications, timeout: forcePeriod) else {
            throw CodexMeterError.server("Codex did not quit. Close Codex and try again.")
        }
    }

    private static func waitForExit(_ applications: [DesktopApplicationInstance], timeout: Duration) async throws
        -> Bool
    {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while applications.contains(where: { !$0.isTerminated }) {
            guard clock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    @discardableResult
    static func open(_ url: URL?) async throws -> NSRunningApplication? {
        guard let url else { return nil }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = true
        return try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }
}
