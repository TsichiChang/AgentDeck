import AgentDeckDomain
import AppKit
import Darwin
import Foundation

public struct ProcessEnvironmentSnapshot: Equatable, Sendable {
    public var pid: Int
    public var ppid: Int
    public var routingEnv: [String: String]
    public var bundleIdentifier: String?
    public var localizedAppName: String?
    public var executablePath: String?

    public init(
        pid: Int,
        ppid: Int,
        routingEnv: [String: String] = [:],
        bundleIdentifier: String? = nil,
        localizedAppName: String? = nil,
        executablePath: String? = nil
    ) {
        self.pid = pid
        self.ppid = ppid
        self.routingEnv = routingEnv
        self.bundleIdentifier = bundleIdentifier?.nonEmptyTrimmed
        self.localizedAppName = localizedAppName?.nonEmptyTrimmed
        self.executablePath = executablePath?.nonEmptyTrimmed
    }
}

public protocol ProcessInspecting: Sendable {
    func inspectProcess(pid: Int) -> ProcessEnvironmentSnapshot?
}

public struct NoopProcessInspector: ProcessInspecting {
    public init() {}
    public func inspectProcess(pid: Int) -> ProcessEnvironmentSnapshot? { nil }
}

/// Short-lived per-refresh memoizer around a `ProcessInspecting` backend so shared ancestor PIDs
/// (shells, Electron/terminal main processes, launchd) are inspected at most once per cycle,
/// including negative (`nil`) lookups.
public final class MemoizingProcessInspector: ProcessInspecting, @unchecked Sendable {
    private let base: any ProcessInspecting
    private let lock = NSLock()
    private var cache: [Int: ProcessEnvironmentSnapshot?] = [:]

    public init(base: any ProcessInspecting) {
        self.base = base
    }

    public func inspectProcess(pid: Int) -> ProcessEnvironmentSnapshot? {
        // Dictionary subscript returns Optional<ProcessEnvironmentSnapshot?> so a cached `nil`
        // entry is still a cache hit and skips re-querying `base`.
        if let existing = lock.withLock({ cache[pid] }) {
            return existing
        }
        let inspected = base.inspectProcess(pid: pid)
        lock.withLock { cache[pid] = inspected }
        return inspected
    }
}

/// Zero-TCC Darwin `sysctl` (`KERN_PROC_PID` + `KERN_PROCARGS2`) process inspector.
/// Retains ONLY whitelisted Host-routing environment keys and immediately zeroes raw argument/env buffers.
public struct SysctlProcessInspector: ProcessInspecting {
    private final class BundleMetadataCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: (bundleId: String?, appName: String?)] = [:]

        func resolve(appBundlePath: String, loader: () -> (bundleId: String?, appName: String?)) -> (bundleId: String?, appName: String?) {
            if let cached = lock.withLock({ entries[appBundlePath] }) {
                return cached
            }
            let loaded = loader()
            lock.withLock {
                if entries.count > 256 {
                    entries.removeAll(keepingCapacity: true)
                }
                entries[appBundlePath] = loaded
            }
            return loaded
        }
    }

    private static let cachedMaxArgSize: Int = {
        var maxArgSize: Int32 = 0
        var maxArgLen = MemoryLayout<Int32>.size
        var mibArgMax: [Int32] = [CTL_KERN, KERN_ARGMAX]
        if sysctl(&mibArgMax, 2, &maxArgSize, &maxArgLen, nil, 0) != 0 || maxArgSize <= 0 {
            maxArgSize = 262_144
        }
        return Int(min(max(maxArgSize, 16_384), 1_048_576))
    }()

    private static let bundleMetadataCache = BundleMetadataCache()

    public static var whitelistedEnvKeys: Set<String> {
        HostDescriptor.whitelistedRoutingEnvKeys
    }

    public init() {}

    public func inspectProcess(pid: Int) -> ProcessEnvironmentSnapshot? {
        guard let ppid = DarwinProcessAncestry.parentPID(of: pid) else {
            return nil
        }

        var bufferSize = Self.cachedMaxArgSize
        var rawBuffer = Data(count: bufferSize)
        var mibArgs: [Int32] = [CTL_KERN, KERN_PROCARGS2, Int32(pid)]
        let argsOK: Bool = rawBuffer.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress else { return false }
            return sysctl(&mibArgs, 3, base, &bufferSize, nil, 0) == 0 && bufferSize > 4
        }

        var execPath: String?
        var routingEnv: [String: String] = [:]
        if argsOK {
            let parsed = rawBuffer.withUnsafeBytes { ptr -> (String?, [String: String]) in
                guard let base = ptr.baseAddress else { return (nil, [:]) }
                let clampedCount = min(bufferSize, ptr.count)
                return Self.parseProcArgs2(UnsafeRawBufferPointer(start: base, count: clampedCount))
            }
            execPath = parsed.0
            routingEnv = parsed.1
        }
        // Explicitly clear raw buffer bytes before returning so non-whitelisted env secrets are never retained.
        rawBuffer.resetBytes(in: 0..<rawBuffer.count)

        var bundleId: String?
        var appName: String?
        // Resolve enclosing `.app/Contents/Info.plist` first (pure Foundation, 100% thread-safe and cached).
        if let execPath {
            let bundleMeta = Self.resolveEnclosingAppBundleMetadata(executablePath: execPath)
            bundleId = bundleMeta.bundleId
            appName = bundleMeta.appName
        }
        // Only fall back to AppKit `NSRunningApplication` when already executing on the main thread.
        if (bundleId == nil || appName == nil), Thread.isMainThread,
           let running = NSRunningApplication(processIdentifier: pid_t(pid)) {
            if bundleId == nil {
                bundleId = running.bundleIdentifier?.nonEmptyTrimmed
            }
            if appName == nil {
                appName = running.localizedName?.nonEmptyTrimmed
            }
        }

        return ProcessEnvironmentSnapshot(
            pid: pid,
            ppid: ppid,
            routingEnv: routingEnv,
            bundleIdentifier: bundleId,
            localizedAppName: appName,
            executablePath: execPath
        )
    }

    /// Parses Darwin `KERN_PROCARGS2` binary layout (`[Int32 argc][exec_path\0][padding\0*][argv...][envp...]`)
    /// and extracts only keys in `whitelistedEnvKeys`.
    public static func parseProcArgs2(_ data: Data) -> (executablePath: String?, routingEnv: [String: String]) {
        data.withUnsafeBytes { rawBuffer in
            parseProcArgs2(rawBuffer)
        }
    }

    private static func parseProcArgs2(_ rawBuffer: UnsafeRawBufferPointer) -> (executablePath: String?, routingEnv: [String: String]) {
        guard rawBuffer.count > MemoryLayout<Int32>.size else {
            return (nil, [:])
        }

        let bytes = rawBuffer.bindMemory(to: UInt8.self)
        let count = bytes.count
        var argcValue: Int32 = 0
        withUnsafeMutableBytes(of: &argcValue) { dst in
            for i in 0..<MemoryLayout<Int32>.size {
                dst[i] = bytes[i]
            }
        }
        let argc = Int(Int32(littleEndian: argcValue))
        guard argc >= 0, argc <= 32_768 else { return (nil, [:]) }

        var cursor = MemoryLayout<Int32>.size

        func readCString() -> ArraySlice<UInt8>? {
            guard cursor < count else { return nil }
            let start = cursor
            while cursor < count && bytes[cursor] != 0 {
                cursor += 1
            }
            guard cursor < count else { return nil }
            let slice = Array(bytes[start..<cursor])[...]
            cursor += 1 // consume NUL
            return slice
        }

        guard let execBytes = readCString() else {
            return (nil, [:])
        }
        let executablePath = String(decoding: execBytes, as: UTF8.self).nonEmptyTrimmed

        // Skip NUL alignment padding between exec_path and argv[0].
        while cursor < count && bytes[cursor] == 0 {
            cursor += 1
        }

        // Skip argv[0 ..< argc].
        for _ in 0..<argc {
            guard readCString() != nil else {
                return (executablePath, [:])
            }
        }

        var routingEnv: [String: String] = [:]
        while cursor < count {
            // An empty C string (leading NUL) marks the end of envp.
            if bytes[cursor] == 0 {
                break
            }
            guard let entryBytes = readCString() else {
                break
            }
            guard let eqIdx = entryBytes.firstIndex(of: 0x3D) else { // '='
                continue
            }
            let key = String(decoding: entryBytes[..<eqIdx], as: UTF8.self)
            guard whitelistedEnvKeys.contains(key) else {
                continue
            }
            let valStart = entryBytes.index(after: eqIdx)
            let value = String(decoding: entryBytes[valStart...], as: UTF8.self)
            routingEnv[key] = value
        }

        return (executablePath, routingEnv)
    }

    static func resolveEnclosingAppBundleMetadata(executablePath: String) -> (bundleId: String?, appName: String?) {
        guard let range = executablePath.range(of: ".app/Contents/", options: .backwards) else {
            return (nil, nil)
        }
        let appBundlePath = String(executablePath[..<range.lowerBound]) + ".app"
        return bundleMetadataCache.resolve(appBundlePath: appBundlePath) {
            let infoPlistURL = URL(fileURLWithPath: appBundlePath).appendingPathComponent("Contents/Info.plist")
            guard let dict = NSDictionary(contentsOf: infoPlistURL) as? [String: Any] else {
                return (nil, nil)
            }
            let bundleId = (dict["CFBundleIdentifier"] as? String)?.nonEmptyTrimmed
            let appName = (dict["CFBundleDisplayName"] as? String)?.nonEmptyTrimmed
                ?? (dict["CFBundleName"] as? String)?.nonEmptyTrimmed
            return (bundleId, appName)
        }
    }
}
