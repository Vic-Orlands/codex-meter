import AppKit
import Foundation

@MainActor
final class AccountStore: ObservableObject {
    @Published private(set) var profiles: [AccountProfile] = []
    @Published private(set) var snapshots: [UUID: AccountSnapshot] = [:]
    @Published private(set) var activeID: UUID?
    @Published private(set) var isSwitchingAccount = false
    @Published private(set) var claudeSnapshot: ClaudeSnapshot?
    @Published private(set) var claudeError: String?
    @Published private(set) var cursorSnapshot: CursorSnapshot?
    @Published private(set) var cursorError: String?
    @Published private(set) var accountErrors: [UUID: String] = [:]
    @Published private(set) var isRefreshing = false
    @Published private(set) var isAddingAccount = false
    @Published var alertMessage: String?

    @Published var customCodexPath: String {
        didSet { UserDefaults.standard.set(customCodexPath, forKey: "customCodexPath") }
    }

    private let fileManager: FileManager
    private let appSupport: URL
    private let liveCodexHome: URL
    private let restartsCodexDesktopOnSwitch: Bool
    private var hasStarted = false
    private var refreshInProgress = false
    private var pendingRefreshRequest: RefreshRequest = []
    private var menuBarRefreshTask: Task<Void, Never>?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var appObservers: [NSObjectProtocol] = []
    private var configURL: URL { appSupport.appendingPathComponent("accounts.json") }

    init(
        fileManager: FileManager = .default,
        appSupport: URL? = nil,
        liveCodexHome: URL? = nil,
        restartsCodexDesktopOnSwitch: Bool = true
    ) {
        self.fileManager = fileManager
        self.appSupport =
            appSupport
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(
                "CodexMeter", isDirectory: true)
        self.liveCodexHome =
            liveCodexHome ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        self.restartsCodexDesktopOnSwitch = restartsCodexDesktopOnSwitch
        self.customCodexPath = UserDefaults.standard.string(forKey: "customCodexPath") ?? ""
        load()
    }

    var activeSnapshot: AccountSnapshot? { activeID.flatMap { snapshots[$0] } }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        do {
            try fileManager.createDirectory(
                at: appSupport, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if profiles.isEmpty { try importCurrentAccount() }
            installObservers()
            refreshMenuBarUsage()
            startMenuBarRefreshTimer()
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func refreshAll(includeCursorActivity: Bool = false) {
        enqueueRefresh([.codex, .cursorSummary, .claude, includeCursorActivity ? .cursorActivity : []])
    }

    func refreshExpandedData(showingCursor: Bool, showingClaude: Bool = false) {
        if showingClaude {
            enqueueRefresh(.claude)
        } else if showingCursor {
            enqueueRefresh([.cursorSummary, .cursorActivity])
        } else {
            enqueueRefresh(.codex)
        }
    }

    func refreshMenuBarUsage() {
        enqueueRefresh(activeID == nil ? .claude : [.activeCodexRateLimits, .claude])
    }

    func addAccount() {
        guard !isAddingAccount else { return }
        let id = UUID()
        let home = appSupport.appendingPathComponent("Accounts/\(id.uuidString)", isDirectory: true)
        let name = "Account \(profiles.count + 1)"
        let executable = CodexAppServer.locateExecutable(customPath: customCodexPath)
        isAddingAccount = true

        Task.detached(priority: .userInitiated) {
            do {
                let snapshot = try CodexAppServer.login(codexHome: home, executable: executable) { url in
                    DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                }
                await MainActor.run {
                    let profile = AccountProfile(id: id, name: snapshot.email ?? name, codexHome: home.path)
                    self.profiles.append(profile)
                    self.snapshots[id] = snapshot
                    self.isAddingAccount = false
                    self.save()
                }
            } catch {
                await MainActor.run {
                    self.isAddingAccount = false
                    self.alertMessage = CodexAppServer.userFacingMessage(for: error)
                }
            }
        }
    }

    func switchAccount(to profile: AccountProfile) {
        guard !isSwitchingAccount, profile.id != activeID else { return }
        guard fileManager.fileExists(atPath: profile.homeURL.appendingPathComponent("auth.json").path) else {
            alertMessage = CodexMeterError.missingAuth.localizedDescription
            return
        }
        guard restartsCodexDesktopOnSwitch else {
            do { try activateAccount(profile) } catch { alertMessage = error.localizedDescription }
            return
        }
        isSwitchingAccount = true
        Task {
            defer { isSwitchingAccount = false }
            do {
                let appURL = try await DesktopAppController.stopCodex()
                do {
                    try activateAccount(profile)
                } catch {
                    _ = try? await DesktopAppController.open(appURL)
                    throw error
                }
                do { try await DesktopAppController.open(appURL) } catch {
                    alertMessage =
                        "The account was switched, but Codex could not be reopened: \(error.localizedDescription)"
                }
            } catch { alertMessage = error.localizedDescription }
        }
    }

    private func activateAccount(_ profile: AccountProfile) throws {
        let liveAuth = liveCodexHome.appendingPathComponent("auth.json")
        if let current = activeID.flatMap({ id in profiles.first(where: { $0.id == id }) }),
            fileManager.fileExists(atPath: liveAuth.path)
        {
            try atomicCopy(from: liveAuth, to: current.homeURL.appendingPathComponent("auth.json"))
        }
        let selectedAuth = profile.homeURL.appendingPathComponent("auth.json")
        guard fileManager.fileExists(atPath: selectedAuth.path) else { throw CodexMeterError.missingAuth }
        try fileManager.createDirectory(
            at: liveCodexHome, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try atomicCopy(from: selectedAuth, to: liveAuth)
        activeID = profile.id
        save()
        refreshMenuBarUsage()
    }

    func rename(_ profile: AccountProfile, to name: String) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        save()
    }

    @discardableResult
    func remove(_ profile: AccountProfile) -> Bool {
        guard !isSwitchingAccount else { return false }
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return false }
        let wasActive = profile.id == activeID

        do {
            if wasActive {
                let liveAuth = liveCodexHome.appendingPathComponent("auth.json")
                if fileManager.fileExists(atPath: liveAuth.path) {
                    try fileManager.removeItem(at: liveAuth)
                }
            }

            let accountsDirectory = appSupport.appendingPathComponent("Accounts", isDirectory: true).standardizedFileURL
            let profileHome = profile.homeURL.standardizedFileURL
            if profileHome.deletingLastPathComponent() == accountsDirectory,
                fileManager.fileExists(atPath: profileHome.path)
            {
                try fileManager.removeItem(at: profileHome)
            }

            profiles.remove(at: index)
            snapshots.removeValue(forKey: profile.id)
            accountErrors.removeValue(forKey: profile.id)
            if wasActive { activeID = nil }
            save()
            if wasActive && restartsCodexDesktopOnSwitch { restartCodexDesktop() }
            return true
        } catch {
            alertMessage = "Could not remove account: \(error.localizedDescription)"
            return false
        }
    }

    private func importCurrentAccount() throws {
        let source = liveCodexHome.appendingPathComponent("auth.json")
        guard fileManager.fileExists(atPath: source.path) else { return }
        let id = UUID()
        let home = appSupport.appendingPathComponent("Accounts/\(id.uuidString)", isDirectory: true)
        try fileManager.createDirectory(
            at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try atomicCopy(from: source, to: home.appendingPathComponent("auth.json"))
        profiles = [AccountProfile(id: id, name: "Current account", codexHome: home.path)]
        activeID = id
        save()
    }

    private func atomicCopy(from source: URL, to destination: URL) throws {
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".auth-\(UUID().uuidString).tmp")
        try fileManager.copyItem(at: source, to: temporary)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: destination)
        }
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }

    deinit {
        menuBarRefreshTask?.cancel()
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        appObservers.forEach(NotificationCenter.default.removeObserver)
    }

    private func installObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshMenuBarUsage()
                }
            }
        )

        appObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshMenuBarUsage()
                }
            }
        )
    }

    private func startMenuBarRefreshTimer() {
        menuBarRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                self?.refreshMenuBarUsage()
            }
        }
    }

    private func enqueueRefresh(_ request: RefreshRequest) {
        guard !request.isEmpty else { return }
        pendingRefreshRequest.formUnion(request)
        guard !refreshInProgress else { return }
        let nextRequest = pendingRefreshRequest
        pendingRefreshRequest = []
        runRefresh(nextRequest)
    }

    private func runRefresh(_ request: RefreshRequest) {
        guard !request.isEmpty else { return }

        let refreshesExpandedData =
            request.contains(.codex) || request.contains(.cursorSummary) || request.contains(.claude)
        let refreshesActiveRateLimits = request.contains(.activeCodexRateLimits) && !request.contains(.codex)

        if request.contains(.codex) || refreshesActiveRateLimits {
            syncActiveAuthIfNeeded()
        }

        refreshInProgress = true
        isRefreshing = refreshesExpandedData
        let profilesToRefresh = request.contains(.codex) ? profiles : []
        let activeProfile =
            refreshesActiveRateLimits
            ? activeID.flatMap { id in profiles.first(where: { $0.id == id }) }
            : nil
        let executable = CodexAppServer.locateExecutable(customPath: customCodexPath)
        let includeCursorSummary = request.contains(.cursorSummary)
        let includeCursorActivity = request.contains(.cursorActivity)

        Task.detached(priority: refreshesExpandedData ? .userInitiated : .utility) {
            await withTaskGroup(of: RefreshResult.self) { group in
                if request.contains(.codex) {
                    group.addTask {
                        await withTaskGroup(of: (UUID, Result<AccountSnapshot, Error>).self) { accountGroup in
                            for profile in profilesToRefresh {
                                accountGroup.addTask {
                                    do {
                                        return (
                                            profile.id,
                                            .success(
                                                try CodexAppServer.snapshot(
                                                    codexHome: profile.homeURL, executable: executable))
                                        )
                                    } catch {
                                        return (profile.id, .failure(error))
                                    }
                                }
                            }
                            var results: [UUID: Result<AccountSnapshot, Error>] = [:]
                            for await (id, result) in accountGroup { results[id] = result }
                            return .accounts(results)
                        }
                    }
                }

                if let activeProfile {
                    group.addTask {
                        do {
                            return .activeRateLimits(
                                activeProfile.id,
                                .success(
                                    try CodexAppServer.rateLimits(
                                        codexHome: activeProfile.homeURL, executable: executable))
                            )
                        } catch {
                            return .activeRateLimits(activeProfile.id, .failure(error))
                        }
                    }
                }

                if includeCursorSummary {
                    group.addTask {
                        do {
                            return .cursor(
                                .success(try await CursorUsageClient.snapshot(includeActivity: includeCursorActivity)),
                                includeActivity: includeCursorActivity)
                        } catch {
                            return .cursor(.failure(error), includeActivity: includeCursorActivity)
                        }
                    }
                }

                if request.contains(.claude) {
                    group.addTask {
                        do { return .claude(.success(try ClaudeUsageClient.snapshot())) } catch {
                            return .claude(.failure(error))
                        }
                    }
                }

                for await result in group {
                    switch result {
                    case .claude(let result):
                        await MainActor.run {
                            switch result {
                            case .success(let snapshot):
                                self.claudeSnapshot = snapshot
                                self.claudeError = nil
                            case .failure(let error):
                                self.claudeSnapshot = nil
                                self.claudeError = error.localizedDescription
                            }
                        }
                    case .accounts(let results):
                        await MainActor.run {
                            for (id, result) in results {
                                switch result {
                                case .success(let snapshot):
                                    self.snapshots[id] = snapshot
                                    self.accountErrors[id] = nil
                                case .failure(let error):
                                    self.accountErrors[id] = CodexAppServer.userFacingMessage(for: error)
                                }
                            }
                            let allFailed =
                                !results.isEmpty
                                && results.values.allSatisfy { if case .failure = $0 { true } else { false } }
                            if allFailed, self.snapshots.isEmpty,
                                let first = results.values.first, case .failure(let error) = first
                            {
                                self.alertMessage = CodexAppServer.userFacingMessage(for: error)
                            }
                        }
                    case .activeRateLimits(let id, let result):
                        await MainActor.run {
                            switch result {
                            case .success(let response):
                                var snapshot = self.snapshots[id] ?? AccountSnapshot()
                                snapshot.apply(rateLimits: response)
                                self.snapshots[id] = snapshot
                                self.accountErrors[id] = nil
                            case .failure(let error):
                                self.accountErrors[id] = CodexAppServer.userFacingMessage(for: error)
                            }
                        }
                    case .cursor(let result, let includeActivity):
                        switch result {
                        case .success(let snapshot):
                            await MainActor.run {
                                var updated = snapshot
                                if !includeActivity, let existing = self.cursorSnapshot {
                                    updated.dailyUsage = existing.dailyUsage
                                    updated.totalTokens = existing.totalTokens
                                }
                                self.cursorSnapshot = updated
                                self.cursorError = nil
                            }
                        case .failure(let error):
                            await MainActor.run { self.cursorError = error.localizedDescription }
                        }
                    }
                }

                await MainActor.run {
                    self.refreshInProgress = false
                    self.isRefreshing = false
                    if !self.pendingRefreshRequest.isEmpty {
                        let nextRequest = self.pendingRefreshRequest
                        self.pendingRefreshRequest = []
                        self.runRefresh(nextRequest)
                    }
                }
            }
        }
    }

    private func syncActiveAuthIfNeeded() {
        guard let active = activeID.flatMap({ id in profiles.first(where: { $0.id == id }) }) else { return }
        let liveAuth = liveCodexHome.appendingPathComponent("auth.json")
        let destination = active.homeURL.appendingPathComponent("auth.json")
        guard fileManager.fileExists(atPath: liveAuth.path) else { return }
        guard authNeedsSync(from: liveAuth, to: destination) else { return }
        try? atomicCopy(from: liveAuth, to: destination)
    }

    private func authNeedsSync(from source: URL, to destination: URL) -> Bool {
        guard fileManager.fileExists(atPath: destination.path) else { return true }
        guard let sourceAttributes = try? fileManager.attributesOfItem(atPath: source.path),
            let destinationAttributes = try? fileManager.attributesOfItem(atPath: destination.path)
        else {
            return true
        }
        let sourceSize = sourceAttributes[.size] as? NSNumber
        let destinationSize = destinationAttributes[.size] as? NSNumber
        if sourceSize != destinationSize {
            return true
        }
        let sourceModified = sourceAttributes[.modificationDate] as? Date
        let destinationModified = destinationAttributes[.modificationDate] as? Date
        return sourceModified != destinationModified
    }

    private func restartCodexDesktop() {
        Task {
            do {
                let url = try await DesktopAppController.stopCodex()
                try await DesktopAppController.open(url)
            } catch { alertMessage = error.localizedDescription }
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: configURL),
            let config = try? JSONDecoder().decode(AccountConfig.self, from: data)
        else { return }
        profiles = config.profiles
        activeID = config.activeID
    }

    private func save() {
        do {
            try fileManager.createDirectory(
                at: appSupport, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(AccountConfig(profiles: profiles, activeID: activeID))
            try data.write(to: configURL, options: .atomic)
        } catch {
            alertMessage = error.localizedDescription
        }
    }
}

private struct AccountConfig: Codable {
    let profiles: [AccountProfile]
    let activeID: UUID?
}

private enum RefreshResult {
    case accounts([UUID: Result<AccountSnapshot, Error>])
    case activeRateLimits(UUID, Result<RateLimitsResponse, Error>)
    case claude(Result<ClaudeSnapshot, Error>)
    case cursor(Result<CursorSnapshot, Error>, includeActivity: Bool)
}

private struct RefreshRequest: OptionSet {
    let rawValue: Int

    static let claude = RefreshRequest(rawValue: 1 << 4)
    static let codex = RefreshRequest(rawValue: 1 << 0)
    static let cursorSummary = RefreshRequest(rawValue: 1 << 1)
    static let cursorActivity = RefreshRequest(rawValue: 1 << 2)
    static let activeCodexRateLimits = RefreshRequest(rawValue: 1 << 3)
}
