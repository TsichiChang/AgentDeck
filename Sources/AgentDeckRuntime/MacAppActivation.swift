import AgentDeckDomain
import AppKit
import Foundation

/// Shared macOS application bundle resolution, matching, URL opening, and activation helpers.
/// Used by both `MacHostExecutionBackend` (`HostRouter.swift`) and `MacT3SystemBackend` /
/// `T3Paths` (`T3AvailabilityProbe.swift`) so routing and host adapters stay acyclic.
public enum MacAppActivation {
    /// Descriptor-driven match between a candidate running application's bundle ID / localized name
    /// and a target bundle identifier (handling exact matches, descriptor alternates/prefixes,
    /// descriptor app-name substrings, and dotted sub-bundle variants).
    public static func matchesApplication(
        bundleIdentifier candidateBundleId: String?,
        localizedName: String?,
        targetBundleIdentifier: String
    ) -> Bool {
        if candidateBundleId == targetBundleIdentifier {
            return true
        }
        if let descriptor = HostDescriptor.descriptor(matchingBundleIdentifier: targetBundleIdentifier) {
            if descriptor.matchesBundleIdentifier(candidateBundleId)
                || descriptor.matchesAppName(localizedName) {
                return true
            }
        }
        return (candidateBundleId ?? "").hasPrefix(targetBundleIdentifier + ".")
    }

    @MainActor
    public static func matchesApplication(_ app: NSRunningApplication, bundleIdentifier: String) -> Bool {
        matchesApplication(
            bundleIdentifier: app.bundleIdentifier,
            localizedName: app.localizedName,
            targetBundleIdentifier: bundleIdentifier
        )
    }

    /// Resolves an installed macOS `.app` bundle URL via currently running applications (on the main
    /// thread only) or LaunchServices for any of `bundleIdentifiers` (safe to call off `@MainActor`).
    /// Off-main calls skip `NSWorkspace.shared.runningApplications` and fall back to thread-safe
    /// LaunchServices lookup (with `resolveAppBundleURL` subsequently scanning `/Applications` and
    /// `~/Applications`).
    public static func resolveSystemInstalledAppURL(bundleIdentifiers: [String]) -> URL? {
        resolveSystemInstalledAppURL(
            bundleIdentifiers: bundleIdentifiers,
            isMainThread: Thread.isMainThread,
            runningAppLookup: { normalizedIDs, descriptor in
                NSWorkspace.shared.runningApplications.first(where: { app in
                    if let descriptor,
                       descriptor.matchesBundleIdentifier(app.bundleIdentifier)
                           || descriptor.matchesAppName(app.localizedName) {
                        return true
                    }
                    return normalizedIDs.contains { id in
                        matchesApplication(
                            bundleIdentifier: app.bundleIdentifier,
                            localizedName: app.localizedName,
                            targetBundleIdentifier: id
                        )
                    }
                })?.bundleURL
            },
            launchServicesLookup: { bundleID in
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            }
        )
    }

    package static func resolveSystemInstalledAppURL(
        bundleIdentifiers: [String],
        isMainThread: Bool,
        runningAppLookup: ([String], HostDescriptor?) -> URL?,
        launchServicesLookup: (String) -> URL?
    ) -> URL? {
        let normalizedIDs = bundleIdentifiers.compactMap { $0.nonEmptyTrimmed }
        guard !normalizedIDs.isEmpty else { return nil }

        if isMainThread {
            let descriptor = normalizedIDs.lazy.compactMap {
                HostDescriptor.descriptor(matchingBundleIdentifier: $0)
            }.first
            if let url = runningAppLookup(normalizedIDs, descriptor) {
                return URL(fileURLWithPath: DeckProject.normalizePath(url.path))
            }
        }

        for bundleID in normalizedIDs {
            if let resolved = launchServicesLookup(bundleID) {
                return URL(fileURLWithPath: DeckProject.normalizePath(resolved.path))
            }
        }
        return nil
    }

    /// Resolves a macOS `.app` bundle URL for `descriptor` by first consulting `systemAppResolver`
    /// (when provided) and then scanning `applicationDirectories` (defaulting to `/Applications`
    /// and `~/Applications`) by app name and `Contents/Info.plist` `CFBundleIdentifier`.
    public static func resolveAppBundleURL(
        for descriptor: HostDescriptor,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        applicationDirectories: [String]? = nil,
        systemAppResolver: (@Sendable ([String]) -> URL?)? = MacAppActivation.resolveSystemInstalledAppURL
    ) -> URL? {
        let fm = FileManager.default
        let normalizedHome = DeckProject.normalizePath(homeDirectory)

        if let systemAppResolver, let resolved = systemAppResolver(descriptor.allBundleIdentifiers) {
            return URL(fileURLWithPath: DeckProject.normalizePath(resolved.path))
        }

        let appDirs = applicationDirectories ?? [
            "/Applications",
            URL(fileURLWithPath: normalizedHome).appendingPathComponent("Applications").path
        ]
        for dir in appDirs {
            let normalizedDir = DeckProject.normalizePath(dir)
            guard let items = try? fm.contentsOfDirectory(atPath: normalizedDir) else { continue }
            for item in items.sorted() where item.hasSuffix(".app") {
                let fullPath = URL(fileURLWithPath: normalizedDir).appendingPathComponent(item).path
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: fullPath, isDirectory: &isDir), isDir.boolValue else { continue }
                if descriptor.matchesAppName(item) {
                    return URL(fileURLWithPath: DeckProject.normalizePath(fullPath))
                }
                let plistPath = URL(fileURLWithPath: fullPath).appendingPathComponent("Contents/Info.plist").path
                if let dict = NSDictionary(contentsOfFile: plistPath) as? [String: Any],
                   let cfBundleId = dict["CFBundleIdentifier"] as? String,
                   descriptor.matchesBundleIdentifier(cfBundleId) {
                    return URL(fileURLWithPath: DeckProject.normalizePath(fullPath))
                }
            }
        }
        return nil
    }

    @MainActor
    public static func findRunningApp(bundleIdentifier: String) -> NSRunningApplication? {
        if let exact = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first {
            return exact
        }
        return NSWorkspace.shared.runningApplications.first {
            matchesApplication($0, bundleIdentifier: bundleIdentifier)
        }
    }

    @MainActor
    public static func isApplicationFrontmost(bundleIdentifier: String) -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        return matchesApplication(front, bundleIdentifier: bundleIdentifier)
    }

    @MainActor
    public static func resolveAppURL(
        bundleIdentifier: String,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        applicationDirectories: [String]? = nil
    ) -> URL? {
        if let running = findRunningApp(bundleIdentifier: bundleIdentifier),
           let url = running.bundleURL {
            return url
        }
        if let descriptor = HostDescriptor.descriptor(matchingBundleIdentifier: bundleIdentifier) {
            return resolveAppBundleURL(
                for: descriptor,
                homeDirectory: homeDirectory,
                applicationDirectories: applicationDirectories,
                systemAppResolver: { ids in
                    for id in ids {
                        if let resolved = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                            return resolved
                        }
                    }
                    return nil
                }
            )
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    @MainActor
    public static func openURL(_ url: URL, applicationBundleIdentifier: String?) async -> Bool {
        if let bundleId = applicationBundleIdentifier?.nonEmptyTrimmed {
            guard let appURL = resolveAppURL(bundleIdentifier: bundleId) else {
                return false
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config)
                return true
            } catch {
                return false
            }
        }
        return NSWorkspace.shared.open(url)
    }

    @MainActor
    public static func activateApplication(
        bundleIdentifier: String,
        fallbackAppURL: URL? = nil,
        waitUntilFrontmost: Bool = false
    ) async -> Bool {
        if waitUntilFrontmost,
           isApplicationFrontmost(bundleIdentifier: bundleIdentifier),
           findRunningApp(bundleIdentifier: bundleIdentifier)?.isHidden != true {
            return true
        }
        let running = findRunningApp(bundleIdentifier: bundleIdentifier)
        let wasRunning = running != nil
        var launchedOrActivated = false
        if let running {
            running.unhide()
            if let appURL = running.bundleURL {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                if (try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config)) != nil {
                    launchedOrActivated = true
                }
            }
            if !launchedOrActivated {
                launchedOrActivated = running.activate()
            }
        } else if let appURL = fallbackAppURL ?? resolveAppURL(bundleIdentifier: bundleIdentifier) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            launchedOrActivated = (try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config)) != nil
        } else {
            return false
        }

        guard waitUntilFrontmost else {
            return launchedOrActivated
        }
        let maxWaitMs = wasRunning ? 700 : 1500
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(maxWaitMs))
        while !isApplicationFrontmost(bundleIdentifier: bundleIdentifier) && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        if isApplicationFrontmost(bundleIdentifier: bundleIdentifier) {
            try? await Task.sleep(for: .milliseconds(55))
        }
        return isApplicationFrontmost(bundleIdentifier: bundleIdentifier)
    }

    @MainActor
    public static func resolveApplicationBundleIdentifier(forPID pid: Int) -> String? {
        var targetBundleId: String?
        DarwinProcessAncestry.walk(startingAt: pid, maxDepth: 12) { current in
            if let running = NSRunningApplication(processIdentifier: pid_t(current)),
               let bundleId = running.bundleIdentifier?.nonEmptyTrimmed {
                targetBundleId = bundleId
                return nil
            }
            return DarwinProcessAncestry.parentPID(of: current)
        }
        return targetBundleId
    }

    @MainActor
    public static func activateApplication(pid: Int) async -> Bool {
        guard let targetBundleId = resolveApplicationBundleIdentifier(forPID: pid) else { return false }
        return await activateApplication(bundleIdentifier: targetBundleId)
    }
}
