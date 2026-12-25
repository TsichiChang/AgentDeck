import CryptoKit
import Foundation
import XCTest
@testable import AgentDeckDomain
@testable import AgentDeckRuntime
@testable import AgentDeckUI

private final class StubUpdateTransport: AppUpdateTransport, @unchecked Sendable {
    private let lock = NSLock()
    var fetchHandler: @Sendable (URL, String?, String?) async throws -> AppUpdateHTTPResponse
    var downloadHandler: @Sendable (URL, URL, @Sendable (Double?) -> Void) async throws -> Int
    private(set) var fetchedURLs: [URL] = []

    init(
        fetchHandler: @escaping @Sendable (URL, String?, String?) async throws -> AppUpdateHTTPResponse = { _, _, _ in
            AppUpdateHTTPResponse(statusCode: 404, data: Data())
        },
        downloadHandler: @escaping @Sendable (URL, URL, @Sendable (Double?) -> Void) async throws -> Int = { _, _, _ in 404 }
    ) {
        self.fetchHandler = fetchHandler
        self.downloadHandler = downloadHandler
    }

    func fetch(url: URL, accept: String?, ifNoneMatch: String?) async throws -> AppUpdateHTTPResponse {
        lock.withLock {
            fetchedURLs.append(url)
        }
        return try await fetchHandler(url, accept, ifNoneMatch)
    }

    func download(
        url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws -> Int {
        try await downloadHandler(url, destinationURL, onProgress)
    }
}

private final class StubUpdateInstaller: AppUpdateInstaller, @unchecked Sendable {
    let baseDir: URL
    private let lock = NSLock()
    private(set) var extractedArchives: [URL] = []
    private(set) var scheduledSwaps: [(staged: URL, target: URL, pid: Int32)] = []
    var extractError: Error?

    init(baseDir: URL) {
        self.baseDir = baseDir
    }

    func stagingDirectory() throws -> URL {
        let dir = baseDir.appendingPathComponent("stage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func extractAndValidate(
        archiveURL: URL,
        stagingRootURL: URL,
        expectedVersion: AppVersion,
        expectedBundleID: String
    ) async throws -> StagedAppUpdate {
        let err: Error? = lock.withLock {
            extractedArchives.append(archiveURL)
            return extractError
        }
        if let err { throw err }
        let appURL = stagingRootURL.appendingPathComponent("extracted/AgentDeck.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        return StagedAppUpdate(
            stagingRootURL: stagingRootURL,
            appBundleURL: appURL,
            version: expectedVersion,
            buildNumber: "60"
        )
    }

    func scheduleReplacementAndRelaunch(
        stagedAppURL: URL,
        targetAppURL: URL,
        stagingRootURL: URL,
        currentPID: Int32
    ) throws {
        lock.lock()
        scheduledSwaps.append((staged: stagedAppURL, target: targetAppURL, pid: currentPID))
        lock.unlock()
    }
}

final class AppUpdaterTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDown() {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        super.tearDown()
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-updater-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        let suite = "org.agentdeck.tests.updater.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - SemVer

    func testAppVersionParsingAndOrdering() {
        let v010 = AppVersion(parsing: "0.1.0")
        let v020RC1 = AppVersion(parsing: "v0.2.0-rc.1")
        let v020RC2 = AppVersion(parsing: "v0.2.0-rc.2")
        let v020RC10 = AppVersion(parsing: "v0.2.0-rc.10")
        let v020 = AppVersion(parsing: "v0.2.0+build.60")
        let v100 = AppVersion(parsing: "1.0")

        XCTAssertNotNil(v010)
        XCTAssertNotNil(v020RC1)
        XCTAssertNotNil(v020RC2)
        XCTAssertNotNil(v020RC10)
        XCTAssertNotNil(v020)
        XCTAssertEqual(v100, AppVersion(major: 1, minor: 0, patch: 0))

        XCTAssertLessThan(v010!, v020RC1!)
        XCTAssertLessThan(v020RC1!, v020RC2!)
        XCTAssertLessThan(v020RC2!, v020RC10!)
        XCTAssertLessThan(v020RC10!, v020!)
        XCTAssertLessThan(v020!, v100!)

        XCTAssertNil(AppVersion(parsing: ""))
        XCTAssertNil(AppVersion(parsing: "vNext"))
        XCTAssertNil(AppVersion(parsing: "1.2.3-"))
    }

    // MARK: - Parser & Trust Checks

    func testParseLatestReleaseSelectsArchitectureAndChecksums() throws {
        let json = """
        {
          "tag_name": "v0.2.0",
          "name": "AgentDeck v0.2.0",
          "body": "### What's Changed\\n- Auto updater",
          "html_url": "https://github.com/TsichiChang/agent-deck/releases/tag/v0.2.0",
          "published_at": "2026-12-24T08:00:00Z",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "AgentDeck-v0.2.0-macos-x86_64.zip",
              "browser_download_url": "https://github.com/TsichiChang/agent-deck/releases/download/v0.2.0/AgentDeck-v0.2.0-macos-x86_64.zip",
              "size": 21000000
            },
            {
              "name": "AgentDeck-v0.2.0-macos-arm64.zip",
              "browser_download_url": "https://github.com/TsichiChang/agent-deck/releases/download/v0.2.0/AgentDeck-v0.2.0-macos-arm64.zip",
              "size": 20000000
            },
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://github.com/TsichiChang/agent-deck/releases/download/v0.2.0/SHA256SUMS.txt",
              "size": 128
            }
          ]
        }
        """.data(using: .utf8)!

        let arm64 = try GitHubReleaseParser.parseLatestRelease(jsonData: json, architecture: .arm64)
        XCTAssertEqual(arm64.version, AppVersion(major: 0, minor: 2, patch: 0))
        XCTAssertEqual(arm64.archiveAsset?.name, "AgentDeck-v0.2.0-macos-arm64.zip")
        XCTAssertEqual(arm64.checksumAsset?.name, "SHA256SUMS.txt")
        XCTAssertNotNil(arm64.publishedAt)

        let intel = try GitHubReleaseParser.parseLatestRelease(jsonData: json, architecture: .x86_64)
        XCTAssertEqual(intel.archiveAsset?.name, "AgentDeck-v0.2.0-macos-x86_64.zip")
    }

    func testParseSHA256SumsAndHostValidation() {
        let validHashA = String(repeating: "a", count: 64)
        let validHashB = String(repeating: "F", count: 64)
        let text = """
        # comment line
        \(validHashA)  AgentDeck-v0.2.0-macos-arm64.zip
        \(validHashB) *./dist/AgentDeck-v0.2.0-macos-x86_64.zip
        short-hash  ignored.zip
        """
        let map = GitHubReleaseParser.parseSHA256Sums(text)
        XCTAssertEqual(map["AgentDeck-v0.2.0-macos-arm64.zip"], validHashA)
        XCTAssertEqual(map["AgentDeck-v0.2.0-macos-x86_64.zip"], validHashB.lowercased())
        XCTAssertNil(map["ignored.zip"])

        XCTAssertTrue(GitHubReleaseParser.isTrustedDownloadHost(URL(string: "https://github.com/TsichiChang/agent-deck/releases/download/v0.2.0/a.zip")!))
        XCTAssertTrue(GitHubReleaseParser.isTrustedDownloadHost(URL(string: "https://objects.githubusercontent.com/github-production-release-asset/foo")!))
        XCTAssertTrue(GitHubReleaseParser.isTrustedDownloadHost(URL(string: "https://release-assets.githubusercontent.com/asset")!))
        XCTAssertFalse(GitHubReleaseParser.isTrustedDownloadHost(URL(string: "http://github.com/a.zip")!))
        XCTAssertFalse(GitHubReleaseParser.isTrustedDownloadHost(URL(string: "https://github.com.evil.example/a.zip")!))
        XCTAssertFalse(GitHubReleaseParser.isTrustedDownloadHost(URL(string: "https://evil.example/a.zip")!))
    }

    func testResolveInstallTargetChecksBundleAndAppTranslocation() throws {
        let dir = try makeTempDir()
        let appURL = dir.appendingPathComponent("AgentDeck.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)

        XCTAssertEqual(GitHubReleaseParser.resolveInstallTarget(bundleURL: appURL), .replace(appURL.standardizedFileURL))

        let binaryURL = dir.appendingPathComponent("AgentDeck")
        if case .unsupported = GitHubReleaseParser.resolveInstallTarget(bundleURL: binaryURL) {
            // expected
        } else {
            XCTFail("Expected non-.app bundle path to be unsupported")
        }

        let translocated = URL(fileURLWithPath: "/private/var/folders/xx/T/AppTranslocation/ABC/d/AgentDeck.app")
        if case .unsupported = GitHubReleaseParser.resolveInstallTarget(bundleURL: translocated) {
            // expected
        } else {
            XCTFail("Expected AppTranslocation path to be unsupported")
        }
    }

    // MARK: - Updater Flow

    @MainActor
    func testCheckAndInstallVerifiesSHA256AndSchedulesSwap() async throws {
        let tempDir = try makeTempDir()
        let fakeInstalledApp = tempDir.appendingPathComponent("AgentDeck.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeInstalledApp, withIntermediateDirectories: true)

        let archivePayload = Data("signed-agentdeck-v0.2.0-zip-bytes".utf8)
        let expectedHash = sha256Hex(archivePayload)

        let releaseJSON = """
        {
          "tag_name": "v0.2.0",
          "name": "AgentDeck v0.2.0",
          "body": "Release notes for 0.2.0",
          "html_url": "https://github.com/TsichiChang/agent-deck/releases/tag/v0.2.0",
          "published_at": "2026-12-24T08:00:00Z",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "AgentDeck-v0.2.0-macos-arm64.zip",
              "browser_download_url": "https://github.com/TsichiChang/agent-deck/releases/download/v0.2.0/AgentDeck-v0.2.0-macos-arm64.zip",
              "size": \(archivePayload.count)
            },
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://github.com/TsichiChang/agent-deck/releases/download/v0.2.0/SHA256SUMS.txt",
              "size": 100
            }
          ]
        }
        """.data(using: .utf8)!
        let checksumsData = Data("\(expectedHash)  AgentDeck-v0.2.0-macos-arm64.zip\n".utf8)

        let transport = StubUpdateTransport(
            fetchHandler: { url, _, ifNoneMatch in
                if url.path.hasSuffix("/releases/latest") {
                    if ifNoneMatch == "\"etag-v020\"" {
                        return AppUpdateHTTPResponse(statusCode: 304, data: Data(), etag: "\"etag-v020\"")
                    }
                    return AppUpdateHTTPResponse(statusCode: 200, data: releaseJSON, etag: "\"etag-v020\"")
                }
                if url.lastPathComponent == "SHA256SUMS.txt" {
                    return AppUpdateHTTPResponse(statusCode: 200, data: checksumsData)
                }
                return AppUpdateHTTPResponse(statusCode: 404, data: Data())
            },
            downloadHandler: { _, dest, onProgress in
                onProgress(0.5)
                try archivePayload.write(to: dest)
                onProgress(1.0)
                return 200
            }
        )
        let installer = StubUpdateInstaller(baseDir: tempDir)
        var terminated = false

        let updater = AppUpdater(
            currentVersion: AppVersion(major: 0, minor: 1, patch: 0),
            bundleIdentifier: "org.agentdeck.t3control",
            bundleURL: fakeInstalledApp,
            architecture: .arm64,
            transport: transport,
            installer: installer,
            defaults: makeIsolatedDefaults(),
            currentPIDProvider: { 4242 },
            onTerminateForInstall: { terminated = true },
            openExternalURL: { _ in }
        )

        await updater.checkForUpdates(manual: true)
        guard case .available(let update) = updater.state else {
            return XCTFail("Expected .available, got \(updater.state)")
        }
        XCTAssertEqual(update.version, AppVersion(major: 0, minor: 2, patch: 0))
        XCTAssertEqual(update.expectedSHA256, expectedHash)
        XCTAssertTrue(update.canInstallAutomatically)
        XCTAssertTrue(updater.hasUnignoredUpdate)

        // Skipping suppresses unignored banner; manual check clears skip
        updater.skipAvailableVersion()
        XCTAssertFalse(updater.hasUnignoredUpdate)
        await updater.checkForUpdates(manual: true) // hits 304 ETag cache!
        XCTAssertTrue(updater.hasUnignoredUpdate)

        await updater.downloadAndInstallUpdate()
        guard case .installing(let installingUpdate) = updater.state else {
            return XCTFail("Expected .installing, got \(updater.state)")
        }
        XCTAssertEqual(installingUpdate.tagName, "v0.2.0")
        XCTAssertEqual(installer.extractedArchives.count, 1)
        XCTAssertEqual(installer.scheduledSwaps.count, 1)
        XCTAssertEqual(installer.scheduledSwaps.first?.target, fakeInstalledApp.standardizedFileURL)
        XCTAssertEqual(installer.scheduledSwaps.first?.pid, 4242)
        XCTAssertTrue(terminated)
    }

    @MainActor
    func testDownloadRejectsTamperedArchiveBeforeExtraction() async throws {
        let tempDir = try makeTempDir()
        let fakeInstalledApp = tempDir.appendingPathComponent("AgentDeck.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeInstalledApp, withIntermediateDirectories: true)

        let expectedHash = sha256Hex(Data("original-good-bytes".utf8))
        let tamperedBytes = Data("tampered-bad-bytes".utf8)

        let releaseJSON = """
        {
          "tag_name": "v0.2.0",
          "html_url": "https://github.com/TsichiChang/agent-deck/releases/tag/v0.2.0",
          "assets": [
            {
              "name": "AgentDeck-v0.2.0-macos-arm64.zip",
              "browser_download_url": "https://github.com/TsichiChang/agent-deck/releases/download/v0.2.0/AgentDeck-v0.2.0-macos-arm64.zip",
              "size": 19
            },
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://github.com/TsichiChang/agent-deck/releases/download/v0.2.0/SHA256SUMS.txt",
              "size": 100
            }
          ]
        }
        """.data(using: .utf8)!
        let checksumsData = Data("\(expectedHash)  AgentDeck-v0.2.0-macos-arm64.zip\n".utf8)

        let transport = StubUpdateTransport(
            fetchHandler: { url, _, _ in
                if url.path.hasSuffix("/releases/latest") {
                    return AppUpdateHTTPResponse(statusCode: 200, data: releaseJSON)
                }
                return AppUpdateHTTPResponse(statusCode: 200, data: checksumsData)
            },
            downloadHandler: { _, dest, _ in
                try tamperedBytes.write(to: dest)
                return 200
            }
        )
        let installer = StubUpdateInstaller(baseDir: tempDir)
        var terminated = false

        let updater = AppUpdater(
            currentVersion: AppVersion(major: 0, minor: 1, patch: 0),
            bundleURL: fakeInstalledApp,
            architecture: .arm64,
            transport: transport,
            installer: installer,
            defaults: makeIsolatedDefaults(),
            onTerminateForInstall: { terminated = true },
            openExternalURL: { _ in }
        )

        await updater.checkForUpdates(manual: true)
        await updater.downloadAndInstallUpdate()

        guard case .failed(let message, _) = updater.state else {
            return XCTFail("Expected .failed on SHA-256 mismatch, got \(updater.state)")
        }
        XCTAssertTrue(message.contains("SHA-256"))
        XCTAssertTrue(installer.extractedArchives.isEmpty)
        XCTAssertTrue(installer.scheduledSwaps.isEmpty)
        XCTAssertFalse(terminated)
    }

    @MainActor
    func testSilentBackgroundCheckPreservesAvailableUpdateWhenOffline() async throws {
        let expectedHash = sha256Hex(Data("zip".utf8))
        let releaseJSON = """
        {
          "tag_name": "v0.2.0",
          "html_url": "https://github.com/TsichiChang/agent-deck/releases/tag/v0.2.0",
          "assets": [
            {
              "name": "AgentDeck-v0.2.0-macos-arm64.zip",
              "browser_download_url": "https://github.com/TsichiChang/agent-deck/releases/download/v0.2.0/AgentDeck-v0.2.0-macos-arm64.zip",
              "digest": "sha256:\(expectedHash)"
            }
          ]
        }
        """.data(using: .utf8)!

        let offline = LockedFlag(false)
        let transport = StubUpdateTransport(fetchHandler: { _, _, _ in
            if offline.get() {
                throw URLError(.notConnectedToInternet)
            }
            return AppUpdateHTTPResponse(statusCode: 200, data: releaseJSON)
        })
        let installer = StubUpdateInstaller(baseDir: try makeTempDir())
        let updater = AppUpdater(
            currentVersion: AppVersion(major: 0, minor: 1, patch: 0),
            architecture: .arm64,
            transport: transport,
            installer: installer,
            defaults: makeIsolatedDefaults()
        )

        await updater.checkForUpdates(manual: false)
        guard case .available(let update) = updater.state else {
            return XCTFail("Expected .available via API digest fallback, got \(updater.state)")
        }
        XCTAssertEqual(update.expectedSHA256, expectedHash)

        offline.set(true)
        await updater.checkForUpdates(manual: false)
        XCTAssertEqual(updater.state, .available(update))
    }

    // MARK: - Swap Helper Script (Real Execution in Temp Directory)

    func testSwapHelperScriptWaitsForPIDReplacesAppAndCleansStaging() throws {
        let dir = try makeTempDir()
        let stagingRoot = dir.appendingPathComponent("stage-1", isDirectory: true)
        let stagedApp = stagingRoot.appendingPathComponent("extracted/AgentDeck.app", isDirectory: true)
        let targetApp = dir.appendingPathComponent("AgentDeck.app", isDirectory: true)
        let backupApp = stagingRoot.appendingPathComponent("AgentDeck.previous.app", isDirectory: true)

        try FileManager.default.createDirectory(at: stagedApp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetApp, withIntermediateDirectories: true)
        try Data("v0.2.0".utf8).write(to: stagedApp.appendingPathComponent("VERSION"))
        try Data("v0.1.0".utf8).write(to: targetApp.appendingPathComponent("VERSION"))

        let dummy = Process()
        dummy.executableURL = URL(fileURLWithPath: "/bin/sleep")
        dummy.arguments = ["0.2"]
        try dummy.run()
        let dummyPID = dummy.processIdentifier

        let output = try SubprocessRunner.runSync(
            executable: "/bin/sh",
            arguments: [
                "-c",
                MacOSAppUpdateInstaller.swapHelperScript,
                "_",
                String(dummyPID),
                stagedApp.path,
                targetApp.path,
                backupApp.path,
                stagingRoot.path,
                "/usr/bin/true"
            ],
            timeout: 10
        )
        dummy.waitUntilExit()

        XCTAssertEqual(output.exitCode, 0, "stderr: \(output.stderrString)")
        let installedVersion = try String(contentsOf: targetApp.appendingPathComponent("VERSION"), encoding: .utf8)
        XCTAssertEqual(installedVersion, "v0.2.0")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingRoot.path))
    }

    func testSwapHelperScriptRollsBackTargetIfReplacementFails() throws {
        let dir = try makeTempDir()
        let stagingRoot = dir.appendingPathComponent("stage-rollback", isDirectory: true)
        let missingStagedApp = stagingRoot.appendingPathComponent("extracted/Missing.app", isDirectory: true)
        let targetApp = dir.appendingPathComponent("AgentDeck.app", isDirectory: true)
        let backupApp = stagingRoot.appendingPathComponent("AgentDeck.previous.app", isDirectory: true)

        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetApp, withIntermediateDirectories: true)
        try Data("v0.1.0-intact".utf8).write(to: targetApp.appendingPathComponent("VERSION"))

        let output = try SubprocessRunner.runSync(
            executable: "/bin/sh",
            arguments: [
                "-c",
                MacOSAppUpdateInstaller.swapHelperScript,
                "_",
                "999999",
                missingStagedApp.path,
                targetApp.path,
                backupApp.path,
                stagingRoot.path,
                "/usr/bin/true"
            ],
            timeout: 10
        )

        XCTAssertEqual(output.exitCode, 3)
        let restoredVersion = try String(contentsOf: targetApp.appendingPathComponent("VERSION"), encoding: .utf8)
        XCTAssertEqual(restoredVersion, "v0.1.0-intact")
    }

    // MARK: - Preferences & Search Index

    func testAutoCheckUpdatesPreferenceDefaultsTrueAndPersists() throws {
        let dir = try makeTempDir()
        let prefsURL = dir.appendingPathComponent("preferences.json")
        try Data("{\"projects\":[]}".utf8).write(to: prefsURL)

        let store = PreferenceStore(url: prefsURL)
        let loaded = store.load(defaultProject: nil)
        XCTAssertNil(loaded.warning)
        XCTAssertTrue(loaded.value.autoCheckUpdates)

        let updated = try store.apply(.autoCheckUpdates(false), to: loaded.value)
        XCTAssertFalse(updated.autoCheckUpdates)
        XCTAssertFalse(store.load(defaultProject: nil).value.autoCheckUpdates)
    }

    func testSettingsSearchFindsSoftwareUpdatesEntry() {
        let byChinese = SettingsSearchIndex.search("自动更新")
        XCTAssertTrue(byChinese.contains(where: { $0.id == "software-updates" && $0.pane == .general }))
        let byEnglish = SettingsSearchIndex.search("github release")
        XCTAssertTrue(byEnglish.contains(where: { $0.id == "software-updates" }))
    }

    func testMacOSInstallerExtractsAndValidatesSignedBundleAndRejectsMismatch() async throws {
        let dir = try makeTempDir()
        let appURL = dir.appendingPathComponent("AgentDeck.app", isDirectory: true)
        let macOSDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)

        // Copy /usr/bin/true as a minimal valid Mach-O executable and write Info.plist
        let execURL = macOSDir.appendingPathComponent("AgentDeck")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: execURL)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleIdentifier</key><string>org.agentdeck.t3control</string>
            <key>CFBundleExecutable</key><string>AgentDeck</string>
            <key>CFBundleShortVersionString</key><string>0.2.0</string>
            <key>CFBundleVersion</key><string>60</string>
            <key>CFBundlePackageType</key><string>APPL</string>
        </dict>
        </plist>
        """
        try Data(plist.utf8).write(to: appURL.appendingPathComponent("Contents/Info.plist"))

        let signOut = try SubprocessRunner.runSync(
            executable: "/usr/bin/codesign",
            arguments: ["--force", "--deep", "--sign", "-", appURL.path],
            timeout: 15
        )
        XCTAssertEqual(signOut.exitCode, 0, "codesign failed: \(signOut.stderrString)")

        let zipURL = dir.appendingPathComponent("AgentDeck-v0.2.0-macos-arm64.zip")
        let dittoOut = try SubprocessRunner.runSync(
            executable: "/usr/bin/ditto",
            arguments: ["-c", "-k", "--sequesterRsrc", "--keepParent", appURL.path, zipURL.path],
            timeout: 15
        )
        XCTAssertEqual(dittoOut.exitCode, 0, "ditto zip failed: \(dittoOut.stderrString)")

        let installer = MacOSAppUpdateInstaller(baseUpdatesDirectory: dir.appendingPathComponent("updates", isDirectory: true))
        let stageOK = try installer.stagingDirectory()
        let staged = try await installer.extractAndValidate(
            archiveURL: zipURL,
            stagingRootURL: stageOK,
            expectedVersion: AppVersion(major: 0, minor: 2, patch: 0),
            expectedBundleID: "org.agentdeck.t3control"
        )
        XCTAssertEqual(staged.version, AppVersion(major: 0, minor: 2, patch: 0))
        XCTAssertEqual(staged.buildNumber, "60")

        // Version mismatch must be rejected
        let stageWrongVersion = try installer.stagingDirectory()
        do {
            _ = try await installer.extractAndValidate(
                archiveURL: zipURL,
                stagingRootURL: stageWrongVersion,
                expectedVersion: AppVersion(major: 0, minor: 3, patch: 0),
                expectedBundleID: "org.agentdeck.t3control"
            )
            XCTFail("Expected version mismatch error")
        } catch let error as AppUpdateError {
            if case .invalidBundle = error {
                // expected
            } else {
                XCTFail("Unexpected AppUpdateError: \(error)")
            }
        }

        // Bundle ID mismatch must be rejected
        let stageWrongID = try installer.stagingDirectory()
        do {
            _ = try await installer.extractAndValidate(
                archiveURL: zipURL,
                stagingRootURL: stageWrongID,
                expectedVersion: AppVersion(major: 0, minor: 2, patch: 0),
                expectedBundleID: "com.other.app"
            )
            XCTFail("Expected bundle ID mismatch error")
        } catch let error as AppUpdateError {
            if case .invalidBundle = error {
                // expected
            } else {
                XCTFail("Unexpected AppUpdateError: \(error)")
            }
        }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ initial: Bool) { self.value = initial }
    func get() -> Bool { lock.withLock { value } }
    func set(_ next: Bool) { lock.withLock { value = next } }
}
