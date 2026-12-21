@testable import AgentDeckCore
import Combine
import Foundation
import Made90Lighting
import SQLite3
import SwiftUI
import XCTest

private func makeSession(
    _ id: String,
    harness: DeckHarness = .claude,
    state: DeckState,
    lifecycle: MonitorLifecycle = .alive,
    reason: String = "unknown",
    project: DeckProject,
    updatedAt: String = "2026-01-01T00:00:00Z",
    stateSince: String? = nil,
    pendingCount: Int = 0,
    unseenError: Bool? = nil,
    unseenFinished: Bool? = nil,
    externalLink: String? = nil
) -> DeckSession {
    let blockers = (0..<pendingCount).map { idx in
        MonitorPendingBlocker(blockerId: "b-\(idx)", kind: "permission_approval", summary: "Approval \(idx)")
    }
    return DeckSession(
        sessionId: "\(harness.rawValue):\(id)",
        nativeSessionId: id,
        harness: harness,
        state: state,
        lifecycle: lifecycle,
        reason: reason,
        title: "Session \(id)",
        cwd: project.path,
        project: project,
        model: "test-model",
        updatedAt: updatedAt,
        stateSince: stateSince ?? updatedAt,
        pendingBlockers: blockers,
        hasUnseenError: unseenError,
        hasUnseenFinished: unseenFinished,
        externalLink: externalLink
    )
}

private func makeAggregate(
    _ id: String,
    harness: DeckHarness = .claude,
    state: DeckState,
    lifecycle: MonitorLifecycle = .alive,
    reason: String = "unknown",
    cwd: String,
    title: String? = nil,
    updatedAt: String = "2026-12-18T10:00:00Z",
    stateSince: String? = nil,
    pendingCount: Int = 0
) -> MonitorSessionAggregate {
    let canonicalID = "\(harness.rawValue):\(id)"
    let blockers = (0..<pendingCount).map { idx in
        MonitorPendingBlocker(blockerId: "b-\(idx)", kind: "permission_approval", summary: "Approval \(idx)")
    }
    let inst = MonitorInstanceState(
        instanceId: canonicalID,
        sessionId: canonicalID,
        harness: harness,
        primaryState: state,
        reason: reason,
        lifecycle: lifecycle,
        stateSince: stateSince ?? updatedAt,
        lastSeenAt: updatedAt,
        pendingBlockers: blockers,
        metadata: MonitorInstanceMetadata(cwd: cwd, title: title ?? "Session \(id)", model: "test-model")
    )
    return MonitorSessionAggregate(
        sessionId: canonicalID,
        harness: harness,
        rootInstanceId: canonicalID,
        aggregatedState: state,
        rootState: state,
        rootReason: reason,
        updatedAt: updatedAt,
        instances: [inst]
    )
}

private struct Failure: Error, CustomStringConvertible { let description: String }
private func check(_ condition: Bool, _ description: String, file: StaticString = #filePath, line: UInt = #line) throws {
    XCTAssertTrue(condition, description, file: file, line: line)
    guard condition else { throw Failure(description: description) }
}

final class BaselineTests: XCTestCase {
    @MainActor
    func testCoreSessionBoardPreferencesCommandsAndT3Adapter() async throws {
        let project = DeckProject(path: "/tmp/project")
        var sessions = [
            makeSession("a", state: .working, project: project),
            makeSession("b", state: .finished, reason: "turn_completed", project: project)
        ]
        var board = SessionBoard()
        board.replace(sessions, favorites: [])
        try check(board.slots.compactMap { $0?.id } == ["claude:a", "claude:b"], "Initial working session ordered first")

        sessions[1] = makeSession("b", state: .waitingInput, project: project, pendingCount: 1)
        board.selectSlot(1)
        board.replace(sessions, favorites: [])
        try check(board.slots.compactMap { $0?.id } == ["claude:a", "claude:b"] && board.selection?.id == "claude:b",
                  "Snapshot update preserves physical slots and selection")

        board.prioritize(favorites: [])
        try check(board.slots.compactMap { $0?.id } == ["claude:b", "claude:a"], "Explicit priority promotes waiting_input session")
        board.prioritize(favorites: ["claude:a"])
        try check(board.slots.compactMap { $0?.id } == ["claude:a", "claude:b"], "Favorite takes priority")

        let second = DeckProject(path: "/tmp/b")
        sessions = (0..<8).map { i in makeSession("\(i)", state: .working, project: i < 5 ? project : second) }
        board.replace(sessions, favorites: [])
        try check(board.slots.compactMap { $0 }.count == 6, "Six visible slots")
        board.movePage(1)
        try check(board.slots.compactMap { $0 }.count == 2 && board.selection != nil, "Overflow appears on page two with valid selection")
        board.setFilter(project.id)
        try check(board.slots.compactMap { $0 }.count == 5 && board.page == 0, "Project filter resets page")
        board.removeProject(project.id)
        try check(board.filter == nil, "Removing filtered project clears filter")

        var staleCopy = sessions[0]
        staleCopy.state = .stale
        board.replace([staleCopy, sessions[0]], favorites: [])
        try check(board.sessions.count == 1 && board.selection?.isStale == false, "Stale duplicate cannot shadow fresh session")
        board.replace([staleCopy], favorites: [])
        try check(board.frame(follow: 0, colors: [:]).slots[0].state == "stale", "Stale session emits stale light")

        let frame = DeckFrame.make([sessions[0], nil], follow: 0, colors: ["working": "010203"])
        try check(frame.slots[0].color == "010203" && frame.ambient == "010203", "Custom color and ambient follow")
        try check(DeckFrame.make([sessions[0]], follow: -1, colors: [:]).ambient == nil, "Ambient can be disabled")

        var followBoard = SessionBoard()
        followBoard.replace([
            makeSession("run", state: .working, project: project),
            makeSession("done", state: .finished, reason: "turn_completed", project: project)
        ], favorites: [])
        followBoard.selectSlot(0)
        let followFirst = followBoard.frame(follow: SessionBoard.followSelected, colors: [:]).ambient
        followBoard.selectSlot(1)
        let followSecond = followBoard.frame(follow: SessionBoard.followSelected, colors: [:]).ambient
        try check(followFirst == DeckState.working.hex && followSecond == DeckState.finished.hex,
                  "Ambient followSelected tracks the currently selected Agent slot")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let prefsStore = PreferenceStore(url: dir.appendingPathComponent("preferences.json"))
        let initial = prefsStore.load(defaultProject: project.path)
        try check(initial.warning == nil, "Missing preferences start with defaults")
        var prefs = try prefsStore.apply(.hotkeys(true), to: initial.value)
        prefs = try prefsStore.apply(.toggleFavorite("claude:a"), to: prefs)
        let result = prefsStore.load(defaultProject: nil).value
        try check(result.projects.first?.path == project.path && result.favorites == ["claude:a"] && result.globalHotkeys && result.commands.count == 7, "Preferences persist and round-trip")

        let commandID = prefs.commands[0].id
        prefs = try prefsStore.apply(.commandTitle(commandID, "My command"), to: prefs)
        prefs = try prefsStore.apply(.color(.working, "#abcdef"), to: prefs)
        prefs = try prefsStore.apply(.followSlot(3), to: prefs)
        prefs = try prefsStore.apply(.saveProfile("  Work  "), to: prefs)
        prefs = try prefsStore.apply(.resetCommands, to: prefs)
        do {
            _ = try prefsStore.apply(.commandTitle(commandID, "Obsolete"), to: prefs)
            throw Failure(description: "Obsolete command edited")
        } catch is PreferenceStore.Rejection {
            try check(true, "Replaced command IDs reject stale edits")
        }
        prefs = try prefsStore.apply(.applyProfile(prefs.profiles[0].id), to: prefs)
        try check(prefs.commands[0].title == "My command" && prefs.colors["working"] == "ABCDEF" && prefs.followSlot == 3 && prefs.profiles[0].name == "Work" && prefs.globalHotkeys && prefs.profiles[0].matches(prefs), "Profile restores only saved fields and matches active preferences")
        prefs = try prefsStore.apply(.applyLightingPreset(.focus), to: prefs)
        try check(prefs.followSlot == SessionBoard.dynamicAmbient && prefs.lighting == .focus && !prefs.profiles[0].matches(prefs), "applyLightingPreset atomically enables dynamic ambient and updates lighting")
        prefs = try prefsStore.apply(.bindSlotProject(0, prefs.projects[0].id), to: prefs)
        prefs = try prefsStore.apply(.clearSlotBindings, to: prefs)
        try check(prefs.slotProjects.isEmpty, "clearSlotBindings atomically clears all bound slots")
        prefs = try prefsStore.apply(.menuBarStyle(.statusDot), to: prefs)
        prefs = try prefsStore.apply(.openWindowOnLaunch(false), to: prefs)
        prefs = try prefsStore.apply(.followSlot(SessionBoard.dynamicAmbient), to: prefs)
        prefs = try prefsStore.apply(.updateProfile(prefs.profiles[0].id), to: prefs)
        let reloadedUX = prefsStore.load(defaultProject: nil).value
        try check(reloadedUX.menuBarStyle == .statusDot && reloadedUX.openWindowOnLaunch == false && reloadedUX.profiles[0].followSlot == SessionBoard.dynamicAmbient, "Menu bar style, launch behavior, and in-place profile updates persist cleanly")
        prefs = try prefsStore.apply(.followSlot(3), to: prefs)
        for invalid: PreferenceEdit in [.refreshInterval(0), .followSlot(6), .color(.working, "bad"), .saveProfile("  ")] {
            do {
                _ = try prefsStore.apply(invalid, to: prefs)
                throw Failure(description: "Invalid setting accepted")
            } catch is PreferenceStore.Rejection {}
        }
        try check(prefsStore.load(defaultProject: nil).value.followSlot == 3, "Invalid settings cannot modify persisted preferences")

        let broken = PreferenceStore(url: dir.appendingPathComponent("broken.json"))
        let malformed = Data("not json".utf8)
        try malformed.write(to: broken.url)
        let fallback = broken.load(defaultProject: nil)
        try check(fallback.warning != nil, "Corrupt preferences report a warning")
        do {
            _ = try broken.apply(.hotkeys(true), to: fallback.value)
            throw Failure(description: "Corrupt file overwritten")
        } catch is PreferenceStore.Rejection {
            let bytes = try Data(contentsOf: broken.url)
            try check(bytes == malformed, "Corrupt preferences remain intact on edit")
        }

        let legacy = PreferenceStore(url: dir.appendingPathComponent("legacy.json"))
        try Data("{\"followSlot\":99,\"refreshSeconds\":0,\"commands\":[],\"colors\":{\"running\":\"#abcDEF\",\"error\":\"bad\"}}".utf8).write(to: legacy.url)
        let migrated = legacy.load(defaultProject: nil)
        try check(migrated.warning == nil && migrated.value.commands.count == 7 && migrated.value.followSlot == SessionBoard.dynamicAmbient && migrated.value.refreshSeconds == 5 && migrated.value.colors == ["working": "ABCDEF"] && migrated.value.menuBarStyle == .smartCount && migrated.value.openWindowOnLaunch == true, "Legacy settings migrate running color key to working and normalize missing/invalid values")

        var gate = CommandGate()
        let row = makeSession("gate", state: .working, project: project)
        try gate.prepareSend(selection: row, prompt: "first")
        let firstToken = gate.intent!.id
        gate.cancel()
        try gate.prepareSend(selection: row, prompt: "second")
        let secondToken = gate.intent!.id
        let obsolete = try gate.confirm(firstToken, sessions: [row], projects: [project])
        try check(obsolete == nil && gate.intent?.id == secondToken, "Canceled confirmation cannot consume a newer draft")
        let approved = try gate.confirm(secondToken, sessions: [row], projects: [project])
        let duplicate = try gate.confirm(secondToken, sessions: [row], projects: [project])
        try check(approved?.prompt == "second" && duplicate == nil && gate.isSending, "Confirmation is single-use")
        gate.finish(firstToken)
        try check(gate.isSending, "Stale completion cannot clear active operation")
        gate.finish(secondToken)
        try gate.prepareSend(selection: row, prompt: "removed")
        do {
            _ = try gate.confirm(gate.intent!.id, sessions: [], projects: [])
            throw Failure(description: "Removed session accepted")
        } catch is CommandGate.Rejection {
            try check(gate.intent == nil && !gate.isSending, "Missing session invalidates captured confirmation")
        }

        try testAmbientAnimations(project: project)
        try await testPerformanceOptimizations(dir: dir)

        let fakeCLI = dir.appendingPathComponent("fake t3")
        let script = """
        #!/bin/sh
        set -eu
        [ "$1" = thread ] && [ "$3" = --json ] && [ "$5" = - ]
        case "$2" in
          send) [ "$4" = thread-id ] ;;
          start) [ "$4" = '/tmp/project with spaces' ] ;;
          *) exit 2 ;;
        esac
        input=$(/bin/cat)
        [ "$input" = 'hello ; $(not a shell expression)' ]
        printf '{}'
        """
        try Data(script.utf8).write(to: fakeCLI)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeCLI.path)
        let adapter = T3Client(executable: fakeCLI.path)
        let command = "hello ; $(not a shell expression)"
        try await adapter.perform(ActionIntent(target: .existing(threadID: "thread-id", title: "Test", project: project), prompt: command))
        try await adapter.perform(ActionIntent(target: .new(project: DeckProject(path: "/tmp/project with spaces")), prompt: command))
        try check(true, "Real CLI adapter preserves exact argv and literal stdin for send/start")

        let slowCLI = dir.appendingPathComponent("slow t3")
        try Data("#!/bin/sh\nexec /bin/sleep 10\n".utf8).write(to: slowCLI)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: slowCLI.path)
        let started = Date()
        let readTask = Task { try await T3Client(executable: slowCLI.path).invokeCommand(["app", project.path]) }
        try await Task.sleep(for: .milliseconds(100))
        readTask.cancel()
        do {
            _ = try await readTask.value
            throw Failure(description: "Canceled process returned success")
        } catch is CancellationError {
            try check(Date().timeIntervalSince(started) < 2, "CLI cancellation terminates an in-flight process promptly")
        }

        let stubbornCLI = dir.appendingPathComponent("stubborn-t3")
        try Data("#!/bin/sh\ntrap '' TERM\n/bin/sleep 10\n".utf8).write(to: stubbornCLI)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stubbornCLI.path)
        let stubbornStart = Date()
        let stubbornTask = Task { try await T3Client(executable: stubbornCLI.path).invokeCommand(["app", project.path]) }
        try await Task.sleep(for: .milliseconds(100))
        stubbornTask.cancel()
        do {
            _ = try await stubbornTask.value
            throw Failure(description: "Stubborn canceled process returned success")
        } catch is CancellationError {
            try check(Date().timeIntervalSince(stubbornStart) < 1.5,
                      "CLI cancellation escalates to SIGKILL when a subprocess ignores SIGTERM")
        }
    }

    private func testAmbientAnimations(project: DeckProject) throws {
        func frameBytes(_ out: Made90AmbientOutput) throws -> [UInt8] {
            guard case .frame(_, _, let rgb) = out else { throw Failure(description: "Expected RGB frame output") }
            return rgb
        }
        try check(Made90AmbientEngine.horizontalPositions == Made90Geometry.ambientHorizontalPositions
            && Made90AmbientEngine.horizontalPositions.count == 201,
            "MADE90 ambient geometry delegates to Made90Geometry across 201 lamps")
        let std = AmbientLightingConfig.standard
        let idleRule = std.rule(for: .idle)
        let workingRule = std.rule(for: .working)
        let waitingRule = std.rule(for: .waitingInput)
        let errorRule = std.rule(for: .error)

        var engine = Made90AmbientEngine()
        engine.observe(sessions: [], now: 0)
        try check(engine.activeState(at: 0, config: std) == .idle, "No sessions select white slow breathing")
        let idleLow = try frameBytes(engine.render(at: 0, config: std))
        let idlePeak = try frameBytes(engine.render(at: idleRule.periodSeconds / 2, config: std))
        try check(idleLow.count == 603 && idlePeak[0] > idleLow[0] && abs(Int(idlePeak[0]) - Int(idlePeak[2])) <= 12,
            "White slow breathing modulates brightness across its slow period")

        var focusEngine = Made90AmbientEngine()
        focusEngine.observe(sessions: [], now: 0)
        try check(focusEngine.render(at: 0, config: .focus) == .releaseNative(state: .idle),
            "Focus preset releases lighting back to keyboard native effects when idle")
        let working = makeSession("r1", state: .working, project: project)
        focusEngine.observe(sessions: [working], now: 1.0)
        if case .frame(let st, _, _) = focusEngine.render(at: 1.0, config: .focus) {
            try check(st == .working, "Focus preset automatically re-acquires ambient lighting when work starts")
        } else {
            throw Failure(description: "Focus preset failed to re-acquire on working")
        }

        var xfEngine = Made90AmbientEngine()
        xfEngine.observe(sessions: [], now: 0)
        _ = xfEngine.render(at: 0, config: std)
        xfEngine.observe(sessions: [working], now: 1.0)
        let xfStart = try frameBytes(xfEngine.render(at: 1.0, config: std))
        let xfMid = try frameBytes(xfEngine.render(at: 1.0 + std.transitionSeconds / 2, config: std))
        let xfEnd = try frameBytes(xfEngine.render(at: 1.0 + std.transitionSeconds + 0.05, config: std))
        let expectedStartWhite = xfEngine.renderRule(idleRule, now: 1.0)
        let expectedEndBlue = xfEngine.renderRule(workingRule, now: 1.0 + std.transitionSeconds + 0.05)
        try check(xfStart == expectedStartWhite && xfEnd == expectedEndBlue && xfMid[0] > expectedEndBlue[0] && xfMid[2] > 0,
            "Ambient lighting smoothly crossfades between effects over 0.85s")

        let waiting = makeSession("w1", state: .waitingInput, project: project, pendingCount: 1)
        var waitEngine = Made90AmbientEngine()
        waitEngine.observe(sessions: [working, waiting], now: 2.0)
        try check(waitEngine.activeState(at: 2.0, config: std) == .waitingInput, "Waiting input overrides working blue sweep")
        let waitLow = waitEngine.renderRule(waitingRule, now: 0)
        let waitPeak = waitEngine.renderRule(waitingRule, now: waitingRule.periodSeconds / 2)
        try check(waitPeak[0] > waitLow[0] && waitPeak[1] > waitPeak[2] && waitingRule.periodSeconds < idleRule.periodSeconds,
            "Yellow waiting effect breathes noticeably faster than idle white")

        let seenFailed = makeSession("e-old", state: .error, project: project, unseenError: false)
        var errEngine = Made90AmbientEngine()
        errEngine.observe(sessions: [working, seenFailed], now: 1.0)
        try check(errEngine.activeState(at: 1.0, config: std) == .working, "Already-seen failure does not trigger red error flash")

        let failed = makeSession("e1", state: .error, project: project, unseenError: true)
        errEngine.observe(sessions: [working, waiting, failed], now: 10.0)
        try check(errEngine.activeState(at: 10.0, config: std) == .error, "Unseen failure overrides waiting and working with red 5x flash")
        var onFlashes = 0, offGaps = 0
        for cycle in 0..<errorRule.flashCount {
            let base = 10.0 + Double(cycle) * errorRule.flashCycleSeconds
            let onSample = try frameBytes(errEngine.render(at: base + 0.25, config: std))
            let offSample = try frameBytes(errEngine.render(at: base + 0.62, config: std))
            if onSample[0] > 200 && onSample[1] < 80 { onFlashes += 1 }
            if offSample[0] == 0 && offSample[1] == 0 && offSample[2] == 0 { offGaps += 1 }
        }
        try check(onFlashes == 5 && offGaps == 5 && abs(errorRule.flashBurstDuration - 3.75) < 0.001,
            "Error burst produces 5 distinct red flashes (0.50s on, 0.25s off, 3.75s total)")
        let afterBurst = 10.0 + errorRule.flashBurstDuration + 0.05
        try check(errEngine.activeState(at: afterBurst, config: std) == .waitingInput, "After 5 red flashes, ambient yields back to next priority (yellow)")

        var customOrder = std
        customOrder.movePriority(.waitingInput, by: -1)
        try check(customOrder.priorityOrder.first == .waitingInput,
            "Custom lighting priority order is respected")
    }

    @MainActor
    private func testPerformanceOptimizations(dir: URL) async throws {
        try check(AmbientStateRule.validHex(" #a1b2C3 ") == "A1B2C3"
            && AmbientStateRule.validHex("ff00ee") == "FF00EE"
            && AmbientStateRule.validHex("#12345") == nil
            && AmbientStateRule.validHex("GGGGGG") == nil
            && DeckFrame.rgbValue(" #a1b2C3 ") == 0xA1B2C3
            && DeckFrame.rgbValue("##123456") == nil
            && DeckFrame.rgbBytes("102030").map({ $0.0 == 0x10 && $0.1 == 0x20 && $0.2 == 0x30 }) == true,
            "Canonical fast ASCII hex parser handles trimming, casing, bytes, and rejects malformed inputs")

        let refFrac = ISO8601DateFormatter()
        refFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let refStd = ISO8601DateFormatter()
        refStd.formatOptions = [.withInternetDateTime]
        let isoSamples = [
            "1970-01-01T00:00:00Z",
            "2000-02-29T23:59:59Z",
            "2026-12-18T10:00:05.123Z",
            "2026-12-18T10:00:05.5Z",
            "2026-12-18T10:00:05.123456+08:00",
            "2026-07-04T00:30:15-05:00",
            "2024-02-29T12:00:00.000z"
        ]
        for sample in isoSamples {
            let parsed = DeckSession.parseISO8601(sample)
            let expected = refFrac.date(from: sample) ?? refStd.date(from: sample)
            guard let parsed, let expected, abs(parsed.timeIntervalSince(expected)) < 0.0005 else {
                throw Failure(description: "Fast ISO-8601 mismatch for \(sample)")
            }
        }
        try check(DeckSession.parseISO8601("2026-02-30T00:00:00Z") == nil
            && DeckSession.parseISO8601("2025-02-29T00:00:00Z") == nil
            && DeckSession.parseISO8601("2026-12-18T25:00:00Z") == nil
            && DeckSession.parseISO8601("2026-12-18T10:00:00.Z") == nil
            && DeckSession.parseISO8601("") == nil
            && DeckSession.parseISO8601("not-a-date") == nil,
            "Fast ISO-8601 parser matches Foundation reference and rejects invalid calendar dates")

        let proj = DeckProject(path: dir.path)
        var minEngine = Made90AmbientEngine()
        minEngine.observe(sessions: [], now: 0)
        _ = minEngine.render(at: 0, config: .minimal)
        try check(!minEngine.needsAnimation(at: 0.1, config: .minimal),
                  "Minimal steady idle state reports needsAnimation == false")
        let working = makeSession("perf-r1", state: .working, project: proj)
        minEngine.observe(sessions: [working], now: 1.0)
        try check(minEngine.needsAnimation(at: 1.0, config: .minimal),
                  "State change with crossfade reports needsAnimation == true before transition completes")
        _ = minEngine.render(at: 1.0, config: .minimal)
        try check(minEngine.needsAnimation(at: 1.2, config: .minimal),
                  "Mid-crossfade reports needsAnimation == true")
        _ = minEngine.render(at: 2.0, config: .minimal)
        try check(!minEngine.needsAnimation(at: 2.1, config: .minimal),
                  "Settled steady state after crossfade reports needsAnimation == false")

        let liveState = AmbientLiveState()
        var emissions = 0
        let cancellable = liveState.objectWillChange.sink { _ in emissions += 1 }
        defer { cancellable.cancel() }
        let snapA = AmbientLiveSnapshot(rgb: nil, label: "等待 MADE90 接入", hardwareActive: false)
        liveState.update(snapA)
        liveState.update(snapA)
        liveState.update(snapA)
        try check(emissions == 1, "AmbientLiveState suppresses redundant objectWillChange emissions for identical snapshots")

        let refNow = DeckSession.parseISO8601("2026-12-18T12:00:00Z")!
        try check(DeckTimeFormatter.shortRelative("2026-12-18T11:59:30Z", now: refNow) == "刚刚"
            && DeckTimeFormatter.shortRelative("2026-12-18T11:45:00Z", now: refNow) == "15m"
            && DeckTimeFormatter.shortRelative("2026-12-18T09:00:00Z", now: refNow) == "3h"
            && DeckTimeFormatter.shortRelative("2026-12-16T12:00:00Z", now: refNow) == "2d"
            && Color(deckHex: "2484FF").deckHex == "2484FF",
            "DeckTimeFormatter formats relative intervals and Color.deckHex round-trips sRGB cleanly")
    }
}
