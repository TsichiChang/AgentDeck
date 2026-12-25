import AppKit
import CryptoKit
import Foundation

// MARK: - Semantic Version

/// SemVer 2.0.0 version value used to compare current bundle version against GitHub Releases tags.
public struct AppVersion: Equatable, Hashable, Comparable, CustomStringConvertible, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [String]

    public init(major: Int, minor: Int, patch: Int, prerelease: [String] = []) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
        self.prerelease = prerelease
    }

    public init?(parsing raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }
        // Strip optional build metadata (+...)
        let withoutBuild = trimmed.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
        let dashParts = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let coreParts = dashParts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(coreParts.count),
              let major = Int(coreParts[0]), major >= 0,
              let minor = Int(coreParts[1]), minor >= 0 else {
            return nil
        }
        let patch: Int
        if coreParts.count == 3 {
            guard let parsedPatch = Int(coreParts[2]), parsedPatch >= 0 else { return nil }
            patch = parsedPatch
        } else {
            patch = 0
        }
        var prerelease: [String] = []
        if dashParts.count == 2 {
            let rawPre = String(dashParts[1])
            guard !rawPre.isEmpty else { return nil }
            let segments = rawPre.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard !segments.contains(where: \.isEmpty) else { return nil }
            prerelease = segments
        }
        self.init(major: major, minor: minor, patch: patch, prerelease: prerelease)
    }

    public var isPrerelease: Bool { !prerelease.isEmpty }

    public var description: String {
        let base = "\(major).\(minor).\(patch)"
        return prerelease.isEmpty ? base : "\(base)-\(prerelease.joined(separator: "."))"
    }

    public var tagName: String { "v\(description)" }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty { return false }
        // Per SemVer 2.0.0: a prerelease version has lower precedence than a normal release.
        if lhs.prerelease.isEmpty { return false }
        if rhs.prerelease.isEmpty { return true }

        let count = min(lhs.prerelease.count, rhs.prerelease.count)
        for idx in 0..<count {
            let l = lhs.prerelease[idx]
            let r = rhs.prerelease[idx]
            if l == r { continue }
            let lNum = Int(l)
            let rNum = Int(r)
            switch (lNum, rNum) {
            case let (a?, b?): return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return l < r
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }
}

// MARK: - Release Domain Models

public enum UpdateArchitecture: String, Equatable, Sendable {
    case arm64
    case x86_64

    public static var current: UpdateArchitecture {
        #if arch(arm64)
        return .arm64
        #else
        return .x86_64
        #endif
    }
}

public struct GitHubReleaseAsset: Equatable, Sendable {
    public let name: String
    public let downloadURL: URL
    public let size: Int64
    public let contentType: String?
    public let apiSHA256Digest: String?

    public init(
        name: String,
        downloadURL: URL,
        size: Int64,
        contentType: String? = nil,
        apiSHA256Digest: String? = nil
    ) {
        self.name = name
        self.downloadURL = downloadURL
        self.size = size
        self.contentType = contentType
        self.apiSHA256Digest = apiSHA256Digest
    }
}

public struct ParsedGitHubRelease: Equatable, Sendable {
    public let tagName: String
    public let version: AppVersion
    public let title: String
    public let notes: String
    public let htmlURL: URL
    public let publishedAt: Date?
    public let isDraft: Bool
    public let isPrerelease: Bool
    public let archiveAsset: GitHubReleaseAsset?
    public let checksumAsset: GitHubReleaseAsset?

    public init(
        tagName: String,
        version: AppVersion,
        title: String,
        notes: String,
        htmlURL: URL,
        publishedAt: Date?,
        isDraft: Bool,
        isPrerelease: Bool,
        archiveAsset: GitHubReleaseAsset?,
        checksumAsset: GitHubReleaseAsset?
    ) {
        self.tagName = tagName
        self.version = version
        self.title = title
        self.notes = notes
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.isDraft = isDraft
        self.isPrerelease = isPrerelease
        self.archiveAsset = archiveAsset
        self.checksumAsset = checksumAsset
    }
}

public struct AvailableUpdate: Equatable, Sendable {
    public let tagName: String
    public let version: AppVersion
    public let title: String
    public let notes: String
    public let htmlURL: URL
    public let publishedAt: Date?
    public let archiveAsset: GitHubReleaseAsset?
    public let expectedSHA256: String?

    public var canInstallAutomatically: Bool {
        guard let archiveAsset, expectedSHA256 != nil else { return false }
        return GitHubReleaseParser.isTrustedDownloadHost(archiveAsset.downloadURL)
    }

    public var formattedSize: String? {
        guard let bytes = archiveAsset?.size, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    public init(
        tagName: String,
        version: AppVersion,
        title: String,
        notes: String,
        htmlURL: URL,
        publishedAt: Date?,
        archiveAsset: GitHubReleaseAsset?,
        expectedSHA256: String?
    ) {
        self.tagName = tagName
        self.version = version
        self.title = title
        self.notes = notes
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.archiveAsset = archiveAsset
        self.expectedSHA256 = expectedSHA256
    }
}

public enum InstallTargetResolution: Equatable, Sendable {
    case replace(URL)
    case unsupported(reason: String)
}

public struct StagedAppUpdate: Equatable, Sendable {
    public let stagingRootURL: URL
    public let appBundleURL: URL
    public let version: AppVersion
    public let buildNumber: String?

    public init(stagingRootURL: URL, appBundleURL: URL, version: AppVersion, buildNumber: String?) {
        self.stagingRootURL = stagingRootURL
        self.appBundleURL = appBundleURL
        self.version = version
        self.buildNumber = buildNumber
    }
}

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

public enum AppUpdateError: LocalizedError, Equatable, Sendable {
    case invalidRepository(String)
    case noPublishedRelease
    case rateLimited
    case httpStatus(Int)
    case invalidReleasePayload(String)
    case untrustedDownloadURL(String)
    case missingArchiveAsset
    case missingChecksum
    case checksumMismatch(expected: String, actual: String)
    case extractionFailed(String)
    case invalidBundle(String)
    case codeSignatureInvalid(String)
    case installUnsupported(String)
    case swapLaunchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidRepository(let repo):
            return "更新仓库配置无效：\(repo)"
        case .noPublishedRelease:
            return "GitHub 仓库尚未发布正式版本。"
        case .rateLimited:
            return "GitHub API 访问频率受限，请稍后再试或前往 GitHub 手动下载。"
        case .httpStatus(let code):
            return "检查或下载更新失败（HTTP \(code)）。"
        case .invalidReleasePayload(let detail):
            return "无法解析 GitHub Release 信息：\(detail)"
        case .untrustedDownloadURL(let url):
            return "已拒绝不受信任的下载地址：\(url)"
        case .missingArchiveAsset:
            return "该版本未包含适配当前 Mac 架构的 .zip 安装包。"
        case .missingChecksum:
            return "该版本缺少 SHA-256 校验信息，为安全起见请前往 GitHub 手动下载。"
        case .checksumMismatch:
            return "安装包 SHA-256 校验失败，已中止安装。"
        case .extractionFailed(let detail):
            return "解压更新包失败：\(detail)"
        case .invalidBundle(let detail):
            return "更新包校验未通过：\(detail)"
        case .codeSignatureInvalid(let detail):
            return "更新包代码签名校验失败：\(detail)"
        case .installUnsupported(let reason):
            return reason
        case .swapLaunchFailed(let detail):
            return "无法启动更新替换程序：\(detail)"
        }
    }
}

// MARK: - Pure Parser & Validation Helpers

public enum GitHubReleaseParser {
    private struct WireRelease: Decodable {
        let tag_name: String
        let name: String?
        let body: String?
        let html_url: String
        let published_at: String?
        let draft: Bool?
        let prerelease: Bool?
        let assets: [WireAsset]?
    }

    private struct WireAsset: Decodable {
        let name: String
        let browser_download_url: String
        let size: Int64?
        let content_type: String?
        let digest: String?
    }

    public static func parseLatestRelease(
        jsonData: Data,
        architecture: UpdateArchitecture = .current
    ) throws -> ParsedGitHubRelease {
        let wire: WireRelease
        do {
            wire = try JSONDecoder().decode(WireRelease.self, from: jsonData)
        } catch {
            throw AppUpdateError.invalidReleasePayload(error.localizedDescription)
        }
        guard let version = AppVersion(parsing: wire.tag_name) else {
            throw AppUpdateError.invalidReleasePayload("版本号格式无效（\(wire.tag_name)）")
        }
        guard let htmlURL = URL(string: wire.html_url), isTrustedDownloadHost(htmlURL) else {
            throw AppUpdateError.invalidReleasePayload("发布页链接无效")
        }

        let assets: [GitHubReleaseAsset] = (wire.assets ?? []).compactMap { asset in
            guard let url = URL(string: asset.browser_download_url) else { return nil }
            return GitHubReleaseAsset(
                name: asset.name,
                downloadURL: url,
                size: asset.size ?? 0,
                contentType: asset.content_type,
                apiSHA256Digest: parseAPIDigest(asset.digest)
            )
        }

        let archiveAsset = selectArchiveAsset(from: assets, architecture: architecture)
        let checksumAsset = selectChecksumAsset(from: assets)
        let title = (wire.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "AgentDeck \(wire.tag_name)"
        let publishedAt = wire.published_at.flatMap(parseISO8601)

        return ParsedGitHubRelease(
            tagName: wire.tag_name,
            version: version,
            title: title,
            notes: wire.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            htmlURL: htmlURL,
            publishedAt: publishedAt,
            isDraft: wire.draft ?? false,
            isPrerelease: wire.prerelease ?? version.isPrerelease,
            archiveAsset: archiveAsset,
            checksumAsset: checksumAsset
        )
    }

    public static func selectArchiveAsset(
        from assets: [GitHubReleaseAsset],
        architecture: UpdateArchitecture
    ) -> GitHubReleaseAsset? {
        let zipAssets = assets.filter { $0.name.lowercased().hasSuffix(".zip") }
        guard !zipAssets.isEmpty else { return nil }

        let archTokens: [String]
        let oppositeTokens: [String]
        switch architecture {
        case .arm64:
            archTokens = ["macos-arm64", "darwin-arm64", "arm64", "apple-silicon"]
            oppositeTokens = ["x86_64", "amd64", "x64", "intel"]
        case .x86_64:
            archTokens = ["macos-x86_64", "darwin-x86_64", "x86_64", "intel", "amd64"]
            oppositeTokens = ["arm64", "apple-silicon"]
        }

        if let exact = zipAssets.first(where: { asset in
            let lower = asset.name.lowercased()
            return archTokens.contains(where: { lower.contains($0) })
        }) {
            return exact
        }
        if let universal = zipAssets.first(where: { $0.name.lowercased().contains("universal") }) {
            return universal
        }
        return zipAssets.first(where: { asset in
            let lower = asset.name.lowercased()
            return !oppositeTokens.contains(where: { lower.contains($0) })
        })
    }

    public static func selectChecksumAsset(from assets: [GitHubReleaseAsset]) -> GitHubReleaseAsset? {
        let preferredNames = ["sha256sums.txt", "sha256sums", "checksums.txt"]
        for preferred in preferredNames {
            if let match = assets.first(where: { $0.name.lowercased() == preferred }) {
                return match
            }
        }
        return assets.first(where: {
            let lower = $0.name.lowercased()
            return lower.contains("sha256") && lower.hasSuffix(".txt")
        })
    }

    /// Parses standard `shasum -a 256` output lines: `<64-hex>  <filename>` or `<64-hex> *<filename>`.
    public static func parseSHA256Sums(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let hash = String(parts[0]).lowercased()
            guard isValidSHA256Hex(hash) else { continue }
            var filePart = String(parts[1]).trimmingCharacters(in: .whitespaces)
            if filePart.hasPrefix("*") {
                filePart.removeFirst()
            }
            let baseName = URL(fileURLWithPath: filePart).lastPathComponent
            guard !baseName.isEmpty else { continue }
            result[baseName] = hash
        }
        return result
    }

    public static func isValidSHA256Hex(_ raw: String) -> Bool {
        guard raw.count == 64 else { return false }
        return raw.unicodeScalars.allSatisfy { scalar in
            (48...57).contains(scalar.value)
                || (65...70).contains(scalar.value)
                || (97...102).contains(scalar.value)
        }
    }

    public static func parseAPIDigest(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefix = "sha256:"
        guard trimmed.hasPrefix(prefix) else { return nil }
        let hex = String(trimmed.dropFirst(prefix.count))
        return isValidSHA256Hex(hex) ? hex : nil
    }

    public static func isTrustedDownloadHost(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        return host == "github.com"
            || host == "api.github.com"
            || host == "githubusercontent.com"
            || host.hasSuffix(".github.com")
            || host.hasSuffix(".githubusercontent.com")
    }

    public static func resolveInstallTarget(
        bundleURL: URL,
        fileManager: FileManager = .default
    ) -> InstallTargetResolution {
        let standardized = bundleURL.standardizedFileURL
        guard standardized.pathExtension.lowercased() == "app" else {
            return .unsupported(reason: "当前不是以 AgentDeck.app 应用包运行，请前往 GitHub Releases 下载并拖入「应用程序」。")
        }
        if standardized.path.contains("/AppTranslocation/") {
            return .unsupported(reason: "当前应用运行在 macOS 隔离只读位置，请先将 AgentDeck.app 移至「应用程序」目录后再更新。")
        }
        let parentDir = standardized.deletingLastPathComponent()
        guard fileManager.isWritableFile(atPath: parentDir.path) else {
            return .unsupported(reason: "当前应用所在目录不可写（\(parentDir.path)），请将 AgentDeck.app 移至可写目录或手动更新。")
        }
        return .replace(standardized)
    }

    public static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            guard let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func parseISO8601(_ raw: String) -> Date? {
        DeckSession.parseISO8601(raw)
    }
}

// MARK: - Transport & Installer Ports

public struct AppUpdateHTTPResponse: Sendable {
    public let statusCode: Int
    public let data: Data
    public let etag: String?

    public init(statusCode: Int, data: Data, etag: String? = nil) {
        self.statusCode = statusCode
        self.data = data
        self.etag = etag
    }
}

public protocol AppUpdateTransport: Sendable {
    func fetch(url: URL, accept: String?, ifNoneMatch: String?) async throws -> AppUpdateHTTPResponse
    func download(
        url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws -> Int
}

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

// MARK: - Live URLSession Transport

public final class URLSessionAppUpdateTransport: AppUpdateTransport, @unchecked Sendable {
    private let userAgent: String
    private let configurationFactory: @Sendable () -> URLSessionConfiguration

    public init(userAgent: String) {
        self.userAgent = userAgent
        self.configurationFactory = { .ephemeral }
    }

    init(
        userAgent: String,
        configurationFactory: @escaping @Sendable () -> URLSessionConfiguration
    ) {
        self.userAgent = userAgent
        self.configurationFactory = configurationFactory
    }

    public func fetch(url: URL, accept: String?, ifNoneMatch: String?) async throws -> AppUpdateHTTPResponse {
        guard GitHubReleaseParser.isTrustedDownloadHost(url) else {
            throw AppUpdateError.untrustedDownloadURL(url.absoluteString)
        }
        let config = configurationFactory()
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        let delegate = TrustedHostRedirectDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let accept {
            request.setValue(accept, forHTTPHeaderField: "Accept")
        }
        if url.host?.lowercased() == "api.github.com" {
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        }
        if let ifNoneMatch {
            request.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppUpdateError.httpStatus(0)
        }
        return AppUpdateHTTPResponse(
            statusCode: http.statusCode,
            data: data,
            etag: http.value(forHTTPHeaderField: "ETag")
        )
    }

    public func download(
        url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws -> Int {
        guard GitHubReleaseParser.isTrustedDownloadHost(url) else {
            throw AppUpdateError.untrustedDownloadURL(url.absoluteString)
        }
        try Task.checkCancellation()

        let config = configurationFactory()
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")

        let cancelHandle = DownloadCancellationHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let delegate = StreamingDownloadDelegate(
                    destinationURL: destinationURL,
                    onProgress: onProgress,
                    continuation: continuation,
                    onFinished: { cancelHandle.clear() }
                )
                let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
                let task = session.downloadTask(with: request)
                delegate.attach(session: session, task: task)
                if cancelHandle.attach(delegate: delegate) {
                    task.resume()
                } else {
                    delegate.cancel()
                }
            }
        } onCancel: {
            cancelHandle.cancel()
        }
    }
}

private final class DownloadCancellationHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var delegate: StreamingDownloadDelegate?

    func attach(delegate: StreamingDownloadDelegate) -> Bool {
        lock.lock()
        if cancelled {
            lock.unlock()
            return false
        }
        self.delegate = delegate
        lock.unlock()
        return true
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let activeDelegate = delegate
        delegate = nil
        lock.unlock()
        activeDelegate?.cancel()
    }

    func clear() {
        lock.lock()
        delegate = nil
        lock.unlock()
    }
}

private final class TrustedHostRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        if let nextURL = request.url, GitHubReleaseParser.isTrustedDownloadHost(nextURL) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

private final class StreamingDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let onProgress: @Sendable (Double?) -> Void
    private let onFinished: @Sendable () -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int, Error>?
    private var session: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var moveError: Error?

    init(
        destinationURL: URL,
        onProgress: @escaping @Sendable (Double?) -> Void,
        continuation: CheckedContinuation<Int, Error>,
        onFinished: @escaping @Sendable () -> Void = {}
    ) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
        self.continuation = continuation
        self.onFinished = onFinished
    }

    func attach(session: URLSession, task: URLSessionDownloadTask) {
        lock.lock()
        self.session = session
        self.downloadTask = task
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let cont = continuation
        continuation = nil
        let activeSession = session
        session = nil
        let activeTask = downloadTask
        downloadTask = nil
        lock.unlock()
        onFinished()
        activeTask?.cancel()
        activeSession?.invalidateAndCancel()
        cont?.resume(throwing: CancellationError())
    }

    private func finish(with result: Result<Int, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        let activeSession = session
        session = nil
        downloadTask = nil
        lock.unlock()
        onFinished()
        activeSession?.finishTasksAndInvalidate()
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        if let nextURL = request.url, GitHubReleaseParser.isTrustedDownloadHost(nextURL) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesExpectedToWrite > 0 {
            let fraction = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            onProgress(fraction)
        } else {
            onProgress(nil)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Must relocate the temporary file synchronously before this delegate callback returns.
        let isStillActive = lock.withLock { continuation != nil }
        guard isStillActive else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            return
        }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
        } catch {
            lock.lock()
            moveError = error
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(with: .failure(error))
            return
        }
        lock.lock()
        let recordedMoveError = moveError
        lock.unlock()
        if let recordedMoveError {
            finish(with: .failure(recordedMoveError))
            return
        }
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        finish(with: .success(status))
    }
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

final class DownloadProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private let minInterval: Duration
    private let minDelta: Double
    private var lastEmittedTime: ContinuousClock.Instant?
    private var lastEmittedProgress: Double?
    private var hasEmittedIndeterminate = false

    init(minInterval: Duration = .milliseconds(80), minDelta: Double = 0.01) {
        self.minInterval = minInterval
        self.minDelta = minDelta
    }

    func shouldEmit(_ progress: Double?, now: ContinuousClock.Instant = .now) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard let progress else {
            guard !hasEmittedIndeterminate else { return false }
            hasEmittedIndeterminate = true
            lastEmittedTime = now
            lastEmittedProgress = nil
            return true
        }

        let clamped = min(1.0, max(0.0, progress))
        if lastEmittedTime == nil {
            lastEmittedTime = now
            lastEmittedProgress = clamped
            hasEmittedIndeterminate = false
            return true
        }
        if clamped >= 1.0 {
            if let prev = lastEmittedProgress, prev >= 1.0 {
                return false
            }
            lastEmittedTime = now
            lastEmittedProgress = 1.0
            hasEmittedIndeterminate = false
            return true
        }

        let intervalMet = lastEmittedTime.map { $0.duration(to: now) >= minInterval } ?? true
        let deltaMet = lastEmittedProgress.map { abs(clamped - $0) >= minDelta } ?? true
        guard intervalMet && deltaMet else {
            return false
        }
        lastEmittedTime = now
        lastEmittedProgress = clamped
        hasEmittedIndeterminate = false
        return true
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
