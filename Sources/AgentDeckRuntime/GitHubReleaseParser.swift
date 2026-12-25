import AgentDeckDomain
import CryptoKit
import Foundation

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
        let publishedAt = RFC3339DateParser.parse(wire.published_at)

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
}
