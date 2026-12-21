@testable import AgentDeckCore
import Combine
import Foundation
import Made90Lighting
import SQLite3
import SwiftUI
import XCTest

private func thread(_ id: String, status: String, pending: Int? = nil) -> T3Thread {
    T3Thread(
        threadId: id,
        projectId: "project",
        title: "Thread \(id)",
        link: nil,
        status: status,
        model: "test-model",
        providerInstanceId: nil,
        updatedAt: "2026-01-01T00:00:00Z",
        pinned: false,
        settled: nil,
        blockedOnThreadWait: false,
        pendingRequestCount: pending,
        archived: false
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
        try check(DeckSession(thread: thread("a", status: "running", pending: 1), project: project).state == .waiting, "Pending requests override running state")
        try check(DeckSession(thread: thread("b", status: "unrecognized"), project: project).state == .unknown, "Unrecognized status remains unknown")

        var sessions = [
            DeckSession(thread: thread("a", status: "running"), project: project),
            DeckSession(thread: thread("b", status: "completed"), project: project)
        ]
        var board = SessionBoard()
        board.replace(sessions, favorites: [])
        try check(board.slots.compactMap { $0?.id } == ["a", "b"], "Initial running session ordered first")

        sessions[1].thread = thread("b", status: "running", pending: 1)
        board.selectSlot(1)
        board.replace(sessions, favorites: [])
        try check(board.slots.compactMap { $0?.id } == ["a", "b"] && board.selection?.id == "b", "Poll preserves physical slots and selection")

        board.prioritize(favorites: [])
        try check(board.slots.compactMap { $0?.id } == ["b", "a"], "Explicit priority promotes waiting session")
        board.prioritize(favorites: ["a"])
        try check(board.slots.compactMap { $0?.id } == ["a", "b"], "Favorite takes priority")

        let second = DeckProject(path: "/tmp/b")
        sessions = (0..<8).map { i in DeckSession(thread: thread("\(i)", status: "running"), project: i < 5 ? project : second) }
        board.replace(sessions, favorites: [])
        try check(board.slots.compactMap { $0 }.count == 6, "Six visible slots")
        board.movePage(1)
        try check(board.slots.compactMap { $0 }.count == 2 && board.selection != nil, "Overflow appears on page two with valid selection")
        board.setFilter(project.id)
        try check(board.slots.compactMap { $0 }.count == 5 && board.page == 0, "Project filter resets page")
        board.removeProject(project.id)
        try check(board.filter == nil && board.slots.compactMap { $0 }.count == 3, "Removing filtered project resets board")

        var cached = sessions[0]
        cached.stale = true
        board.replace([cached, sessions[0]], favorites: [])
        try check(board.sessions.count == 1 && board.selection?.stale == false, "Duplicate cached data cannot shadow fresh session")
        board.replace([cached], favorites: [])
        try check(board.frame(follow: 0, colors: [:]).slots[0].state == "unknown", "Stale cached session emits unknown light")

        let frame = DeckFrame.make([sessions[0], nil], follow: 0, colors: ["running": "010203"])
        try check(frame.slots[0].color == "010203" && frame.ambient == "010203", "Custom color and ambient follow")
        try check(DeckFrame.make([sessions[0]], follow: -1, colors: [:]).ambient == nil, "Ambient can be disabled")

        var followBoard = SessionBoard()
        followBoard.replace([
            DeckSession(thread: thread("run", status: "running"), project: project),
            DeckSession(thread: thread("done", status: "completed"), project: project)
        ], favorites: [])
        followBoard.selectSlot(0)
        let followFirst = followBoard.frame(follow: SessionBoard.followSelected, colors: [:]).ambient
        followBoard.selectSlot(1)
        let followSecond = followBoard.frame(follow: SessionBoard.followSelected, colors: [:]).ambient
        try check(followFirst == DeckState.running.hex && followSecond == DeckState.done.hex,
                  "Ambient followSelected tracks the currently selected Agent slot")

        let syncClient = SyncFake()
        let synchronizer = SessionSynchronizer(client: syncClient)
        var syncBoard = SessionBoard()
        let firstRefresh = try await synchronizer.refresh(projects: [project], previous: syncBoard, favorites: [])
        syncBoard.replace(firstRefresh.sessions, favorites: [])
        let firstCalls = await syncClient.takeCalls()
        let visibleIDs = Set(syncBoard.slots.compactMap { $0?.id })
        try check(firstCalls.count == 12 && visibleIDs.isSubset(of: Set(firstCalls)), "Refresh prioritizes all six visible sessions within 12-detail budget")
        _ = try await synchronizer.refresh(projects: [project], previous: syncBoard, favorites: [])
        let secondCalls = await syncClient.takeCalls()
        try check(Set(firstCalls).subtracting(visibleIDs) != Set(secondCalls).subtracting(visibleIDs), "Background detail budget rotates across active sessions")
        let peak = await syncClient.peak
        try check(peak <= 4, "Refresh caps parallel detail subprocesses")
        try check(firstRefresh.detailFailures == 1 && firstRefresh.sessions.first(where: { $0.id == "00" })?.thread.pendingRequestCount == nil, "Mismatched detail response never updates another session")

        let mergeClient = MergeAndWindowSyncFake()
        let mergeSync = SessionSynchronizer(client: mergeClient)
        var mergeBoard = SessionBoard()
        let initialSeed = (0..<6).map { i in
            DeckSession(
                thread: T3Thread(
                    threadId: "old-\(i)", projectId: "project", title: "Old \(i)", link: nil,
                    status: "completed", model: "m", providerInstanceId: nil,
                    updatedAt: "2026-12-18T00:0\(i):00Z", pinned: false, settled: true,
                    blockedOnThreadWait: false, pendingRequestCount: 0, archived: false
                ),
                project: project
            )
        }
        mergeBoard.replace(initialSeed, favorites: [], autoSort: true)
        let mergedRefresh = try await mergeSync.refresh(projects: [project], previous: mergeBoard, favorites: [], autoSort: true)
        let promoted = mergedRefresh.sessions.first { $0.id == "fresh-run" }
        let overlappedWhileSlow = await mergeClient.laterStartedWhileSlowInFlight
        let mergePeak = await mergeClient.peak
        try check(promoted?.thread.lastVisitedAt == "2026-12-18T09:00:00Z"
            && promoted?.thread.lastRunAt == "2026-12-18T10:00:00Z"
            && promoted?.thread.pendingRequestCount == 2,
            "Detail merge preserves lastVisitedAt and lastRunAt while prioritizing autoSort-promoted slots")
        try check(overlappedWhileSlow && mergePeak <= 4,
            "Sliding-window concurrency pool starts subsequent tasks while a slow task is still in flight")

        var transitions = SessionTransitions()
        let running = DeckSession(thread: thread("transition", status: "running", pending: 0), project: project)
        let waiting = DeckSession(thread: thread("transition", status: "running", pending: 1), project: project)
        let ambiguous = DeckSession(thread: thread("transition", status: "running"), project: project)
        let done = DeckSession(thread: thread("transition", status: "completed"), project: project)
        var disconnected = waiting
        disconnected.stale = true
        try check(transitions.observe([running]).isEmpty, "First observation does not notify")
        try check(transitions.observe([waiting]).map(\.state) == [.waiting], "Verified waiting transition notifies once")
        try check(transitions.observe([ambiguous]).isEmpty && transitions.observe([waiting]).isEmpty, "Missing detail cannot repeat waiting notification")
        try check(transitions.observe([disconnected]).isEmpty && transitions.observe([waiting]).isEmpty, "Disconnected session retains notification baseline")
        try check(transitions.observe([running]).isEmpty && transitions.observe([waiting]).map(\.state) == [.waiting], "A verified new waiting transition can notify again")
        try check(transitions.observe([done]).map(\.state) == [.done], "Completion from a list observation notifies")
        _ = transitions.observe([])
        try check(transitions.observe([waiting]).isEmpty, "Rediscovered session establishes new baseline")
        transitions.discardProject(project.id)
        try check(transitions.observe([done]).isEmpty, "Removing a project clears its notification history")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let prefsStore = PreferenceStore(url: dir.appendingPathComponent("preferences.json"))
        let initial = prefsStore.load(defaultProject: project.path)
        try check(initial.warning == nil, "Missing preferences start with defaults")
        var prefs = try prefsStore.apply(.hotkeys(true), to: initial.value)
        prefs = try prefsStore.apply(.toggleFavorite("a"), to: prefs)
        let result = prefsStore.load(defaultProject: nil).value
        try check(result.projects.first?.path == project.path && result.favorites == ["a"] && result.globalHotkeys && result.commands.count == 7, "Preferences persist and round-trip")

        let commandID = prefs.commands[0].id
        prefs = try prefsStore.apply(.commandTitle(commandID, "My command"), to: prefs)
        prefs = try prefsStore.apply(.color(.running, "#abcdef"), to: prefs)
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
        try check(prefs.commands[0].title == "My command" && prefs.colors["running"] == "ABCDEF" && prefs.followSlot == 3 && prefs.profiles[0].name == "Work" && prefs.globalHotkeys && prefs.profiles[0].matches(prefs), "Profile restores only saved fields and matches active preferences")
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
        for invalid: PreferenceEdit in [.refreshInterval(0), .followSlot(6), .color(.running, "bad"), .saveProfile("  ")] {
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
        try check(migrated.warning == nil && migrated.value.commands.count == 7 && migrated.value.followSlot == SessionBoard.dynamicAmbient && migrated.value.refreshSeconds == 5 && migrated.value.colors == ["running": "ABCDEF"] && migrated.value.menuBarStyle == .smartCount && migrated.value.openWindowOnLaunch == true, "Legacy settings normalize missing and invalid values")

        var gate = CommandGate()
        let row = DeckSession(thread: thread("gate", status: "running"), project: project)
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
            _ = try gate.confirm(gate.intent!.id, sessions: [row], projects: [])
            throw Failure(description: "Removed project accepted")
        } catch is CommandGate.Rejection {
            try check(gate.intent == nil && !gate.isSending, "Removed project invalidates captured confirmation")
        }

        try testAmbientAnimations(project: project)
        try await testSlotBindingAndActivation(dir: dir)
        try await testGlobalProjectDiscovery(dir: dir)
        try await testPerformanceOptimizations(dir: dir)
        try await testInteractionFlows(dir: dir)

        let freshHardware = DeckPreferences.initial(project: nil)
        try check(!freshHardware.nativeAmbient, "MADE90 ambient lighting is opt-in")
        let hardwarePrefsStore = PreferenceStore(url: dir.appendingPathComponent("hardware-prefs.json"))
        let hardwarePrefs = try hardwarePrefsStore.apply(.nativeAmbient(true), to: freshHardware)
        _ = try hardwarePrefsStore.apply(.followSlot(SessionBoard.followSelected), to: hardwarePrefs)
        let reloadedHardware = hardwarePrefsStore.load(defaultProject: nil).value
        try check(reloadedHardware.nativeAmbient && reloadedHardware.followSlot == SessionBoard.followSelected, "Ambient light and followSelected opt-ins persist")

        let client = FakeT3()
        let store = DeckStore(client: client, persistence: prefsStore, defaultProject: project.path)
        await store.refresh()
        store.input(.slot(0))
        store.input(.command(0))
        guard let intent = store.intent else { throw Failure(description: "No intent") }
        let beforeConfirmation = await client.sent
        try check(beforeConfirmation.isEmpty && intent.prompt == store.preferences.commands[0].prompt, "Command input prepares a draft without sending")
        store.input(.slot(1))
        store.confirm(intent)
        for _ in 0..<50 where store.isSending { try await Task.sleep(for: .milliseconds(20)) }
        let sent = await client.sent
        try check(sent.count == 1, "Only one explicitly confirmed command is sent")
        if case .existing(let id, _, _) = sent[0].target {
            try check(id == "a", "Selection change cannot retarget confirmation")
        } else {
            throw Failure(description: "Wrong target")
        }
        await client.failReads()
        await store.refresh()
        try check(store.sessions.allSatisfy(\.stale), "Read failure marks cached sessions stale")
        store.input(.command(0))
        try check(store.intent == nil, "Stale session cannot prepare a command")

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
        let readTask = Task { try await T3Client(executable: slowCLI.path).list(project: project) }
        try await Task.sleep(for: .milliseconds(100))
        readTask.cancel()
        do {
            _ = try await readTask.value
            throw Failure(description: "Canceled process returned success")
        } catch is CancellationError {
            try check(Date().timeIntervalSince(started) < 2, "CLI cancellation terminates an in-flight read promptly")
        }

        let stubbornCLI = dir.appendingPathComponent("stubborn-t3")
        try Data("#!/bin/sh\ntrap '' TERM\n/bin/sleep 10\n".utf8).write(to: stubbornCLI)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stubbornCLI.path)
        let stubbornStart = Date()
        let stubbornTask = Task { try await T3Client(executable: stubbornCLI.path).list(project: project) }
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
            && Made90AmbientEngine.horizontalPositions.count == 201
            && Made90AmbientEngine.horizontalPositions[0] == 0.0
            && Made90AmbientEngine.horizontalPositions[67] == 1.0
            && abs(Made90AmbientEngine.horizontalPositions[69] - (4.0 / 67.0)) < 0.0001
            && Made90AmbientEngine.horizontalPositions[200] == 1.0,
            "MADE90 ambient geometry delegates to Made90Geometry across 201 lamps")
        let std = AmbientLightingConfig.standard
        let idleRule = std.rule(for: .idle)
        let runningRule = std.rule(for: .running)
        let waitingRule = std.rule(for: .waiting)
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
        let running = DeckSession(thread: thread("r1", status: "running", pending: 0), project: project)
        focusEngine.observe(sessions: [running], now: 1.0)
        if case .frame(let st, _, _) = focusEngine.render(at: 1.0, config: .focus) {
            try check(st == .running, "Focus preset automatically re-acquires ambient lighting when work starts")
        } else {
            throw Failure(description: "Focus preset failed to re-acquire on running")
        }

        var xfEngine = Made90AmbientEngine()
        xfEngine.observe(sessions: [], now: 0)
        _ = xfEngine.render(at: 0, config: std)
        xfEngine.observe(sessions: [running], now: 1.0)
        let xfStart = try frameBytes(xfEngine.render(at: 1.0, config: std))
        let xfMid = try frameBytes(xfEngine.render(at: 1.0 + std.transitionSeconds / 2, config: std))
        let xfEnd = try frameBytes(xfEngine.render(at: 1.0 + std.transitionSeconds + 0.05, config: std))
        let expectedStartWhite = xfEngine.renderRule(idleRule, now: 1.0)
        let expectedEndBlue = xfEngine.renderRule(runningRule, now: 1.0 + std.transitionSeconds + 0.05)
        try check(xfStart == expectedStartWhite && xfEnd == expectedEndBlue && xfMid[0] > expectedEndBlue[0] && xfMid[2] > 0,
            "Ambient lighting smoothly crossfades between effects over 0.85s")

        var interruptEngine = Made90AmbientEngine()
        interruptEngine.observe(sessions: [], now: 0)
        _ = interruptEngine.render(at: 0, config: std)
        interruptEngine.observe(sessions: [running], now: 1.0)
        _ = interruptEngine.render(at: 1.0, config: std)
        let midWhiteToBlue = try frameBytes(interruptEngine.render(at: 1.4, config: std))
        let waiting = DeckSession(thread: thread("w1", status: "running", pending: 1), project: project)
        interruptEngine.observe(sessions: [running, waiting], now: 1.4)
        let firstInterruptFrame = try frameBytes(interruptEngine.render(at: 1.4, config: std))
        try check(firstInterruptFrame == midWhiteToBlue,
            "Interrupting mid-crossfade continues smoothly from the last rendered frame without snapping")

        var sweepEngine = Made90AmbientEngine()
        sweepEngine.observe(sessions: [running], now: 0.0)
        let atLeft = try frameBytes(sweepEngine.render(at: 0.0, config: std))
        let atRight = try frameBytes(sweepEngine.render(at: runningRule.periodSeconds / 2, config: std))
        let backLeft = try frameBytes(sweepEngine.render(at: runningRule.periodSeconds, config: std))
        let beforeLoop = try frameBytes(sweepEngine.render(at: runningRule.periodSeconds - 0.02, config: std))
        let afterLoop = try frameBytes(sweepEngine.render(at: runningRule.periodSeconds + 0.02, config: std))
        try check(Int(atLeft[0 * 3 + 2]) > Int(atLeft[67 * 3 + 2])
            && Int(atRight[67 * 3 + 2]) > Int(atRight[0 * 3 + 2])
            && Int(backLeft[0 * 3 + 2]) > Int(backLeft[67 * 3 + 2])
            && abs(Int(beforeLoop[2]) - Int(afterLoop[2])) <= 3,
            "Blue running sweep ping-pongs smoothly left -> right -> left with zero wrap jump")
        let sweepFrame = try Made90AmbientFrame(rgbBytes: atLeft)
        let sweepPackets = Made90Protocol.ambientPackets(frame: sweepFrame, target: .wired)
        try check(sweepPackets.count == 12 && sweepPackets.allSatisfy { $0.count == 64 && $0[4] == 0x00 },
            "Per-LED 201-lamp animation encodes into 12 wired Raw HID packets via Made90Lighting")

        var waitEngine = Made90AmbientEngine()
        waitEngine.observe(sessions: [running, waiting], now: 2.0)
        try check(waitEngine.activeState(at: 2.0, config: std) == .waiting, "Waiting approval overrides running blue sweep")
        let waitLow = waitEngine.renderRule(waitingRule, now: 0)
        let waitPeak = waitEngine.renderRule(waitingRule, now: waitingRule.periodSeconds / 2)
        try check(waitPeak[0] > waitLow[0] && waitPeak[1] > waitPeak[2] && waitingRule.periodSeconds < idleRule.periodSeconds,
            "Yellow waiting effect breathes noticeably faster than idle white")

        let settledFailed = DeckSession(
            thread: T3Thread(
                threadId: "e-old", projectId: "p", title: "Old err", link: nil,
                status: "failed", model: nil, providerInstanceId: nil,
                updatedAt: "2026-12-09T00:00:00Z", pinned: false, settled: true,
                blockedOnThreadWait: false, pendingRequestCount: 0, archived: false
            ),
            project: project
        )
        var errEngine = Made90AmbientEngine()
        errEngine.observe(sessions: [running, settledFailed], now: 1.0)
        try check(errEngine.activeState(at: 1.0, config: std) == .running, "Settled historical failure does not trigger red error flash")

        let failed = DeckSession(thread: thread("e1", status: "failed", pending: 0), project: project)
        errEngine.observe(sessions: [running, waiting, failed], now: 10.0)
        try check(errEngine.activeState(at: 10.0, config: std) == .error, "Failure overrides waiting and running with red 5x flash")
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
        try check(errEngine.activeState(at: afterBurst, config: std) == .waiting, "After 5 red flashes, ambient yields back to next priority (yellow)")
        errEngine.observe(sessions: [running, waiting, failed], now: afterBurst + 1.0)
        try check(errEngine.activeState(at: afterBurst + 1.0, config: std) == .waiting, "Persistent unchanged failure does not re-trigger red burst")
        errEngine.observe(sessions: [running, waiting], now: afterBurst + 2.0)
        errEngine.observe(sessions: [running, waiting, failed], now: afterBurst + 3.0)
        try check(errEngine.activeState(at: afterBurst + 3.0, config: std) == .error, "New failure after recovery triggers another 5-flash red burst")

        var customOrder = std
        customOrder.movePriority(.waiting, by: -1)
        try check(customOrder.priorityOrder.first == .waiting && errEngine.activeState(at: afterBurst + 3.1, config: customOrder) == .waiting,
            "Custom lighting priority order is respected")
        var previewEngine = Made90AmbientEngine()
        previewEngine.observe(sessions: [], now: 0)
        previewEngine.startPreview(.state(.waiting), at: 1.0, config: std)
        try check(previewEngine.activeState(at: 2.0, config: std) == .waiting && previewEngine.activeState(at: 5.0, config: std) == .idle,
            "Live ambient preview overrides current state temporarily then returns cleanly")

        try check(DeckSession(thread: thread("s1", status: "starting"), project: project).state == .running
            && DeckSession(thread: thread("p1", status: "preparing"), project: project).state == .running
            && DeckSession(thread: thread("q1", status: "queued"), project: project).state == .running,
            "T3 starting/preparing/queued statuses map to running")

        var liveBoard = SessionBoard()
        let sessA = DeckSession(thread: T3Thread(threadId: "A", projectId: "p", title: "A", link: nil, status: "completed", model: nil, providerInstanceId: nil, updatedAt: "2026-12-18T14:40:00Z", pinned: false, settled: false, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false), project: project)
        let sessB = DeckSession(thread: T3Thread(threadId: "B", projectId: "p", title: "B", link: nil, status: "completed", model: nil, providerInstanceId: nil, updatedAt: "2026-12-18T14:30:00Z", pinned: false, settled: true, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false), project: project)
        let sessC = DeckSession(thread: T3Thread(threadId: "C", projectId: "p", title: "C", link: nil, status: "completed", model: nil, providerInstanceId: nil, updatedAt: "2026-12-18T14:20:00Z", pinned: false, settled: false, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false), project: project)
        let sessD = DeckSession(thread: T3Thread(threadId: "D", projectId: "p", title: "D", link: nil, status: "failed", model: nil, providerInstanceId: nil, updatedAt: "2026-12-09T10:00:00Z", pinned: false, settled: true, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false), project: project)
        liveBoard.replace([sessD, sessC, sessB, sessA], favorites: [], autoSort: true)
        try check(liveBoard.slots.compactMap { $0?.id } == ["A", "B", "C", "D"],
            "Live sidebar ordering preserves strict updatedAt order (ABCD) without letting old unsettled/failed threads jump ahead of B")
        let sessAWorking = DeckSession(thread: T3Thread(threadId: "A", projectId: "p", title: "A", link: nil, status: "running", model: nil, providerInstanceId: nil, updatedAt: "2026-12-18T14:45:00Z", pinned: false, settled: false, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false), project: project)
        liveBoard.replace([sessD, sessC, sessB, sessAWorking], favorites: [], autoSort: true)
        try check(liveBoard.slots.compactMap { $0?.id } == ["A", "B", "C", "D"],
            "When A turns working, A stays at slot 1 and slot 2 remains B (never skips to C)")
        let sessCWorking = DeckSession(thread: T3Thread(threadId: "C", projectId: "p", title: "C", link: nil, status: "running", model: nil, providerInstanceId: nil, updatedAt: "2026-12-18T14:46:00Z", pinned: false, settled: false, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false), project: project)
        liveBoard.replace([sessD, sessCWorking, sessB, sessAWorking], favorites: [], autoSort: true)
        try check(liveBoard.slots.compactMap { $0?.id } == ["C", "A", "B", "D"],
            "Live Working Shelf promotes actively running threads ahead of idle/completed threads")
    }

    @MainActor
    private func testSlotBindingAndActivation(dir: URL) async throws {
        let projectDirA = dir.appendingPathComponent("proj-with-thread", isDirectory: true)
        let projectDirB = dir.appendingPathComponent("proj-empty", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectDirB, withIntermediateDirectories: true)
        let slotPrefs = PreferenceStore(url: dir.appendingPathComponent("slot-binding-prefs.json"))
        let desktop = FakeDesktop()
        let multiT3 = SlotBindingT3Fake(activePath: projectDirA.path)
        let store = DeckStore(client: multiT3, persistence: slotPrefs, defaultProject: projectDirA.path, desktop: desktop)
        try check(store.addProject(projectDirB.path), "Second project added for slot binding test")
        guard let projA = store.preferences.projects.first(where: { $0.path == projectDirA.path }),
              let projB = store.preferences.projects.first(where: { $0.path == projectDirB.path }) else {
            throw Failure(description: "Missing projects for slot binding test")
        }
        await store.refresh()
        store.activateSlot(0)
        try await Task.sleep(for: .milliseconds(50))
        try check(desktop.shortcuts == [1] && desktop.openedThreads.isEmpty,
                  "Unbound populated A1 always triggers T3 Cmd+1 instead of opening a guessed thread link")

        store.activateSlot(2)
        try await Task.sleep(for: .milliseconds(50))
        try check(desktop.shortcuts == [1, 3] && desktop.openedThreads.isEmpty,
                  "Unbound empty A3 triggers T3 Cmd+3")

        store.filter = projB.id
        store.activateSlot(0)
        try await Task.sleep(for: .milliseconds(50))
        try check(desktop.shortcuts == [1, 3, 1] && desktop.openedThreads.isEmpty,
                  "Unbound A1 stays consistent with T3 Cmd+1 even under a project filter")
        store.filter = nil

        desktop.nextShortcutWarning = "缺少辅助功能权限"
        store.activateSlot(0)
        try await Task.sleep(for: .milliseconds(50))
        try check(store.message == "缺少辅助功能权限", "Shortcut permission warning surfaces in store.message")
        desktop.nextShortcutWarning = nil
        store.activateSlot(0)
        try await Task.sleep(for: .milliseconds(50))
        try check(store.message == nil, "Cleared desktop warning after shortcut succeeds")

        try check(store.edit(.bindSlotProject(0, projA.id)) && store.edit(.bindSlotProject(1, projB.id)),
                  "Slot project bindings persist")
        let reloaded = slotPrefs.load(defaultProject: nil).value
        try check(reloaded.slotProjectID(at: 0) == projA.id && reloaded.slotProjectID(at: 1) == projB.id,
                  "Slot bindings round-trip through preferences.json")

        let shortcutCountBeforeBind = desktop.shortcuts.count
        store.activateSlot(0)
        try await Task.sleep(for: .milliseconds(50))
        try check(desktop.openedThreads == ["projA-thread"] && desktop.shortcuts.count == shortcutCountBeforeBind,
                  "Bound A1 jumps directly to its project's T3 thread")

        store.activateSlot(1)
        try await Task.sleep(for: .milliseconds(80))
        let openedProjects = await multiT3.openedProjects
        try check(openedProjects == [projB.path] && desktop.activateCount >= 1 && !desktop.openedThreads.contains(where: { $0.hasPrefix("thread:subagent:") }),
                  "Bound A2 with no user threads ignores subagents and opens project in T3 to create a new session")

        var favBoard = SessionBoard()
        let runInA = DeckSession(thread: thread("a-run", status: "running"), project: projA)
        let doneInA = DeckSession(thread: thread("a-fav", status: "completed"), project: projA)
        favBoard.setSlotProjects([0: projA.id])
        favBoard.replace([runInA, doneInA], favorites: ["a-fav"])
        try check(favBoard.slots[0]?.id == "a-fav" && favBoard.selectedSlotIndex == 0 && favBoard.selection?.id == "a-fav",
                  "Bound slot respects favorites and keeps cached selection/slot index synchronized")
        favBoard.setFavorites([])
        try check(favBoard.slots[0]?.id == "a-run" && favBoard.runningCount == 1,
                  "Clearing favorites updates bound slot and cached counts cleanly")

        store.bindSlot(0, to: nil)
        store.activateSlot(0)
        try await Task.sleep(for: .milliseconds(50))
        try check(desktop.shortcuts.count == shortcutCountBeforeBind + 1 && desktop.shortcuts.last == 1,
                  "Unbinding A1 returns it to T3 Cmd+1")

        store.removeProject(projB.id)
        try check(store.preferences.slotProjectID(at: 1) == nil, "Removing a project unbinds its slot")
    }

    @MainActor
    private func testGlobalProjectDiscovery(dir: URL) async throws {
        let autoDir = dir.appendingPathComponent("auto-discovered-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: autoDir, withIntermediateDirectories: true)
        let discovered = DeckProject(path: autoDir.path)
        let fake = GlobalDiscoveryT3Fake(projects: [discovered])
        let prefs = PreferenceStore(url: dir.appendingPathComponent("global-watch-prefs.json"))
        let store = DeckStore(client: fake, persistence: prefs, defaultProject: nil)
        try check(store.preferences.watchAllT3Projects && store.preferences.projects.isEmpty,
                  "Global T3 project discovery is enabled by default without manual projects")
        await store.refresh()
        try check(store.allProjects.map(\.path) == [autoDir.path] && store.sessions.count == 1 && store.runningCount == 1,
                  "Global discovery monitors T3 projects and sessions with zero manual configuration")
        try check(store.edit(.watchAllT3Projects(false)), "Global discovery can be disabled")
        await store.refresh()
        try check(store.allProjects.isEmpty && store.sessions.isEmpty,
                  "Disabling global discovery stops polling auto-discovered projects")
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
        let running = DeckSession(thread: thread("perf-r1", status: "running", pending: 0), project: proj)
        minEngine.observe(sessions: [running], now: 1.0)
        try check(minEngine.needsAnimation(at: 1.0, config: .minimal),
                  "State change with crossfade reports needsAnimation == true before transition completes")
        _ = minEngine.render(at: 1.0, config: .minimal)
        try check(minEngine.needsAnimation(at: 1.2, config: .minimal),
                  "Mid-crossfade reports needsAnimation == true")
        _ = minEngine.render(at: 2.0, config: .minimal)
        try check(!minEngine.needsAnimation(at: 2.1, config: .minimal),
                  "Settled steady state after crossfade reports needsAnimation == false")

        var focusEngine = Made90AmbientEngine()
        focusEngine.observe(sessions: [], now: 0)
        _ = focusEngine.render(at: 0, config: .focus)
        try check(!focusEngine.needsAnimation(at: 0.5, config: .focus),
                  "Focus releaseNative idle state reports needsAnimation == false")
        focusEngine.startPreview(.state(.waiting), at: 1.0, config: .focus)
        try check(focusEngine.needsAnimation(at: 1.5, config: .focus),
                  "Active preview reports needsAnimation == true")

        let liveState = AmbientLiveState()
        var emissions = 0
        let cancellable = liveState.objectWillChange.sink { _ in emissions += 1 }
        defer { cancellable.cancel() }
        let snapA = AmbientLiveSnapshot(rgb: nil, label: "等待 MADE90 接入", hardwareActive: false)
        liveState.update(snapA)
        liveState.update(snapA)
        liveState.update(snapA)
        try check(emissions == 1, "AmbientLiveState suppresses redundant objectWillChange emissions for identical snapshots")

        let cachedProjectDir = dir.appendingPathComponent("cached-proj", isDirectory: true)
        try FileManager.default.createDirectory(at: cachedProjectDir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("statev2.sqlite")
        func execSQL(_ sql: String) throws {
            var db: OpaquePointer?
            guard sqlite3_open(dbURL.path, &db) == SQLITE_OK, let db else {
                if let db { sqlite3_close(db) }
                throw Failure(description: "Failed to open temporary test SQLite DB")
            }
            defer { sqlite3_close(db) }
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw Failure(description: "SQLite exec failed: \(msg)")
            }
        }
        let projID = UUID().uuidString.lowercased()
        try execSQL("""
            CREATE TABLE projection_projects (
                project_id TEXT PRIMARY KEY, workspace_root TEXT NOT NULL,
                updated_at TEXT NOT NULL, deleted_at TEXT, archived_at TEXT
            );
            CREATE TABLE orchestration_v2_projection_threads (
                thread_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, title TEXT NOT NULL,
                updated_at TEXT NOT NULL, archived_at TEXT, deleted_at TEXT, payload_json TEXT NOT NULL
            );
            CREATE TABLE orchestration_v2_projection_runs (
                run_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, ordinal INTEGER NOT NULL,
                status TEXT NOT NULL, requested_at TEXT NOT NULL, completed_at TEXT
            );
            CREATE TABLE orchestration_v2_projection_runtime_requests (
                runtime_request_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL,
                status TEXT NOT NULL, created_at TEXT NOT NULL, resolved_at TEXT
            );
            CREATE TABLE projection_threads (
                thread_id TEXT PRIMARY KEY, project_id TEXT NOT NULL,
                updated_at TEXT NOT NULL, pending_approval_count INTEGER NOT NULL DEFAULT 0,
                pending_user_input_count INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE orchestration_v2_projection_provider_threads (
                provider_thread_id TEXT PRIMARY KEY, thread_id TEXT,
                updated_at TEXT NOT NULL, payload_json TEXT NOT NULL
            );
            CREATE TABLE workflow_waits (wait_id TEXT PRIMARY KEY);
            INSERT INTO projection_projects VALUES ('\(projID)', '\(cachedProjectDir.path)', '2026-12-18T00:00:00Z', NULL, NULL);
            INSERT INTO orchestration_v2_projection_threads VALUES ('t-cache-1', '\(projID)', 'Cached Thread', '2026-12-18T00:00:01Z', NULL, NULL, '{}');
            INSERT INTO orchestration_v2_projection_runs VALUES ('run-1', 't-cache-1', 1, 'completed', '2026-12-18T00:00:00Z', '2026-12-18T00:00:01Z');
        """)

        let counterFile = dir.appendingPathComponent("cli-count.txt")
        try Data().write(to: counterFile)
        let countingCLI = dir.appendingPathComponent("counting-t3")
        let cliScript = """
        #!/bin/sh
        set -eu
        echo "$2" >> '\(counterFile.path)'
        if [ "$2" = "list" ]; then
          printf '[{"threadId":"t-cache-1","projectId":"\(projID)","title":"Cached Thread","status":"completed","updatedAt":"2026-12-18T00:00:01Z","archived":false}]'
        elif [ "$2" = "show" ]; then
          printf '{"thread":{"threadId":"t-cache-1","projectId":"\(projID)","title":"Cached Thread","status":"completed","updatedAt":"2026-12-18T00:00:01Z","pendingRequestCount":0,"archived":false}}'
        else
          exit 2
        fi
        """
        try Data(cliScript.utf8).write(to: countingCLI)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: countingCLI.path)

        let cachedClient = T3Client(executable: countingCLI.path, stateDatabasePath: dbURL.path)
        let cachedProj = DeckProject(id: UUID(uuidString: projID)!, path: cachedProjectDir.path)

        func cliCallCount() throws -> Int {
            let text = try String(contentsOf: counterFile, encoding: .utf8)
            return text.split(separator: "\n").count
        }

        let nonUUIDDir = dir.appendingPathComponent("non-uuid-proj", isDirectory: true)
        try FileManager.default.createDirectory(at: nonUUIDDir, withIntermediateDirectories: true)
        try execSQL("INSERT INTO projection_projects VALUES ('proj_custom_slug_42', '\(nonUUIDDir.path)', '2026-12-18T00:00:02Z', NULL, NULL);")
        let coldClient = T3Client(executable: countingCLI.path, stateDatabasePath: dbURL.path)
        let firstColdProjects = await coldClient.listProjects()
        let secondColdProjects = T3Client.readProjects(databasePath: dbURL.path)
        let customFirst = firstColdProjects.first { $0.path == nonUUIDDir.path }
        let customSecond = secondColdProjects.first { $0.path == nonUUIDDir.path }
        try check(customFirst != nil && customFirst?.id == customSecond?.id
            && firstColdProjects.contains(where: { $0.path == cachedProjectDir.path }),
            "T3Client.listProjects honors custom stateDatabasePath and assigns deterministic IDs to non-UUID project rows")

        await cachedClient.prepareRefresh(force: false)
        _ = try await cachedClient.list(project: cachedProj)
        _ = try await cachedClient.detail(id: "t-cache-1")
        try check(try cliCallCount() == 2, "Initial cached T3Client poll invokes list and detail once each")

        await cachedClient.prepareRefresh(force: false)
        _ = try await cachedClient.list(project: cachedProj)
        _ = try await cachedClient.detail(id: "t-cache-1")
        try check(try cliCallCount() == 2, "Unchanged SQLite DB reuses cached list and detail with zero CLI subprocesses")

        try execSQL("INSERT INTO orchestration_v2_projection_runtime_requests VALUES ('req-1', 't-cache-1', 'pending', '2026-12-18T00:00:05Z', NULL);")
        await cachedClient.prepareRefresh(force: false)
        _ = try await cachedClient.list(project: cachedProj)
        _ = try await cachedClient.detail(id: "t-cache-1")
        try check(try cliCallCount() == 4, "SQLite state mutation invalidates affected project and thread cache immediately")

        await cachedClient.prepareRefresh(force: true)
        _ = try await cachedClient.list(project: cachedProj)
        _ = try await cachedClient.detail(id: "t-cache-1")
        try check(try cliCallCount() == 6, "Forced refresh bypasses SQLite cache and runs fresh CLI calls")

        let unseenFailed = DeckSession(
            thread: T3Thread(threadId: "err-unseen", projectId: "p", title: "Unseen Err", link: nil,
                             status: "failed", model: nil, providerInstanceId: nil,
                             updatedAt: "2026-12-18T10:00:05Z", pinned: false, settled: false,
                             blockedOnThreadWait: false, pendingRequestCount: 0, archived: false,
                             lastVisitedAt: "2026-12-18T09:50:00Z", lastRunAt: "2026-12-18T10:00:00Z"),
            project: proj
        )
        let seenFailed = DeckSession(
            thread: T3Thread(threadId: "err-seen", projectId: "p", title: "Seen Err", link: nil,
                             status: "failed", model: nil, providerInstanceId: nil,
                             updatedAt: "2026-12-18T10:00:05Z", pinned: false, settled: false,
                             blockedOnThreadWait: false, pendingRequestCount: 0, archived: false,
                             lastVisitedAt: "2026-12-18T10:01:00Z", lastRunAt: "2026-12-18T10:00:00Z"),
            project: proj
        )
        let settledUnvisitedFailed = DeckSession(
            thread: T3Thread(threadId: "err-settled", projectId: "p", title: "Settled Err", link: nil,
                             status: "failed", model: nil, providerInstanceId: nil,
                             updatedAt: "2026-12-18T10:00:05Z", pinned: false, settled: true,
                             blockedOnThreadWait: false, pendingRequestCount: 0, archived: false,
                             lastVisitedAt: "2026-12-18T09:00:00Z", lastRunAt: "2026-12-18T10:00:00Z"),
            project: proj
        )
        var errBoard = SessionBoard()
        errBoard.replace([unseenFailed, seenFailed, settledUnvisitedFailed], favorites: [])
        try check(unseenFailed.hasUnseenError && !seenFailed.hasUnseenError && !settledUnvisitedFailed.hasUnseenError
            && errBoard.errorCount == 1,
            "errorCount counts only currently failed, unsettled sessions not yet visited since failure")

        var seenAmbientEngine = Made90AmbientEngine()
        seenAmbientEngine.observe(sessions: [seenFailed, settledUnvisitedFailed], now: 1.0)
        try check(seenAmbientEngine.activeState(at: 1.0, config: .standard) == .idle,
                  "Already-visited and settled failures do not trigger red ambient lighting")

        var diffEngine = Made90AmbientEngine()
        let firstChanged = diffEngine.observeIfChanged(sessions: [unseenFailed], now: 1.0)
        let repeatChanged = diffEngine.observeIfChanged(sessions: [unseenFailed], now: 1.2)
        let activeBeforeView = diffEngine.activeState(at: 1.2, config: .standard)
        var viewedFailed = unseenFailed
        viewedFailed.thread.lastVisitedAt = "2026-12-18T10:02:00Z"
        let afterViewChanged = diffEngine.observeIfChanged(sessions: [viewedFailed], now: 1.5)
        let activeAfterView = diffEngine.activeState(at: 1.5, config: .standard)
        try check(firstChanged && !repeatChanged && activeBeforeView == .error
            && afterViewChanged && activeAfterView == .idle,
            "observeIfChanged detects lastVisitedAt updates and immediately clears red ambient flash once viewed")

        try execSQL("""
            UPDATE orchestration_v2_projection_threads
            SET payload_json = '{"lastVisitedAt":"2026-12-18T00:05:00.000Z"}'
            WHERE thread_id = 't-cache-1';
        """)
        let callsBeforeVisit = try cliCallCount()
        await cachedClient.prepareRefresh(force: false)
        let enriched = try await cachedClient.list(project: cachedProj)
        try check(try cliCallCount() == callsBeforeVisit
            && enriched.first?.lastVisitedAt == "2026-12-18T00:05:00.000Z"
            && enriched.first?.lastRunAt == "2026-12-18T00:00:01Z",
            "Viewing a thread in SQLite refreshes lastVisitedAt on cached threads with zero CLI calls")

        let bgWaiting = DeckSession(
            thread: T3Thread(threadId: "bg-wait", projectId: "p", title: "BG Task Wait", link: nil,
                             status: "waiting", model: nil, providerInstanceId: nil,
                             updatedAt: "2026-12-18T10:00:00Z", pinned: false, settled: false,
                             blockedOnThreadWait: false, pendingRequestCount: 0, archived: false,
                             waitingForInput: false,
                             pendingBackgroundTasks: [T3BackgroundTask(taskId: "t1", kind: "command", needsUserAction: nil)]),
            project: proj
        )
        let threadBlockedWait = DeckSession(
            thread: T3Thread(threadId: "thread-wait", projectId: "p", title: "Thread Wait", link: nil,
                             status: "waiting", model: nil, providerInstanceId: nil,
                             updatedAt: "2026-12-18T10:00:00Z", pinned: false, settled: false,
                             blockedOnThreadWait: true, pendingRequestCount: 0, archived: false,
                             waitingForInput: false, pendingBackgroundTasks: []),
            project: proj
        )
        let completedWithBg = DeckSession(
            thread: T3Thread(threadId: "done-bg", projectId: "p", title: "Done + BG", link: nil,
                             status: "completed", model: nil, providerInstanceId: nil,
                             updatedAt: "2026-12-18T10:00:00Z", pinned: false, settled: false,
                             blockedOnThreadWait: false, pendingRequestCount: 0, archived: false,
                             waitingForInput: false,
                             pendingBackgroundTasks: [T3BackgroundTask(taskId: "t2", kind: "subagent", needsUserAction: false)]),
            project: proj
        )
        let realUserWait = DeckSession(
            thread: T3Thread(threadId: "user-wait", projectId: "p", title: "Needs Input", link: nil,
                             status: "running", model: nil, providerInstanceId: nil,
                             updatedAt: "2026-12-18T10:00:00Z", pinned: false, settled: false,
                             blockedOnThreadWait: false, pendingRequestCount: nil, archived: false,
                             waitingForInput: true, pendingBackgroundTasks: []),
            project: proj
        )
        let bgNeedsUser = DeckSession(
            thread: T3Thread(threadId: "bg-user", projectId: "p", title: "Subagent Needs User", link: nil,
                             status: "waiting", model: nil, providerInstanceId: nil,
                             updatedAt: "2026-12-18T10:00:00Z", pinned: false, settled: false,
                             blockedOnThreadWait: false, pendingRequestCount: 0, archived: false,
                             waitingForInput: false,
                             pendingBackgroundTasks: [T3BackgroundTask(taskId: "t3", kind: "subagent", needsUserAction: true)]),
            project: proj
        )
        try check(bgWaiting.state == .running
            && threadBlockedWait.state == .running
            && completedWithBg.state == .running
            && realUserWait.state == .waiting
            && bgNeedsUser.state == .waiting,
            "Background task / thread waits stay running (blue); only user input/approval requests trigger waiting (yellow)")

        var bgAmbient = Made90AmbientEngine()
        bgAmbient.observe(sessions: [bgWaiting, threadBlockedWait], now: 1.0)
        try check(bgAmbient.activeState(at: 1.0, config: .standard) == .running,
                  "Ambient lighting shows running (blue) instead of waiting (yellow) while waiting on background tasks")
    }

    @MainActor
    private func testInteractionFlows(dir: URL) async throws {
        let projA = DeckProject(path: dir.appendingPathComponent("ux-a").path)
        let projB = DeckProject(path: dir.appendingPathComponent("ux-b").path)
        try FileManager.default.createDirectory(atPath: projA.path, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: projB.path, withIntermediateDirectories: true)

        let failedUnseen = T3Thread(threadId: "err-1", projectId: "a", title: "Failed Unseen", link: nil, status: "failed", model: "m", providerInstanceId: nil, updatedAt: "2026-12-18T08:00:00Z", pinned: false, settled: false, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false, lastVisitedAt: "2026-12-18T07:00:00Z", lastRunAt: "2026-12-18T08:00:00Z")
        let waitTwo = T3Thread(threadId: "wait-2", projectId: "a", title: "Wait Two", link: nil, status: "running", model: "m", providerInstanceId: nil, updatedAt: "2026-12-18T09:00:00Z", pinned: false, settled: nil, blockedOnThreadWait: false, pendingRequestCount: 2, archived: false)
        let waitOne = T3Thread(threadId: "wait-1", projectId: "b", title: "Wait One", link: nil, status: "running", model: "m", providerInstanceId: nil, updatedAt: "2026-12-18T10:00:00Z", pinned: false, settled: nil, blockedOnThreadWait: false, pendingRequestCount: 1, archived: false)
        let runA = T3Thread(threadId: "run-1", projectId: "a", title: "Run One", link: nil, status: "running", model: "m", providerInstanceId: nil, updatedAt: "2026-12-18T10:05:00Z", pinned: false, settled: nil, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false)
        let runB = T3Thread(threadId: "run-2", projectId: "b", title: "Run Two", link: nil, status: "running", model: "m", providerInstanceId: nil, updatedAt: "2026-12-18T10:06:00Z", pinned: false, settled: nil, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false)

        let client = InteractionFlowFake(projects: [projA, projB], rows: [projA.id: [failedUnseen, waitTwo, runA], projB.id: [waitOne, runB]])
        let store = DeckStore(client: client, persistence: PreferenceStore(url: dir.appendingPathComponent("ux-prefs.json")), defaultProject: nil)
        await store.refresh(force: true)

        try check(store.attentionSessions.map(\.id) == ["err-1", "wait-2", "wait-1"], "Attention queue prioritizes unseen errors ahead of higher-pending waiting sessions")
        store.filter = projA.id
        store.selectSession("run-1")
        let firstWait = store.selectNextSession(matching: { !$0.stale && $0.state == .waiting })
        let secondWait = store.selectNextSession(matching: { !$0.stale && $0.state == .waiting })
        let wrappedWait = store.selectNextSession(matching: { !$0.stale && $0.state == .waiting })
        try check(firstWait?.id == "wait-1" && store.filter == nil && secondWait?.id == "wait-2" && wrappedWait?.id == "wait-1", "Telemetry counter jump cycles across waiting sessions and clears restrictive project filter")

        var boardUpdateCount = 0
        store.didUpdate = { boardUpdateCount += 1 }
        if let errSession = store.sessions.first(where: { $0.id == "err-1" }) {
            store.toggleFavorite(errSession)
        }
        try check(store.slots[0]?.id == "err-1" && boardUpdateCount == 1,
                  "Toggling favorite immediately re-sorts board under liveSlotOrder and notifies listeners")
        _ = store.edit(.followSlot(-1))
        try check(boardUpdateCount == 2 && store.frame.ambient == nil,
                  "Changing followSlot publishes a board update immediately")

        let popover = PopoverInteractionModel()
        let initialParts = popover.partitionSessions(in: store)
        try check(initialParts.attention.map(\.id) == ["err-1", "wait-2", "wait-1"]
            && !initialParts.secondary.contains(where: { $0.id == "err-1" || $0.id == "wait-2" || $0.id == "wait-1" }),
            "PopoverInteractionModel partitions attention and secondary sessions without duplicates")
        popover.selectedProjectID = UUID()
        try check(popover.effectiveProjectID(in: store) == nil && popover.visibleSessions(in: store).count == 5,
                  "PopoverInteractionModel falls back gracefully when selectedProjectID no longer exists")
        popover.selectedProjectID = projA.id
        popover.toggleFilter(.running)
        popover.toggleQuickCommands(for: "run-1")
        try check(popover.handleEscape() && popover.quickCommandSessionID == nil && popover.filter == .running,
                  "First Escape in popover dismisses quick-command drawer only")
        try check(popover.handleEscape() && popover.filter == .all && popover.selectedProjectID == nil,
                  "Second Escape in popover resets active filters")
        try check(!popover.handleEscape(), "Third Escape signals popover dismissal")
        popover.moveFocus(by: 1, store: store)
        let firstFocus = popover.focusedSessionID
        popover.moveFocus(by: -1, store: store)
        let wrappedFocus = popover.focusedSessionID
        try check(firstFocus == "err-1" && wrappedFocus == popover.visibleSessions(in: store).last?.id,
                  "PopoverInteractionModel keyboard focus wraps cleanly at list boundaries")

        let refNow = DeckSession.parseISO8601("2026-12-18T12:00:00Z")!
        try check(DeckTimeFormatter.shortRelative("2026-12-18T11:59:30Z", now: refNow) == "刚刚"
            && DeckTimeFormatter.shortRelative("2026-12-18T11:45:00Z", now: refNow) == "15m"
            && DeckTimeFormatter.shortRelative("2026-12-18T09:00:00Z", now: refNow) == "3h"
            && DeckTimeFormatter.shortRelative("2026-12-16T12:00:00Z", now: refNow) == "2d"
            && Color(deckHex: "2484FF").deckHex == "2484FF",
            "DeckTimeFormatter formats relative intervals and Color.deckHex round-trips sRGB cleanly")
    }
}

private actor GlobalDiscoveryT3Fake: T3Serving {
    let projects: [DeckProject]
    init(projects: [DeckProject]) { self.projects = projects }
    func listProjects() async -> [DeckProject] { projects }
    func list(project: DeckProject) async throws -> [T3Thread] {
        [T3Thread(threadId: "global-1", projectId: project.id.uuidString, title: "Global Running",
                  link: "https://app.t3.codes/threads/env/global-1", status: "running",
                  model: "test", providerInstanceId: "claudeAgent", updatedAt: "2026-12-18T00:00:00Z",
                  pinned: false, settled: nil, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false)]
    }
    func detail(id: String) async throws -> T3Thread {
        T3Thread(threadId: id, projectId: projects[0].id.uuidString, title: "Global Running",
                 link: "https://app.t3.codes/threads/env/global-1", status: "running",
                 model: "test", providerInstanceId: "claudeAgent", updatedAt: "2026-12-18T00:00:00Z",
                 pinned: false, settled: nil, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false)
    }
    func perform(_ intent: ActionIntent) async throws {}
    func openProject(_ project: DeckProject) async throws {}
}

@MainActor private final class FakeDesktop: T3DesktopControlling {
    var shortcuts: [Int] = []
    var openedThreads: [String] = []
    var activateCount = 0
    var nextShortcutWarning: String?
    func activateAndSelectShortcut(_ slotNumber: Int) async -> String? { shortcuts.append(slotNumber); return nextShortcutWarning }
    func openThread(_ session: DeckSession) async -> Bool { openedThreads.append(session.id); return true }
    func activateApp() async -> Bool { activateCount += 1; return true }
}

private actor SlotBindingT3Fake: T3Serving {
    let activePath: String
    private(set) var openedProjects: [String] = []
    init(activePath: String) { self.activePath = activePath }
    func list(project: DeckProject) async throws -> [T3Thread] {
        guard project.path == activePath else {
            return [T3Thread(threadId: "thread:subagent:internal-1", projectId: "projB", title: "Subagent",
                             link: "https://app.t3.codes/threads/env/thread:subagent:internal-1", status: "running",
                             model: "test", providerInstanceId: "claudeAgent", updatedAt: "2026-12-18T00:00:00Z",
                             pinned: false, settled: nil, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false)]
        }
        return [T3Thread(threadId: "projA-thread", projectId: "projA", title: "Active A",
                         link: "https://app.t3.codes/threads/env/projA-thread", status: "running",
                         model: "test", providerInstanceId: "claudeAgent", updatedAt: "2026-12-18T00:00:00Z",
                         pinned: false, settled: nil, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false)]
    }
    func detail(id: String) async throws -> T3Thread {
        T3Thread(threadId: id, projectId: "projA", title: "Active A",
                 link: "https://app.t3.codes/threads/env/projA-thread", status: "running",
                 model: "test", providerInstanceId: "claudeAgent", updatedAt: "2026-12-18T00:00:00Z",
                 pinned: false, settled: nil, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false)
    }
    func perform(_ intent: ActionIntent) async throws {}
    func openProject(_ project: DeckProject) async throws { openedProjects.append(project.path) }
}

private actor MergeAndWindowSyncFake: T3Serving {
    private var active = 0
    private(set) var peak = 0
    private var slowInFlight = false
    private(set) var laterStartedWhileSlowInFlight = false

    func list(project: DeckProject) async throws -> [T3Thread] {
        var list: [T3Thread] = (0..<6).map { i in
            T3Thread(threadId: "old-\(i)", projectId: "project", title: "Old \(i)", link: nil, status: "completed", model: "m", providerInstanceId: nil, updatedAt: "2026-12-18T00:0\(i):00Z", pinned: false, settled: true, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false)
        }
        var fresh = T3Thread(threadId: "fresh-run", projectId: "project", title: "Fresh", link: nil, status: "running", model: "m", providerInstanceId: nil, updatedAt: "2026-12-18T10:00:00Z", pinned: false, settled: false, blockedOnThreadWait: false, pendingRequestCount: nil, archived: false)
        fresh.lastVisitedAt = "2026-12-18T09:00:00Z"
        fresh.lastRunAt = "2026-12-18T10:00:00Z"
        list.append(fresh)
        for j in 0..<6 {
            list.append(T3Thread(threadId: "bg-\(j)", projectId: "project", title: "BG \(j)", link: nil, status: "running", model: "m", providerInstanceId: nil, updatedAt: "2026-12-18T01:0\(j):00Z", pinned: false, settled: false, blockedOnThreadWait: false, pendingRequestCount: nil, archived: false))
        }
        return list
    }

    func detail(id: String) async throws -> T3Thread {
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        if id == "fresh-run" {
            slowInFlight = true
            defer { slowInFlight = false }
            try await Task.sleep(for: .milliseconds(80))
            return T3Thread(threadId: id, projectId: "project", title: "Fresh", link: nil, status: "running", model: "m", providerInstanceId: nil, updatedAt: "2026-12-18T10:00:00Z", pinned: false, settled: false, blockedOnThreadWait: false, pendingRequestCount: 2, archived: false)
        }
        if id.hasPrefix("bg-"), slowInFlight {
            laterStartedWhileSlowInFlight = true
        }
        try await Task.sleep(for: .milliseconds(3))
        return T3Thread(threadId: id, projectId: "project", title: id, link: nil, status: "running", model: "m", providerInstanceId: nil, updatedAt: "2026-12-18T01:00:00Z", pinned: false, settled: false, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false)
    }

    func perform(_ intent: ActionIntent) async throws {}
    func openProject(_ project: DeckProject) async throws {}
}

private actor SyncFake: T3Serving {
    private var calls: [String] = []
    private var active = 0
    private(set) var peak = 0
    func takeCalls() -> [String] { defer { calls = [] }; return calls }
    func list(project: DeckProject) async throws -> [T3Thread] { (0..<20).map { thread(String(format: "%02d", $0), status: "running") } }
    func detail(id: String) async throws -> T3Thread {
        calls.append(id); active += 1; peak = max(peak, active)
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(5))
        return thread(id == "00" ? "wrong" : id, status: "running", pending: 0)
    }
    func perform(_ intent: ActionIntent) async throws {}
    func openProject(_ project: DeckProject) async throws {}
}

private actor FakeT3: T3Serving {
    var sent: [ActionIntent] = []
    var fails = false
    func failReads() { fails = true }
    func list(project: DeckProject) async throws -> [T3Thread] {
        if fails { throw Failure(description: "Offline") }
        return [thread("a", status: "running"), thread("b", status: "completed")]
    }
    func detail(id: String) async throws -> T3Thread { thread(id, status: id == "a" ? "running" : "completed", pending: 0) }
    func perform(_ intent: ActionIntent) async throws { sent.append(intent) }
    func openProject(_ project: DeckProject) async throws {}
}

private actor InteractionFlowFake: T3Serving {
    let projects: [DeckProject]
    let rows: [UUID: [T3Thread]]
    init(projects: [DeckProject], rows: [UUID: [T3Thread]]) { self.projects = projects; self.rows = rows }
    func listProjects() async -> [DeckProject] { projects }
    func list(project: DeckProject) async throws -> [T3Thread] { rows[project.id] ?? [] }
    func detail(id: String) async throws -> T3Thread {
        for group in rows.values {
            if let found = group.first(where: { $0.id == id }) { return found }
        }
        throw Failure(description: "missing")
    }
    func perform(_ intent: ActionIntent) async throws {}
    func openProject(_ project: DeckProject) async throws {}
}
