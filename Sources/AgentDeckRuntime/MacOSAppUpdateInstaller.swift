import AgentDeckDomain
import Foundation

// MARK: - Installer Port

public protocol AppUpdateInstaller: Sendable {
    func stagingDirectory() throws -> URL
    func extractAndValidate(
        archiveURL: URL,
        stagingRootURL: URL,
        expectedVersion: AppVersion,
        expectedBundleID: String
    ) async throws -> StagedAppUpdate
    func scheduleReplacementAndRelaunch(
        stagedAppURL: URL,
        targetAppURL: URL,
        stagingRootURL: URL,
        currentPID: Int32
    ) throws
}

// MARK: - Live macOS Installer

public struct MacOSAppUpdateInstaller: AppUpdateInstaller, Sendable {
    public let baseUpdatesDirectory: URL

    public init(baseUpdatesDirectory: URL? = nil) {
        if let baseUpdatesDirectory {
            self.baseUpdatesDirectory = baseUpdatesDirectory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseUpdatesDirectory = caches
                .appendingPathComponent("AgentDeck", isDirectory: true)
                .appendingPathComponent("Updates", isDirectory: true)
        }
    }

    public func stagingDirectory() throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: baseUpdatesDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        pruneStaleStagingDirectories(in: baseUpdatesDirectory, fileManager: fm)
        let dir = baseUpdatesDirectory.appendingPathComponent("stage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    public func extractAndValidate(
        archiveURL: URL,
        stagingRootURL: URL,
        expectedVersion: AppVersion,
        expectedBundleID: String
    ) async throws -> StagedAppUpdate {
        let extractDir = stagingRootURL.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let extractResult = try await SubprocessRunner.runAsync(
            executable: "/usr/bin/ditto",
            arguments: ["-x", "-k", archiveURL.path, extractDir.path],
            timeout: 60
        )
        guard extractResult.exitCode == 0 else {
            let detail = extractResult.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AppUpdateError.extractionFailed(detail.isEmpty ? "ditto 退出码 \(extractResult.exitCode)" : detail)
        }

        let appBundleURL = try locateAppBundle(in: extractDir)
        let infoPlistURL = appBundleURL.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else {
            throw AppUpdateError.invalidBundle("缺少或无法读取 Contents/Info.plist")
        }

        let bundleID = plist["CFBundleIdentifier"] as? String ?? ""
        guard bundleID == expectedBundleID else {
            throw AppUpdateError.invalidBundle("应用标识不匹配（期望 \(expectedBundleID)，实际 \(bundleID)）")
        }

        let rawVersion = plist["CFBundleShortVersionString"] as? String ?? ""
        guard let bundleVersion = AppVersion(parsing: rawVersion), bundleVersion == expectedVersion else {
            throw AppUpdateError.invalidBundle("安装包版本与发布版本不一致（期望 \(expectedVersion)，实际 \(rawVersion)）")
        }

        let executableName = plist["CFBundleExecutable"] as? String ?? "AgentDeck"
        let executableURL = appBundleURL.appendingPathComponent("Contents/MacOS/\(executableName)")
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw AppUpdateError.invalidBundle("缺少可执行文件 \(executableName)")
        }

        let verifyResult = try await SubprocessRunner.runAsync(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", appBundleURL.path],
            timeout: 30
        )
        guard verifyResult.exitCode == 0 else {
            let detail = verifyResult.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AppUpdateError.codeSignatureInvalid(detail.isEmpty ? "codesign 退出码 \(verifyResult.exitCode)" : detail)
        }

        let buildNumber = plist["CFBundleVersion"] as? String
        return StagedAppUpdate(
            stagingRootURL: stagingRootURL,
            appBundleURL: appBundleURL,
            version: bundleVersion,
            buildNumber: buildNumber
        )
    }

    public func scheduleReplacementAndRelaunch(
        stagedAppURL: URL,
        targetAppURL: URL,
        stagingRootURL: URL,
        currentPID: Int32
    ) throws {
        let backupURL = stagingRootURL.appendingPathComponent("AgentDeck.previous.app", isDirectory: true)
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c",
            Self.swapHelperScript,
            "_",
            String(currentPID),
            stagedAppURL.path,
            targetAppURL.path,
            backupURL.path,
            stagingRootURL.path,
            "/usr/bin/open"
        ]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        do {
            try helper.run()
        } catch {
            throw AppUpdateError.swapLaunchFailed(error.localizedDescription)
        }
    }

    /// POSIX shell script invoked with positional arguments:
    /// `$1` = PID to wait for, `$2` = staged .app, `$3` = target .app,
    /// `$4` = backup path, `$5` = staging root to clean, `$6` = relaunch command (`/usr/bin/open` or `/usr/bin/true` in tests).
    public static let swapHelperScript: String = #"""
trap '' HUP
pid="$1"
staged="$2"
target="$3"
backup="$4"
staging_root="$5"
open_cmd="$6"

i=0
while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 100 ]; do
  sleep 0.1
  i=$((i + 1))
done
if kill -0 "$pid" 2>/dev/null; then
  exit 1
fi

/usr/bin/xattr -dr com.apple.quarantine "$staged" 2>/dev/null || true

rm -rf "$backup"
if [ -e "$target" ]; then
  if ! /bin/mv "$target" "$backup"; then
    exit 2
  fi
fi

if /bin/mv "$staged" "$target"; then
  rm -rf "$staging_root"
  if [ "$open_cmd" = "/usr/bin/open" ]; then
    /usr/bin/open -n "$target"
  elif [ -n "$open_cmd" ]; then
    "$open_cmd" "$target"
  fi
  exit 0
else
  if [ -e "$backup" ] && [ ! -e "$target" ]; then
    /bin/mv "$backup" "$target" || true
  fi
  if [ "$open_cmd" = "/usr/bin/open" ] && [ -e "$target" ]; then
    /usr/bin/open -n "$target" || true
  fi
  exit 3
fi
"""#

    private func locateAppBundle(in extractDir: URL) throws -> URL {
        let preferred = extractDir.appendingPathComponent("AgentDeck.app", isDirectory: true)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: preferred.path, isDirectory: &isDir), isDir.boolValue {
            return preferred
        }
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: extractDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let appBundles = entries.filter { $0.pathExtension.lowercased() == "app" }
        if appBundles.count == 1 {
            return appBundles[0]
        }
        throw AppUpdateError.invalidBundle("压缩包中未找到唯一的 AgentDeck.app")
    }

    private func pruneStaleStagingDirectories(in directory: URL, fileManager: FileManager) {
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        let entries = (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        for entry in entries where entry.lastPathComponent.hasPrefix("stage-") {
            let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey])
            if let modified = values?.contentModificationDate, modified < cutoff {
                try? fileManager.removeItem(at: entry)
            }
        }
    }
}
