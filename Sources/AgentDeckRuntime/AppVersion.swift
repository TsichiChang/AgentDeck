import AgentDeckDomain
import Foundation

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
