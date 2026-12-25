import AgentDeckDomain
import AppKit
import Foundation

public enum AppUpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date, latestVersion: AppVersion)
    case available(AvailableUpdate)
    case downloading(AvailableUpdate, progress: Double?)
    case verifying(AvailableUpdate)
    case installing(AvailableUpdate)
    case failed(message: String, releaseURL: URL?)

    public var isBusy: Bool {
        switch self {
        case .checking, .downloading, .verifying, .installing:
            return true
        case .idle, .upToDate, .available, .failed:
            return false
        }
    }

    public var availableUpdate: AvailableUpdate? {
        switch self {
        case .available(let update),
             .downloading(let update, _),
             .verifying(let update),
             .installing(let update):
            return update
        case .idle, .checking, .upToDate, .failed:
            return nil
        }
    }
}

// MARK: - AppUpdater Coordinator

@MainActor
public final class AppUpdater: ObservableObject {
    public static let defaultRepository = "TsichiChang/agent-deck"
    public static let defaultBundleIdentifier = "org.agentdeck.t3control"
    private static let skippedVersionDefaultsKey = "agentdeck.update.skippedVersion"
    private static let lastCheckedDefaultsKey = "agentdeck.update.lastCheckedAt"

    public let repository: String
    public let currentVersion: AppVersion
    public let currentBuildNumber: String
    public let bundleIdentifier: String
    public let bundleURL: URL
    public let architecture: UpdateArchitecture

    @Published public private(set) var state: AppUpdateState = .idle
    @Published public private(set) var lastCheckedAt: Date?
    @Published public private(set) var skippedVersion: String?

    private let transport: any AppUpdateTransport
    private let installer: any AppUpdateInstaller
    private let defaults: UserDefaults
    private let now: @Sendable () -> Date
    private let currentPIDProvider: @Sendable () -> Int32
    private let onTerminateForInstall: @MainActor () -> Void
    private let openExternalURL: @MainActor (URL) -> Void

    private var autoCheckTask: Task<Void, Never>?
    private var autoCheckEnabled = false
    private var cachedETag: String?
    private var cachedReleaseData: Data?
    private let checkIntervalSeconds: TimeInterval
    private let initialDelaySeconds: TimeInterval

    public var releasesPageURL: URL {
        URL(string: "https://github.com/\(repository)/releases")
            ?? URL(string: "https://github.com/TsichiChang/agent-deck/releases")!
    }

    public var latestReleaseAPIURL: URL? {
        guard repository.split(separator: "/").count == 2 else { return nil }
        return URL(string: "https://api.github.com/repos/\(repository)/releases/latest")
    }

    public var availableUpdate: AvailableUpdate? {
        state.availableUpdate
    }

    public var hasUnignoredUpdate: Bool {
        guard let update = availableUpdate else { return false }
        return skippedVersion != update.version.description
    }

    public var isBusy: Bool {
        state.isBusy
    }

    public init(
        repository: String = AppUpdater.defaultRepository,
        currentVersion: AppVersion,
        currentBuildNumber: String = "1",
        bundleIdentifier: String = AppUpdater.defaultBundleIdentifier,
        bundleURL: URL = Bundle.main.bundleURL,
        architecture: UpdateArchitecture = .current,
        transport: any AppUpdateTransport,
        installer: any AppUpdateInstaller,
        defaults: UserDefaults = .standard,
        checkIntervalSeconds: TimeInterval = 6 * 3600,
        initialDelaySeconds: TimeInterval = 12,
        now: @escaping @Sendable () -> Date = { Date() },
        currentPIDProvider: @escaping @Sendable () -> Int32 = { ProcessInfo.processInfo.processIdentifier },
        onTerminateForInstall: @escaping @MainActor () -> Void = { NSApp.terminate(nil) },
        openExternalURL: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        self.repository = repository
        self.currentVersion = currentVersion
        self.currentBuildNumber = currentBuildNumber
        self.bundleIdentifier = bundleIdentifier
        self.bundleURL = bundleURL
        self.architecture = architecture
        self.transport = transport
        self.installer = installer
        self.defaults = defaults
        self.checkIntervalSeconds = checkIntervalSeconds
        self.initialDelaySeconds = initialDelaySeconds
        self.now = now
        self.currentPIDProvider = currentPIDProvider
        self.onTerminateForInstall = onTerminateForInstall
        self.openExternalURL = openExternalURL
        self.skippedVersion = defaults.string(forKey: Self.skippedVersionDefaultsKey)
        if let ts = defaults.object(forKey: Self.lastCheckedDefaultsKey) as? Double, ts > 0 {
            self.lastCheckedAt = Date(timeIntervalSince1970: ts)
        }
    }

    public static func live(
        bundle: Bundle = .main,
        onTerminateForInstall: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }
    ) -> AppUpdater {
        let info = bundle.infoDictionary ?? [:]
        let rawVersion = (info["CFBundleShortVersionString"] as? String) ?? "0.1.0"
        let version = AppVersion(parsing: rawVersion) ?? AppVersion(major: 0, minor: 1, patch: 0)
        let build = (info["CFBundleVersion"] as? String) ?? "1"
        let bundleID = bundle.bundleIdentifier ?? defaultBundleIdentifier
        let envRepo = ProcessInfo.processInfo.environment["AGENTDECK_UPDATE_REPO"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let plistRepo = (info["AgentDeckGitHubRepository"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let repo = [envRepo, plistRepo].compactMap { $0 }.first(where: { !$0.isEmpty }) ?? defaultRepository

        return AppUpdater(
            repository: repo,
            currentVersion: version,
            currentBuildNumber: build,
            bundleIdentifier: bundleID,
            bundleURL: bundle.bundleURL,
            transport: URLSessionAppUpdateTransport(userAgent: "AgentDeck/\(version.description)"),
            installer: MacOSAppUpdateInstaller(),
            onTerminateForInstall: onTerminateForInstall
        )
    }

    public func setAutomaticChecksEnabled(_ enabled: Bool) {
        guard autoCheckEnabled != enabled || (enabled && autoCheckTask == nil) else { return }
        autoCheckEnabled = enabled
        autoCheckTask?.cancel()
        autoCheckTask = nil
        guard enabled else { return }

        let initialDelay = initialDelaySeconds
        let interval = max(300, checkIntervalSeconds)
        autoCheckTask = Task { @MainActor [weak self] in
            if initialDelay > 0 {
                try? await Task.sleep(for: .seconds(initialDelay))
            }
            while !Task.isCancelled {
                guard let self, self.autoCheckEnabled else { return }
                if !self.isBusy {
                    await self.checkForUpdates(manual: false)
                }
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    public func stop() {
        autoCheckEnabled = false
        autoCheckTask?.cancel()
        autoCheckTask = nil
    }

    public func checkForUpdates(manual: Bool = true) async {
        guard !isBusy else { return }
        guard let apiURL = latestReleaseAPIURL else {
            if manual {
                state = .failed(message: AppUpdateError.invalidRepository(repository).localizedDescription, releaseURL: releasesPageURL)
            }
            return
        }

        if manual {
            state = .checking
        }

        do {
            let response = try await transport.fetch(
                url: apiURL,
                accept: "application/vnd.github+json",
                ifNoneMatch: cachedETag
            )
            let payloadData: Data
            switch response.statusCode {
            case 200:
                payloadData = response.data
                cachedReleaseData = response.data
                cachedETag = response.etag
            case 304:
                guard let cached = cachedReleaseData else {
                    throw AppUpdateError.httpStatus(304)
                }
                payloadData = cached
            case 404:
                throw AppUpdateError.noPublishedRelease
            case 403, 429:
                throw AppUpdateError.rateLimited
            default:
                throw AppUpdateError.httpStatus(response.statusCode)
            }

            let parsed = try GitHubReleaseParser.parseLatestRelease(jsonData: payloadData, architecture: architecture)
            let checkedAt = now()
            recordLastChecked(checkedAt)

            if !parsed.isDraft, parsed.version > currentVersion {
                let expectedSHA = try await resolveExpectedSHA256(for: parsed)
                let update = AvailableUpdate(
                    tagName: parsed.tagName,
                    version: parsed.version,
                    title: parsed.title,
                    notes: parsed.notes,
                    htmlURL: parsed.htmlURL,
                    publishedAt: parsed.publishedAt,
                    archiveAsset: parsed.archiveAsset,
                    expectedSHA256: expectedSHA
                )
                if manual, skippedVersion == update.version.description {
                    clearSkippedVersion()
                }
                state = .available(update)
            } else {
                state = .upToDate(checkedAt: checkedAt, latestVersion: parsed.version)
            }
        } catch {
            if manual {
                state = .failed(message: error.localizedDescription, releaseURL: releasesPageURL)
            }
            // Silent background checks leave prior state untouched when offline/failing.
        }
    }

    public func downloadAndInstallUpdate() async {
        guard case .available(let update) = state else { return }

        switch GitHubReleaseParser.resolveInstallTarget(bundleURL: bundleURL) {
        case .unsupported(let reason):
            state = .failed(message: reason, releaseURL: update.htmlURL)
            return
        case .replace(let targetAppURL):
            guard let archiveAsset = update.archiveAsset else {
                state = .failed(message: AppUpdateError.missingArchiveAsset.localizedDescription, releaseURL: update.htmlURL)
                return
            }
            guard GitHubReleaseParser.isTrustedDownloadHost(archiveAsset.downloadURL) else {
                state = .failed(message: AppUpdateError.untrustedDownloadURL(archiveAsset.downloadURL.absoluteString).localizedDescription, releaseURL: update.htmlURL)
                return
            }
            guard let expectedSHA256 = update.expectedSHA256 else {
                state = .failed(message: AppUpdateError.missingChecksum.localizedDescription, releaseURL: update.htmlURL)
                return
            }

            state = .downloading(update, progress: 0)
            var stagingRootURL: URL?
            do {
                let root = try installer.stagingDirectory()
                stagingRootURL = root
                let archiveURL = root.appendingPathComponent(archiveAsset.name)
                let progressThrottle = DownloadProgressThrottle()
                let statusCode = try await transport.download(url: archiveAsset.downloadURL, to: archiveURL) { [weak self] progress in
                    guard progressThrottle.shouldEmit(progress) else { return }
                    Task { @MainActor [weak self] in
                        guard let self, case .downloading(let current, _) = self.state, current.tagName == update.tagName else { return }
                        self.state = .downloading(current, progress: progress)
                    }
                }
                guard (200...299).contains(statusCode) else {
                    throw AppUpdateError.httpStatus(statusCode)
                }

                state = .verifying(update)
                let actualSHA256 = try await Task.detached(priority: .userInitiated) {
                    try GitHubReleaseParser.sha256Hex(ofFileAt: archiveURL)
                }.value
                guard actualSHA256.lowercased() == expectedSHA256.lowercased() else {
                    throw AppUpdateError.checksumMismatch(expected: expectedSHA256, actual: actualSHA256)
                }

                let staged = try await installer.extractAndValidate(
                    archiveURL: archiveURL,
                    stagingRootURL: root,
                    expectedVersion: update.version,
                    expectedBundleID: bundleIdentifier
                )

                state = .installing(update)
                try installer.scheduleReplacementAndRelaunch(
                    stagedAppURL: staged.appBundleURL,
                    targetAppURL: targetAppURL,
                    stagingRootURL: staged.stagingRootURL,
                    currentPID: currentPIDProvider()
                )
                onTerminateForInstall()
            } catch {
                if let root = stagingRootURL {
                    try? FileManager.default.removeItem(at: root)
                }
                if Task.isCancelled || error is CancellationError {
                    state = .available(update)
                } else {
                    state = .failed(message: error.localizedDescription, releaseURL: update.htmlURL)
                }
            }
        }
    }

    public func skipAvailableVersion() {
        guard let update = availableUpdate else { return }
        skippedVersion = update.version.description
        defaults.set(update.version.description, forKey: Self.skippedVersionDefaultsKey)
    }

    public func openReleasePage() {
        if case .failed(_, let url?) = state {
            openExternalURL(url)
            return
        }
        openExternalURL(availableUpdate?.htmlURL ?? releasesPageURL)
    }

    private func resolveExpectedSHA256(for parsed: ParsedGitHubRelease) async throws -> String? {
        guard let archive = parsed.archiveAsset else { return nil }
        var fileSHA: String?
        if let checksumAsset = parsed.checksumAsset,
           GitHubReleaseParser.isTrustedDownloadHost(checksumAsset.downloadURL) {
            let resp = try await transport.fetch(url: checksumAsset.downloadURL, accept: "text/plain", ifNoneMatch: nil)
            if (200...299).contains(resp.statusCode), let text = String(data: resp.data, encoding: .utf8) {
                let map = GitHubReleaseParser.parseSHA256Sums(text)
                fileSHA = map[archive.name]
            }
        }
        if let fileSHA, let apiSHA = archive.apiSHA256Digest, fileSHA.lowercased() != apiSHA.lowercased() {
            throw AppUpdateError.checksumMismatch(expected: fileSHA, actual: apiSHA)
        }
        return fileSHA ?? archive.apiSHA256Digest
    }

    private func recordLastChecked(_ date: Date) {
        lastCheckedAt = date
        defaults.set(date.timeIntervalSince1970, forKey: Self.lastCheckedDefaultsKey)
    }

    private func clearSkippedVersion() {
        skippedVersion = nil
        defaults.removeObject(forKey: Self.skippedVersionDefaultsKey)
    }
}
