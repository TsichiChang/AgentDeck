import Combine
import Foundation
import SQLite3
import SwiftUI

private func thread(_ id: String, status: String, pending: Int? = nil) -> T3Thread {
    T3Thread(threadId: id, projectId: "project", title: "Thread \(id)", link: nil, status: status, model: "test-model", providerInstanceId: nil, updatedAt: "2026-01-01T00:00:00Z", pinned: false, settled: nil, blockedOnThreadWait: false, pendingRequestCount: pending, archived: false)
}

private struct Failure: Error, CustomStringConvertible { let description: String }
private func check(_ condition: Bool, _ description: String) throws {
    guard condition else { throw Failure(description: description) }
    print("PASS: \(description)")
}

@main struct AgentDeckTests {
    @MainActor static func main() async {
        do { try await run(); print("All checks passed.") }
        catch { print("FAIL: \(error)"); exit(1) }
    }
    @MainActor static func run() async throws {
        let project = DeckProject(path: "/tmp/project")
        try check(DeckSession(thread: thread("a", status: "running", pending: 1), project: project).state == .waiting, "Pending requests override running state")
        try check(DeckSession(thread: thread("b", status: "unrecognized"), project: project).state == .unknown, "Unrecognized status remains unknown")
        var sessions = [DeckSession(thread: thread("a", status: "running"), project: project), DeckSession(thread: thread("b", status: "completed"), project: project)]
        var board = SessionBoard(); board.replace(sessions, favorites: [])
        try check(board.slots.compactMap { $0?.id } == ["a", "b"], "Initial running session ordered first")
        sessions[1].thread = thread("b", status: "running", pending: 1)
        board.selectSlot(1); board.replace(sessions, favorites: [])
        try check(board.slots.compactMap { $0?.id } == ["a", "b"] && board.selection?.id == "b", "Poll preserves physical slots and selection")
        board.prioritize(favorites: []); try check(board.slots.compactMap { $0?.id } == ["b", "a"], "Explicit priority promotes waiting session")
        board.prioritize(favorites: ["a"]); try check(board.slots.compactMap { $0?.id } == ["a", "b"], "Favorite takes priority")
        let second = DeckProject(path: "/tmp/b")
        sessions = (0..<8).map { i in DeckSession(thread: thread("\(i)", status: "running"), project: i < 5 ? project : second) }
        board.replace(sessions, favorites: [])
        try check(board.slots.compactMap { $0 }.count == 6, "Six visible slots")
        board.movePage(1); try check(board.slots.compactMap { $0 }.count == 2 && board.selection != nil, "Overflow appears on page two with valid selection")
        board.setFilter(project.id); try check(board.slots.compactMap { $0 }.count == 5 && board.page == 0, "Project filter resets page")
        board.removeProject(project.id); try check(board.filter == nil && board.slots.compactMap { $0 }.count == 3, "Removing filtered project resets board")
        var cached = sessions[0]; cached.stale = true
        board.replace([cached, sessions[0]], favorites: [])
        try check(board.sessions.count == 1 && board.selection?.stale == false, "Duplicate cached data cannot shadow fresh session")
        board.replace([cached], favorites: [])
        try check(board.frame(follow: 0, colors: [:]).slots[0].state == "unknown", "Stale cached session emits unknown light")
        let frame = DeckFrame.make([sessions[0], nil], follow: 0, colors: ["running": "010203"])
        try check(frame.slots[0].color == "010203" && frame.ambient == "010203", "Custom color and ambient follow")
        try check(DeckFrame.make([sessions[0]], follow: -1, colors: [:]).ambient == nil, "Ambient can be disabled")
        let lightReports = try Made90LightingPreview.reports(for: frame, zone: .ambientOnly)
        let hex = { (data: Data) in data.map { String(format: "%02x", $0) }.joined() }
        try check(lightReports.count == 12 && lightReports.allSatisfy { $0.count == 64 }, "MADE90 ambient preview covers 201 lamps in 12 reports")
        try check(hex(lightReports[0]) == "0f8638000100746e0011006100010203010203010203010203010203010203010203010203010203010203010203010203010203010203010203010203010203"
            && hex(lightReports[11]) == "0f862f0001004781010e001c01010203010203010203010203010203010203010203010203010203010203010203010203010203010203000000000000000000", "Ambient boundary reports match independently calculated CRC and payload vectors")
        let wiredTakeover = Made90LightingPreview.takeover(true, target: .wired)
        let wiredRelease = Made90LightingPreview.takeover(false, target: .wired)
        let wiredZones = Made90LightingPreview.setZones(keys: false, ambient: true, target: .wired)
        let wiredAmbient = try Made90LightingPreview.ambientReports(colorHex: "010203", target: .wired)
        let wiredFromFrame = try Made90LightingPreview.reports(for: frame, zone: .ambientOnly, target: .wired)
        try check(wiredTakeover.count == 64 && wiredTakeover[1] == 0x85 && wiredTakeover[4] == 0x00 && wiredTakeover[8] == 0x01
            && wiredRelease[8] == 0x00 && wiredZones[1] == 0x83 && wiredZones[8] == 0x02
            && wiredAmbient == wiredFromFrame && wiredAmbient.allSatisfy { $0[4] == 0x00 },
            "Wired ambient control and RGB packets use target 0x00 and ambient-only zone mask 0x02")
        let realTakeoverAck = Data([0x0f, 0x05, 0x04, 0x00, 0x00, 0x00, 0xc0, 0x84, 0x00, 0x00, 0x00, 0x00] + Array(repeating: UInt8(0), count: 52))
        let realZonesAck = Data([0x0f, 0x03, 0x04, 0x00, 0x00, 0x00, 0xc0, 0x84, 0x00, 0x00, 0x00, 0x00] + Array(repeating: UInt8(0), count: 52))
        let nonLightingPacket = Data([0x08, 0x08, 0x13, 0x00, 0x00, 0x00, 0x1b, 0xe7, 0x01, 0x09, 0x48, 0x12])
        let badAck = Made90LightingPreview.controlPacket(command: 0x05, payload: [0x01, 0x00, 0x00, 0x00], target: .wired)
        try check(Made90LightingPreview.parseAck(realTakeoverAck, command: 0x85, target: .wired) == .ok
            && Made90LightingPreview.parseAck(realTakeoverAck, command: 0x85, target: .wireless24G) == .ignore
            && Made90LightingPreview.parseAck(realZonesAck, command: 0x83, target: .wired) == .ok
            && Made90LightingPreview.parseAck(nonLightingPacket, command: 0x85, target: .wired) == .ignore
            && Made90LightingPreview.parseAck(badAck, command: 0x85, target: .wired) == .rejected(1),
            "MelGeek Raw HID ACK parser validates real wired ACKs, ignores unrelated reports, and reports rejections")
        var followBoard = SessionBoard()
        followBoard.replace([DeckSession(thread: thread("run", status: "running"), project: project),
                             DeckSession(thread: thread("done", status: "completed"), project: project)], favorites: [])
        followBoard.selectSlot(0)
        let followFirst = followBoard.frame(follow: SessionBoard.followSelected, colors: [:]).ambient
        followBoard.selectSlot(1)
        let followSecond = followBoard.frame(follow: SessionBoard.followSelected, colors: [:]).ambient
        try check(followFirst == DeckState.running.hex && followSecond == DeckState.done.hex,
                  "Ambient followSelected tracks the currently selected Agent slot")
        let distinct = DeckFrame(slots: (1...6).map { .init(slot: $0, color: String(format: "%02x0203", $0), state: "running") }, ambient: "070809")
        let full = try Made90LightingPreview.reports(for: distinct, zone: .fullPreview)
        let pixels = full.flatMap { report in Array(report.dropFirst(13).prefix(Int(report[9]) * 3)) }
        let keyIDs = [82, 83, 84, 64, 65, 66]
        try check(full.count == 18 && pixels.count == 298 * 3 && keyIDs.enumerated().allSatisfy { i, id in
            Array(pixels[(id * 3)..<(id * 3 + 3)]) == [UInt8(i + 1), 2, 3]
        } && Array(pixels[291..<294]) == [7, 8, 9] && Array(pixels[0..<3]) == [0, 0, 0], "MADE90 full preview maps six distinct physical keypad lamps and ambient, leaving other keys black")
        do {
            _ = try Made90LightingPreview.reports(for: .init(slots: [.init(slot: 7, color: "FFFFFF", state: "idle")], ambient: nil), zone: .fullPreview)
            throw Failure(description: "Invalid slot accepted by lighting preview")
        } catch Made90LightingPreview.InvalidFrame.slot { print("PASS: Invalid lighting slots rejected") }
        do {
            _ = try Made90LightingPreview.reports(for: .init(slots: [], ambient: "-12345"), zone: .ambientOnly)
            throw Failure(description: "Invalid color accepted by lighting preview")
        } catch Made90LightingPreview.InvalidFrame.color { print("PASS: Invalid lighting colors rejected") }
        let allBytes = Array(UInt8(0)...UInt8(255))
        func referenceCRC16(_ bytes: [UInt8]) -> UInt16 {
            var crc: UInt16 = 0xffff
            for byte in bytes {
                crc ^= UInt16(byte) << 8
                for _ in 0..<8 {
                    crc = (crc & 0x8000) == 0 ? crc << 1 : (crc << 1) ^ 0x1021
                }
            }
            return crc
        }
        let tableCRCAll = allBytes.withUnsafeBytes { Made90LightingPreview.crc16($0) }
        let singleByteMatches = allBytes.allSatisfy { b in
            [b].withUnsafeBytes { Made90LightingPreview.crc16($0) } == referenceCRC16([b])
        }
        let solid = Made90LightingPreview.solidAmbientRGB(hex: "#112233")
        try check(tableCRCAll == referenceCRC16(allBytes) && singleByteMatches
            && solid?.count == 201 * 3 && solid?.prefix(3).elementsEqual([0x11, 0x22, 0x33]) == true
            && solid?.suffix(3).elementsEqual([0x11, 0x22, 0x33]) == true,
            "Table-driven CRC16 matches bit-by-bit reference across all 256 bytes and solidAmbientRGB builds 201-LED buffers")
        var device = Made90Simulator()
        device.receive(frame: frame)
        try check(device.keyDown(.agent(0)) == nil && device.displayedFrame == nil, "Disconnected simulator ignores input and light frames")
        device.connect(frame: frame)
        device.receive(frame: frame)
        try check(device.displayedFrame == frame && device.framesDelivered == 1, "Connect delivers initial lights; identical frames are deduplicated")
        let firstKey = device.keyDown(.agent(0))
        let repeatedKey = device.keyDown(.agent(0))
        device.keyUp(.agent(0))
        let nextKey = device.keyDown(.agent(0))
        try check(firstKey == .slot(0) && repeatedKey == nil && nextKey == .slot(0), "A held Agent key triggers once until released")
        device.keyUp(.agent(0))
        var mapped = true
        for index in 0..<SessionBoard.size {
            mapped = (device.keyDown(.agent(index)) == .slot(index)) && mapped
            device.keyUp(.agent(index))
        }
        for index in DeckCommand.defaults.indices {
            mapped = (device.keyDown(.command(index)) == .command(index)) && mapped
            device.keyUp(.command(index))
        }
        try check(mapped && device.keyDown(.agent(6)) == nil && device.keyDown(.command(-1)) == nil, "All six Agent and seven logical command keys map only valid indices")
        try check(device.keyDown(.previousPage) == .previousPage && device.keyDown(.nextPage) == .nextPage && device.keyDown(.refresh) == .refresh, "Simulated navigation and refresh map to deck inputs")
        let staleFrame = board.frame(follow: 0, colors: [:])
        device.receive(frame: staleFrame)
        try check(device.framesDelivered == 2 && device.displayedFrame?.slots.first?.state == "unknown", "Changed stale state updates simulated lights without reporting success")
        _ = device.keyDown(.agent(0))
        device.disconnect()
        device.receive(frame: frame)
        device.connect(frame: frame)
        try check(device.framesDelivered == 3 && device.displayedFrame == frame && device.keyDown(.agent(0)) == .slot(0), "Reconnect clears held keys and resends a full current light frame")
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
        // Populate 6 older completed sessions first so a newly promoted running session would miss slot 0-5 without autoSort.
        let initialSeed = (0..<6).map { i in
            DeckSession(thread: T3Thread(threadId: "old-\(i)", projectId: "project", title: "Old \(i)", link: nil, status: "completed", model: "m", providerInstanceId: nil, updatedAt: "2026-12-18T00:0\(i):00Z", pinned: false, settled: true, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false), project: project)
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
        var disconnected = waiting; disconnected.stale = true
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
        do { _ = try prefsStore.apply(.commandTitle(commandID, "Obsolete"), to: prefs); throw Failure(description: "Obsolete command edited") }
        catch is PreferenceStore.Rejection { try check(true, "Replaced command IDs reject stale edits") }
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
            do { _ = try prefsStore.apply(invalid, to: prefs); throw Failure(description: "Invalid setting accepted") }
            catch is PreferenceStore.Rejection {}
        }
        try check(prefsStore.load(defaultProject: nil).value.followSlot == 3, "Invalid settings cannot modify persisted preferences")
        let broken = PreferenceStore(url: dir.appendingPathComponent("broken.json"))
        let malformed = Data("not json".utf8)
        try malformed.write(to: broken.url)
        let fallback = broken.load(defaultProject: nil)
        try check(fallback.warning != nil, "Corrupt preferences report a warning")
        do { _ = try broken.apply(.hotkeys(true), to: fallback.value); throw Failure(description: "Corrupt file overwritten") }
        catch is PreferenceStore.Rejection { let bytes = try Data(contentsOf: broken.url); try check(bytes == malformed, "Corrupt preferences remain intact on edit") }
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
        gate.finish(firstToken); try check(gate.isSending, "Stale completion cannot clear active operation")
        gate.finish(secondToken)
        try gate.prepareSend(selection: row, prompt: "removed")
        do { _ = try gate.confirm(gate.intent!.id, sessions: [row], projects: []); throw Failure(description: "Removed project accepted") }
        catch is CommandGate.Rejection { try check(gate.intent == nil && !gate.isSending, "Removed project invalidates captured confirmation") }
        let trace = try DeckSignalTrace.decode(Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/made90-logical-v1.json")))
        for invalid in [
            #"{"format":"vendor.hid","events":[]}"#,
            #"{"format":"agentdeck.logical.v1","events":[{"kind":"connect"},{"kind":"down","key":"A7"}]}"#,
            #"{"format":"agentdeck.logical.v1","events":[{"kind":"confirm"}]}"#,
            #"{"format":"agentdeck.hive-keyboard-tester.v1","events":[{"keyCode":"0x4d","status":"press"}]}"#,
            #"{"format":"agentdeck.hive-keyboard-tester.v1","events":[{"keyCode":"0x1e","status":"confirm"}]}"#
        ] {
            do { _ = try DeckSignalTrace.decode(Data(invalid.utf8)); throw Failure(description: "Invalid trace accepted") }
            catch is Failure { throw Failure(description: "Invalid trace accepted") }
            catch {}
        }
        try check(true, "Replay rejects foreign formats, invalid keys and confirmation events before delivery")
        let replayClient = FakeT3()
        let replayStore = DeckStore(client: ReplayReadOnlyT3(base: replayClient), persistence: prefsStore, defaultProject: project.path)
        await replayStore.refresh()
        let steps = await DeckSignalReplay.run(trace, store: replayStore)
        try check(steps.count == 14 && steps.compactMap(\.acceptedInput) == ["A2", "C1", "A1", "refresh"], "One fixture exercises disconnected input, duplicate suppression and reconnect")
        try check(steps[2].selectedSlot == 2 && steps[5].draftPrepared && !steps[7].connected && steps[7].lights == nil && steps[10].selectedSlot == 1 && steps[9].framesDelivered == 2, "Fixture drives selected slots, command draft and complete light frame on reconnect")
        guard let replayIntent = replayStore.intent, case .existing(let replayTarget, _, _) = replayIntent.target else { throw Failure(description: "Missing fixture draft") }
        let replaySent = await replayClient.sent
        try check(replayTarget == "b" && replaySent.isEmpty, "Replayed command targets the original Agent and never sends to T3")
        do { try await ReplayReadOnlyT3(base: replayClient).perform(replayIntent); throw Failure(description: "Read-only replay allowed a write") }
        catch is T3Failure { try check(true, "Replay adapter rejects write operations even with a prepared draft") }
        let testerTrace = try DeckSignalTrace.decode(Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/hive-keyboard-tester-top-row-v1.json")))
        let testerStore = DeckStore(client: ReplayReadOnlyT3(base: SyncFake()), persistence: prefsStore, defaultProject: project.path)
        await testerStore.refresh()
        let testerSteps = await DeckSignalReplay.run(testerTrace, store: testerStore)
        let testerAccepted = testerSteps.filter { $0.acceptedInput != nil }
        try check(testerTrace.sourceFormat == DeckSignalTrace.testerFormat && testerSteps.count == 14 && testerAccepted.compactMap(\.acceptedInput) == (1...6).map { "A\($0)" }, "HIVE UI observation fixture maps six ordinary presses, not releases, to logical inputs")
        try check(testerAccepted.compactMap(\.selectedSlot) == Array(1...6) && testerStore.intent == nil && !testerSteps.last!.connected, "Same HIVE UI observation fixture selects all six populated test slots without drafting or sending")
        try check(testerSteps.allSatisfy { $0.made90AmbientPreviewReportCount == ($0.connected ? 12 : nil) }, "HIVE observation replay feeds offline MADE90 light encoding only while simulated device is connected")
        let codexTrace = try DeckSignalTrace.decode(Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/made90-firmware-codex-synthetic-v1.json")))
        let codexSteps = await DeckSignalReplay.run(codexTrace, store: testerStore)
        let codexAccepted = codexSteps.filter { $0.acceptedInput != nil }
        try check(codexTrace.sourceFormat == DeckSignalTrace.codexCandidateFormat && codexAccepted.compactMap(\.acceptedInput) == (1...6).map { "A\($0)" } && codexAccepted.compactMap(\.selectedSlot) == Array(1...6), "Firmware-derived synthetic Codex JSON selects all six slots by key ID, not active Agent")
        try check(testerStore.intent == nil && codexSteps.allSatisfy { $0.made90AmbientPreviewReportCount == ($0.connected ? 12 : nil) }, "Codex candidate replay remains read-only and produces offline lighting previews")
        for invalid in [#"{"m":"v.oai.hid","p":{"k":"ACT07","act":1}}"#, #"{"m":"v.oai.hid","p":{"k":"AG06","act":1}}"#, #"{"m":"v.oai.hid","p":{"k":"AG00","act":2}}"#, #"{"m":"v.oai.rad","p":{"k":"AG00","act":1}}"#] {
            try check(Made90CodexEvent.decode(Data(invalid.utf8)) == nil, "Reject unrelated or unsupported Codex input")
        }
        try await testCodexWire(project: project, persistence: prefsStore)
        try testHardwareHandshake()
        try testAmbientAnimations(project: project)
        try await testSlotBindingAndActivation(dir: dir)
        try await testGlobalProjectDiscovery(dir: dir)
        try await testPerformanceOptimizations(dir: dir)
        try await testInteractionFlows(dir: dir)
        let freshHardware = DeckPreferences.initial(project: nil)
        try check(!freshHardware.nativeKeyboard && !freshHardware.nativeCommands && !freshHardware.nativeAmbient, "Native HID, command mapping, and ambient light are opt-in")
        let hardwarePrefsStore = PreferenceStore(url: dir.appendingPathComponent("hardware-prefs.json"))
        var hardwarePrefs = try hardwarePrefsStore.apply(.nativeKeyboard(true), to: freshHardware)
        hardwarePrefs = try hardwarePrefsStore.apply(.nativeCommands(true), to: hardwarePrefs)
        hardwarePrefs = try hardwarePrefsStore.apply(.nativeAmbient(true), to: hardwarePrefs)
        _ = try hardwarePrefsStore.apply(.followSlot(SessionBoard.followSelected), to: hardwarePrefs)
        let reloadedHardware = hardwarePrefsStore.load(defaultProject: nil).value
        try check(reloadedHardware.nativeKeyboard && reloadedHardware.nativeCommands && reloadedHardware.nativeAmbient && reloadedHardware.followSlot == SessionBoard.followSelected, "Native HID, ambient light, and followSelected opt-ins persist")

        // HIDCloseTracker: overlapping close counting, prompt async wakeup, and bounded timeout
        let tracker = HIDCloseTracker()
        tracker.beginClose()
        tracker.beginClose()
        let firstDone = tracker.finishClose()
        try check(!firstDone && tracker.isClosing, "HIDCloseTracker stays closing until all overlapping closes finish")
        let waitTask = Task { await tracker.waitUntilClosed(timeout: .seconds(1)) }
        try await Task.sleep(for: .milliseconds(15))
        let secondDone = tracker.finishClose()
        let waitedResult = await waitTask.value
        try check(secondDone && !tracker.isClosing && waitedResult, "HIDCloseTracker wakes waiters immediately when final close finishes")
        tracker.beginClose()
        let timedOutResult = await tracker.waitUntilClosed(timeout: .milliseconds(25))
        _ = tracker.finishClose()
        try check(!timedOutResult, "HIDCloseTracker returns false cleanly on timeout without hanging")
        let client = FakeT3()
        let store = DeckStore(client: client, persistence: prefsStore, defaultProject: project.path)
        await store.refresh()
        var connectedDevice = Made90Simulator()
        connectedDevice.connect(frame: store.frame)
        guard let selectInput = connectedDevice.keyDown(.agent(0)), let commandInput = connectedDevice.keyDown(.command(0)) else { throw Failure(description: "Simulator did not map input") }
        store.input(selectInput); store.input(commandInput)
        connectedDevice.keyUp(.agent(0)); connectedDevice.keyUp(.command(0))
        guard let intent = store.intent else { throw Failure(description: "No intent") }
        let beforeConfirmation = await client.sent
        try check(beforeConfirmation.isEmpty && intent.prompt == store.preferences.commands[0].prompt, "Simulated command input prepares a draft without sending")
        store.input(.slot(1)); store.confirm(intent)
        for _ in 0..<50 where store.isSending { try await Task.sleep(for: .milliseconds(20)) }
        let sent = await client.sent
        try check(sent.count == 1, "Only one explicitly confirmed command is sent")
        if case .existing(let id, _, _) = sent[0].target { try check(id == "a", "Selection change cannot retarget confirmation") }
        else { throw Failure(description: "Wrong target") }
        await client.failReads()
        await store.refresh()
        try check(store.sessions.allSatisfy(\.stale), "Read failure marks cached sessions stale")
        connectedDevice.receive(frame: store.frame)
        try check(connectedDevice.displayedFrame?.slots.filter { $0.state == "unknown" }.count == store.sessions.count, "T3 read failure propagates unknown lights to the connected simulator")
        if let input = connectedDevice.keyDown(.command(0)) { store.input(input) }
        try check(store.intent == nil, "Stale session cannot prepare a command through simulated key input")
        // Exercise the real Process adapter with an inert executable, never the real T3 writer.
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
        try await Task.sleep(for: .milliseconds(100)); readTask.cancel()
        do { _ = try await readTask.value; throw Failure(description: "Canceled process returned success") }
        catch is CancellationError { try check(Date().timeIntervalSince(started) < 2, "CLI cancellation terminates an in-flight read promptly") }

        let stubbornCLI = dir.appendingPathComponent("stubborn-t3")
        try Data("#!/bin/sh\ntrap '' TERM\n/bin/sleep 10\n".utf8).write(to: stubbornCLI)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stubbornCLI.path)
        let stubbornStart = Date()
        let stubbornTask = Task { try await T3Client(executable: stubbornCLI.path).list(project: project) }
        try await Task.sleep(for: .milliseconds(100)); stubbornTask.cancel()
        do { _ = try await stubbornTask.value; throw Failure(description: "Stubborn canceled process returned success") }
        catch is CancellationError {
            try check(Date().timeIntervalSince(stubbornStart) < 1.5,
                      "CLI cancellation escalates to SIGKILL when a subprocess ignores SIGTERM")
        }
    }

    private static func testHardwareHandshake() throws {
        for (vendor, product, manufacturer, name, collection, accepted) in [
            (0x3854, 0x0303, "MelGeek", "MADE90 PW-2.4G", true, true),
            (0x0416, 1, "MelGeek", "MelGeek Made 90", true, true),
            (0x303a, 0x8360, "MelGeek", "MADE90 PW-USB", true, true),
            (0x303a, 0x8360, "Work Louder", "Codex Micro", true, false),
            (0x303a, 0x8360, "Work Louder", "MADE90", true, false),
            (0x303a, 0x8360, "", "MADE90", true, false),
            (0x303a, 0x9999, "MelGeek", "MADE90 PW-USB", true, false),
            (0x3854, 0x0303, "MelGeek", "MADE90", false, false),
            (0x3854, 0x0303, "MelGeek", "MADE900", true, false),
            (0x3854, 0x0303, "MelGeek", "other MelGeek keyboard", true, false)
        ] {
            let identity = Made90HardwareIdentity(vendorID: vendor, productID: product, manufacturer: manufacturer, product: name, hasCodexCollection: collection)
            try check(identity.matches == accepted, "Device identity requires MADE90 name, vendor and Codex collection: \(name) [\(manufacturer)]")
        }
        for (vendor, product, manufacturer, name, collection, accepted, expectedTarget) in [
            (0x303a, 0x8360, "MelGeek", "MADE90 PW-USB", true, true, Made90LightingPreview.Target.wired),
            (0x3854, 0x0303, "MelGeek", "MADE90 PW-2.4G", true, true, Made90LightingPreview.Target.wireless24G),
            (0x303a, 0x8360, "Work Louder", "Codex Micro", true, false, Made90LightingPreview.Target.wired),
            (0x303a, 0x8360, "MelGeek", "MADE90 PW-USB", false, false, Made90LightingPreview.Target.wired)
        ] {
            let ambientID = Made90AmbientIdentity(vendorID: vendor, productID: product, manufacturer: manufacturer, product: name, hasRawLightingCollection: collection)
            try check(ambientID.matches == accepted && ambientID.target == expectedTarget, "Ambient identity matches MADE90 Raw HID and resolves target: \(name)")
        }
        let frame = DeckFrame.make(Array(repeating: nil, count: 6), follow: 0, colors: [:])
        let now = ContinuousClock.now
        var link = Made90HardwareSession()
        func packet(_ text: String, _ layout: Made90CodexWire.Layout = .prefixed) throws -> Data {
            try Made90CodexWire.encode(Data(text.utf8), layout: layout)[0]
        }
        func validateProbe(_ reports: [Data], layout: Made90CodexWire.Layout, nonce: Int) throws {
            var decoder = Made90CodexWire()
            let messages = try reports.flatMap { try decoder.feed(reportID: 6, bytes: $0, layout: layout) }
            guard messages.count == 1, let query = try JSONSerialization.jsonObject(with: messages[0]) as? [String: Any] else {
                throw Failure(description: "Invalid device handshake probe")
            }
            try check(Set(query.keys) == ["m", "id"] && query["m"] as? String == "sys.version" && query["id"] as? Int == nonce, "Handshake sends only a correlated read-only query using \(layout.rawValue) layout")
        }
        try validateProbe(link.start(preferredLayout: .bare, nonce: 10, now: now), layout: .bare, nonce: 10)
        let key = try packet(#"{"m":"v.oai.hid","p":{"k":"AG02","act":1}}"#)
        for untrusted in [key, try packet(#"{"id":10,"result":"0.4.1"}"#), try packet(#"{"id":99,"result":"0.4.1-made90"}"#)] {
            let result = try link.receive(reportID: 6, bytes: untrusted, frame: frame, now: now)
            try check(link.state == .probing && result.inputs.isEmpty && result.reports.isEmpty, "Input, wrong version and unrelated replies do not unlock output or key routing")
        }
        try check(link.lastReportedVersion == "0.4.1" && link.version == nil, "Correlated incompatible version is available only as diagnostic metadata")
        let fallbackTime = now.advanced(by: .seconds(2))
        let late = try link.receive(reportID: 6, bytes: packet(#"{"id":10,"result":"0.4.1-made90"}"#), frame: frame, now: fallbackTime)
        try check(link.state == .probing && late.reports.isEmpty, "Expired reply does not unlock the device")
        try validateProbe(link.tick(now: fallbackTime, frame: frame), layout: .prefixed, nonce: 11)
        let stale = try link.receive(reportID: 6, bytes: packet(#"{"id":10,"result":"0.4.1-made90"}"#), frame: frame, now: fallbackTime)
        try check(stale.reports.isEmpty && link.state == .probing, "Fallback rejects stale replies from the first layout")
        let confirmed = try link.receive(reportID: 6, bytes: packet(#"{"id":11,"result":"0.4.1-made90"}"#, .bare), frame: frame, now: fallbackTime)
        var display = Made90CodexLocalDisplay()
        try display.receive(confirmed.reports, layout: .prefixed)
        try check(link.state == .ready && display.entries.count == 6, "Correlated MADE90 version unlocks six status lights using independently selected write layout")
        let press = try link.receive(reportID: 6, bytes: key, frame: frame)
        let repeatPress = try link.receive(reportID: 6, bytes: key, frame: frame)
        try check(press.inputs == [.slot(2)] && repeatPress.inputs.isEmpty, "Verified session routes Agent input and deduplicates held keys")
        link.disconnect()
        let unplugged = try link.receive(reportID: 6, bytes: key, frame: frame)
        try check(unplugged.inputs.isEmpty && link.version == nil, "Unplugging removes the verified session")
        _ = try link.start(preferredLayout: .bare, nonce: 20, now: now)
        _ = try link.tick(now: fallbackTime, frame: frame)
        let timeout = try link.tick(now: now.advanced(by: .seconds(4)), frame: frame)
        try check(link.state == .failed && timeout.isEmpty, "Missing version stops after two read-only attempts without enabling lights")
        let arrivalFrame = DeckFrame(slots: ["FF0000", "00FF00", "0000FF", "FFFF00", "FF00FF", "00FFFF"].enumerated().map {
            DeckFrame.Light(slot: $0 + 1, color: $1, state: "idle")
        }, ambient: nil)
        try check((try Made90CodexStatus.message(for: arrivalFrame)).count > 0 && DeckFrame.rgbValue("#FF0000") == 0xFF0000, "Arrival check colors and optional leading # encode cleanly")
        // Arrival checks use the same gate and input decoder, but must never
        // emit state-color messages (even on frame change or reconnect).
        for nonce in [30, 40] {
            try validateProbe(link.start(preferredLayout: .bare, nonce: nonce, now: now, statusLights: false), layout: .bare, nonce: nonce)
            let reply = try packet("{\"id\":\(nonce),\"result\":\"0.4.1-made90\"}")
            let confirmed = try link.receive(reportID: 6, bytes: reply, frame: arrivalFrame, now: now)
            try check(link.state == .ready && confirmed.reports.isEmpty, "Read-only check verifies version without lighting output")
            var changed = frame
            changed.slots[0] = DeckFrame.Light(slot: 1, color: "#FF0000", state: "running")
            let updates = try link.tick(now: fallbackTime, frame: changed)
            try check(updates.isEmpty, "Read-only check suppresses changed status colors")
            for index in 0..<6 {
                let down = try packet("{\"m\":\"v.oai.hid\",\"p\":{\"k\":\"AG0\(index)\",\"act\":1}}")
                let up = try packet("{\"m\":\"v.oai.hid\",\"p\":{\"k\":\"AG0\(index)\",\"act\":0}}")
                for _ in 0..<2 {
                    let pressed = try link.receive(reportID: 6, bytes: down, frame: changed)
                    let held = try link.receive(reportID: 6, bytes: down, frame: changed)
                    let released = try link.receive(reportID: 6, bytes: up, frame: changed)
                    try check(pressed.inputs == [.slot(index)] && held.inputs.isEmpty && released.inputs.isEmpty && pressed.reports.isEmpty && held.reports.isEmpty && released.reports.isEmpty, "Read-only check accepts each press-release cycle exactly once and never writes lights")
                }
            }
            link.disconnect()
        }
    }

    @MainActor private static func testCodexWire(project: DeckProject, persistence: PreferenceStore) async throws {
        let input = Data(#"{"m":"v.oai.hid","p":{"k":"AG02","act":1,"ag":0}}"#.utf8)
        for layout in [Made90CodexWire.Layout.bare, .prefixed] {
            let reports = try Made90CodexWire.encode(input, layout: layout)
            let prefix: [UInt8] = layout == .prefixed ? [6, 2] : [2]
            try check(reports.count == 1 && Array(reports[0].prefix(prefix.count)) == prefix && reports[0].count == (layout == .prefixed ? 64 : 63), "Wire layout matches reference framing: \(layout.rawValue)")
            var decoder = Made90CodexWire()
            let body = try decoder.feed(reportID: 6, bytes: reports[0], layout: layout)
            try check(body == [input] && !decoder.hasPartialMessage, "Reference layout round trips compact notification")
            // Boundary where CR and LF fall into separate reports.
            let large = Data(repeating: 0x41, count: 60)
            let pieces = try Made90CodexWire.encode(large, layout: layout)
            let first = try decoder.feed(reportID: 6, bytes: pieces[0], layout: layout)
            try check(first.isEmpty && decoder.hasPartialMessage, "Partial CRLF never emits premature input")
            let second = try decoder.feed(reportID: 6, bytes: pieces[1], layout: layout)
            try check(second == [large] && !decoder.hasPartialMessage, "Split delimiter reassembles correctly")
            let max = Data(repeating: 0x41, count: Made90CodexWire.maxMessageSize)
            var result: [Data] = []
            for report in try Made90CodexWire.encode(max, layout: layout) {
                result += try decoder.feed(reportID: 6, bytes: report, layout: layout)
            }
            try check(result == [max], "Maximum supported message round trips")
            // Missing delimiter is bounded independently of input validity.
            let unterminated = pieces[0].prefix(layout == .prefixed ? 3 : 2) + Data(repeating: 0x41, count: 61)
            do {
                for _ in 0..<70 { _ = try decoder.feed(reportID: 6, bytes: unterminated, layout: layout) }
                throw Failure(description: "Unbounded wire message accepted")
            } catch Made90CodexWire.WireError.messageTooLarge {
                try check(!decoder.hasPartialMessage, "Oversized partial message resets decoder")
            }
            let recovered = try decoder.feed(reportID: 6, bytes: reports[0], layout: layout)
            try check(recovered == [input], "Valid input recovers after oversize")
            let two = Data("{}\r\n[]\r\n".utf8)
            let packed = Data(prefix + [UInt8(two.count)]) + two + Data(repeating: 0, count: 61 - two.count)
            let decoded = try decoder.feed(reportID: 6, bytes: packed, layout: layout)
            try check(decoded == [Data("{}".utf8), Data("[]".utf8)], "Multiple delimited messages in one HID report are separated")
            let lfOnly = Data(#"{"result":"0.4.1-made90","id":77801}"#.utf8) + Data([10])
            let lfPacked = Data(prefix + [UInt8(lfOnly.count)]) + lfOnly + Data(repeating: 0, count: 61 - lfOnly.count)
            let lfDecoded = try decoder.feed(reportID: 6, bytes: lfPacked, layout: layout)
            try check(lfDecoded == [Data(#"{"result":"0.4.1-made90","id":77801}"#.utf8)] && !decoder.hasPartialMessage, "LF-only firmware replies decode without waiting for CRLF")
            _ = try decoder.feed(reportID: 6, bytes: pieces[0], layout: layout)
            do {
                _ = try decoder.feed(reportID: 6, bytes: Data([2, 62]), layout: layout)
                throw Failure(description: "Short report accepted")
            } catch Made90CodexWire.WireError.invalidReport {
                try check(!decoder.hasPartialMessage, "Malformed report clears incomplete stream")
            }
        }
        let fake = CodexRuntimeFake()
        let store = DeckStore(client: ReplayReadOnlyT3(base: fake), persistence: persistence, defaultProject: project.path)
        await store.refresh()
        let providers = Set(store.sessions.compactMap { $0.thread.providerInstanceId })
        try check(providers == ["claudeAgent", "pi"] && store.sessions.count == 6, "Mixed Claude Code and Pi sessions populate six T3 slots")
        let scenario = try Made90CodexScenario.decode(Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/made90-codex-wire-synthetic-v1.json")))
        let steps = try await Made90CodexReplay.run(scenario, store: store)
        let accepted = steps.flatMap(\.acceptedInputs)
        try check(accepted == ["A1", "A2", "A3", "A4", "A5", "A6", "A1", "A1", "A6"], "Raw report fixture selects all six slots, suppresses repeats, and recovers after reconnect")
        try check(steps.filter(\.rejectedReport).count == 1 && steps.contains(where: \.partialMessage), "Malformed report rejected, split input buffered")
        try check(steps.filter { !$0.connected }.allSatisfy { $0.outputReports == 0 && $0.displayedColors.isEmpty && !$0.partialMessage && $0.acceptedInputs.isEmpty }, "Disconnected input, partial messages and lighting cannot cross connection boundaries")
        try check(steps.filter { $0.kind == "connect" }.count == 2 && steps.filter { $0.kind == "connect" }.allSatisfy { $0.outputReports > 1 && $0.displayedColors.count == 6 }, "Both layouts send a full status frame decoded by local mock display")
        let refresh = steps.first { $0.kind == "refresh" }
        try check(refresh?.outputReports ?? 0 > 0 && refresh?.displayUpdates == 3, "Runtime state change sends exactly one new native status frame")
        try check(steps.filter { $0.kind == "report" }.allSatisfy { $0.outputReports == 0 }, "Unchanged status is not retransmitted for key input")
        let expectedColors = store.frame.slots.map { UInt32($0.color, radix: 16)! }
        try check(refresh?.displayedColors == expectedColors && store.intent == nil, "Every displayed native status matches current mixed-provider runtime state without commands")
        for invalid in [#"{"format":"vendor","events":[]}"#, #"{"format":"agentdeck.made90-codex-wire-synthetic.v1","events":[{"kind":"confirm"}]}"#, #"{"format":"agentdeck.made90-codex-wire-synthetic.v1","events":[{"kind":"report","reportID":6}]}"#] {
            do { _ = try Made90CodexScenario.decode(Data(invalid.utf8)); throw Failure(description: "Invalid wire scenario accepted") }
            catch is Failure { throw Failure(description: "Invalid wire scenario accepted") }
            catch {}
        }
        try check(true, "Wire scenario rejects foreign formats and command confirmation")
        for (index, key) in ["ACT06", "ACT07", "ACT08", "ACT09", "ACT10", "ACT11", "ACT12"].enumerated() {
            let press = Data(#"{"m":"v.oai.hid","p":{"k":"\#(key)","act":1}}"#.utf8)
            let bound = Made90CodexEvent.decode(press, actionBindings: Made90CodexEvent.commandKeyIndices)
            try check(Made90CodexEvent.decode(press) == nil && bound == .keyDown(.command(index)),
                      "\(key) requires opt-in and maps to command \(index + 1)")
        }
        // Explicitly bind an action key; even the key often labelled approval
        // on the original Micro can only prepare an ordinary command draft.
        var boundAdapter = Made90CodexAdapter(actionBindings: ["ACT07": 0])
        _ = try boundAdapter.connect(layout: .bare, frame: store.frame)
        let action = Data(#"{"m":"v.oai.hid","p":{"k":"ACT07","act":1}}"#.utf8)
        let actionReport = try Made90CodexWire.encode(action, layout: .bare)[0]
        let commandInputs = try boundAdapter.receive(reportID: 6, bytes: actionReport)
        try check(commandInputs == [.command(0)], "Explicit native action binding maps to command draft only")
        for input in commandInputs { store.input(input) }
        guard let draft = store.intent else { throw Failure(description: "Native mapped action did not prepare draft") }
        let repeatAction = try boundAdapter.receive(reportID: 6, bytes: actionReport)
        try check(repeatAction.isEmpty, "Held native command key cannot prepare repeated draft")
        store.input(.slot(0))
        try check(store.intent?.id == draft.id, "Native mapped command target is stable after changing selection")
        store.cancelIntent()
        await fake.failReads()
        await store.refresh()
        var staleDisplay = Made90CodexLocalDisplay()
        let staleReports = try boundAdapter.update(frame: store.frame)
        try staleDisplay.receive(staleReports, layout: .bare)
        let unknownColor = UInt32(store.preferences.colors["unknown"] ?? DeckState.unknown.hex, radix: 16)!
        try check(store.sessions.allSatisfy(\.stale) && staleDisplay.entries.map(\.c) == Array(repeating: unknownColor, count: 6), "Runtime disconnect changes all six native status lights to unknown")
        let writes = await fake.writes
        try check(writes == 0, "Wire simulation never writes to runtime")
    }

    private static func testAmbientAnimations(project: DeckProject) throws {
        func frameBytes(_ out: Made90AmbientOutput) throws -> [UInt8] {
            guard case .frame(_, _, let rgb) = out else { throw Failure(description: "Expected RGB frame output") }
            return rgb
        }
        try check(Made90AmbientEngine.horizontalPositions.count == 201
            && Made90AmbientEngine.horizontalPositions[0] == 0.0
            && Made90AmbientEngine.horizontalPositions[67] == 1.0
            && abs(Made90AmbientEngine.horizontalPositions[69] - (4.0 / 67.0)) < 0.0001
            && Made90AmbientEngine.horizontalPositions[200] == 1.0,
            "MADE90 ambient geometry covers 201 lamps across three aligned rows")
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

        // Focus preset releases back to keyboard onboard lighting when idle, then re-claims on running
        var focusEngine = Made90AmbientEngine()
        focusEngine.observe(sessions: [], now: 0)
        try check(focusEngine.render(at: 0, config: .focus) == .releaseNative(state: .idle),
            "Focus preset releases lighting back to keyboard native effects when idle")
        let running = DeckSession(thread: thread("r1", status: "running", pending: 0), project: project)
        focusEngine.observe(sessions: [running], now: 1.0)
        if case .frame(let st, _, _) = focusEngine.render(at: 1.0, config: .focus) {
            try check(st == .running, "Focus preset automatically re-acquires ambient lighting when work starts")
        } else { throw Failure(description: "Focus preset failed to re-acquire on running") }

        // Smooth 0.85s crossfade & zero-snap mid-transition interruption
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

        // Blue ping-pong left -> right -> left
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
        let sweepPackets = try Made90LightingPreview.ambientReports(rgb: atLeft, target: .wired)
        try check(sweepPackets.count == 12 && sweepPackets.allSatisfy { $0.count == 64 && $0[4] == 0x00 },
            "Per-LED 201-lamp animation encodes into 12 wired Raw HID packets")

        // Yellow fast breathing overrides running
        var waitEngine = Made90AmbientEngine()
        waitEngine.observe(sessions: [running, waiting], now: 2.0)
        try check(waitEngine.activeState(at: 2.0, config: std) == .waiting, "Waiting approval overrides running blue sweep")
        let waitLow = waitEngine.renderRule(waitingRule, now: 0)
        let waitPeak = waitEngine.renderRule(waitingRule, now: waitingRule.periodSeconds / 2)
        try check(waitPeak[0] > waitLow[0] && waitPeak[1] > waitPeak[2] && waitingRule.periodSeconds < idleRule.periodSeconds,
            "Yellow waiting effect breathes noticeably faster than idle white")

        // Red 5x flash (0.50s on, 0.25s off = 3.75s) overrides yellow & blue, ignores settled errors
        let settledFailed = DeckSession(thread: T3Thread(threadId: "e-old", projectId: "p", title: "Old err", link: nil, status: "failed", model: nil, providerInstanceId: nil, updatedAt: "2026-12-09T00:00:00Z", pinned: false, settled: true, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false), project: project)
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

        // Custom priority reorder (waiting > error) + preview mode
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

        // Regression test for ABCD sidebar order: typing in A (turning A into working) keeps B at slot 2 (never jumps to C!)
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

    @MainActor private static func testSlotBindingAndActivation(dir: URL) async throws {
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
        // Unbound populated slot 0 (A1) -> always triggers T3 + Cmd+1 (never bypasses via thread URL)
        store.activateSlot(0)
        try await Task.sleep(for: .milliseconds(50))
        try check(desktop.shortcuts == [1] && desktop.openedThreads.isEmpty,
                  "Unbound populated A1 always triggers T3 Cmd+1 instead of opening a guessed thread link")

        // Unbound empty slot 2 (A3) -> also triggers T3 + Cmd+3
        store.activateSlot(2)
        try await Task.sleep(for: .milliseconds(50))
        try check(desktop.shortcuts == [1, 3] && desktop.openedThreads.isEmpty,
                  "Unbound empty A3 triggers T3 Cmd+3")

        // Filtering AgentDeck UI still leaves unbound A1 consistent with T3 Cmd+1
        store.filter = projB.id
        store.activateSlot(0)
        try await Task.sleep(for: .milliseconds(50))
        try check(desktop.shortcuts == [1, 3, 1] && desktop.openedThreads.isEmpty,
                  "Unbound A1 stays consistent with T3 Cmd+1 even under a project filter")
        store.filter = nil

        // Desktop warning is shown on failure and cleared once a subsequent shortcut succeeds
        desktop.nextShortcutWarning = "缺少辅助功能权限"
        store.activateSlot(0)
        try await Task.sleep(for: .milliseconds(50))
        try check(store.message == "缺少辅助功能权限", "Shortcut permission warning surfaces in store.message")
        desktop.nextShortcutWarning = nil
        store.activateSlot(0)
        try await Task.sleep(for: .milliseconds(50))
        try check(store.message == nil, "Cleared desktop warning after shortcut succeeds")

        // Bind A1 -> projA (has thread), A2 -> projB (no threads)
        try check(store.edit(.bindSlotProject(0, projA.id)) && store.edit(.bindSlotProject(1, projB.id)),
                  "Slot project bindings persist")
        let reloaded = slotPrefs.load(defaultProject: nil).value
        try check(reloaded.slotProjectID(at: 0) == projA.id && reloaded.slotProjectID(at: 1) == projB.id,
                  "Slot bindings round-trip through preferences.json")

        // Bound A1 with existing session -> opens thread directly without Cmd+1
        let shortcutCountBeforeBind = desktop.shortcuts.count
        store.activateSlot(0)
        try await Task.sleep(for: .milliseconds(50))
        try check(desktop.openedThreads == ["projA-thread"] && desktop.shortcuts.count == shortcutCountBeforeBind,
                  "Bound A1 jumps directly to its project's T3 thread")

        // Bound A2 with empty project (only internal subagent threads) -> ignores subagents and opens project to start new session
        store.activateSlot(1)
        try await Task.sleep(for: .milliseconds(80))
        let openedProjects = await multiT3.openedProjects
        try check(openedProjects == [projB.path] && desktop.activateCount >= 1 && !desktop.openedThreads.contains(where: { $0.hasPrefix("thread:subagent:") }),
                  "Bound A2 with no user threads ignores subagents and opens project in T3 to create a new session")

        // Bound slot prefers favorited session in that project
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

        // Unbinding A1 restores Cmd+1 consistency
        store.bindSlot(0, to: nil)
        store.activateSlot(0)
        try await Task.sleep(for: .milliseconds(50))
        try check(desktop.shortcuts.count == shortcutCountBeforeBind + 1 && desktop.shortcuts.last == 1,
                  "Unbinding A1 returns it to T3 Cmd+1")

        // Removing a project cleans up its slot binding
        store.removeProject(projB.id)
        try check(store.preferences.slotProjectID(at: 1) == nil, "Removing a project unbinds its slot")
    }

    @MainActor private static func testGlobalProjectDiscovery(dir: URL) async throws {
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

    @MainActor private static func testPerformanceOptimizations(dir: URL) async throws {
        // 1. Canonical fast ASCII hex validator & RGB parser
        try check(AmbientStateRule.validHex(" #a1b2C3 ") == "A1B2C3"
            && AmbientStateRule.validHex("ff00ee") == "FF00EE"
            && AmbientStateRule.validHex("#12345") == nil
            && AmbientStateRule.validHex("GGGGGG") == nil
            && DeckFrame.rgbValue(" #a1b2C3 ") == 0xA1B2C3
            && DeckFrame.rgbValue("##123456") == nil
            && DeckFrame.rgbBytes("102030").map({ $0.0 == 0x10 && $0.1 == 0x20 && $0.2 == 0x30 }) == true,
            "Canonical fast ASCII hex parser handles trimming, casing, bytes, and rejects malformed inputs")

        // 1b. Fast RFC3339 / ISO-8601 parser matches Foundation ISO8601DateFormatter exactly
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

        // 2. needsAnimation pauses TimelineView / hardware timer when static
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

        // 3. AmbientLiveState deduplicates identical snapshots without firing objectWillChange
        let liveState = AmbientLiveState()
        var emissions = 0
        let cancellable = liveState.objectWillChange.sink { _ in emissions += 1 }
        defer { cancellable.cancel() }
        let snapA = AmbientLiveSnapshot(rgb: nil, label: "等待 MADE90 接入", hardwareActive: false)
        liveState.update(snapA)
        liveState.update(snapA)
        liveState.update(snapA)
        try check(emissions == 1, "AmbientLiveState suppresses redundant objectWillChange emissions for identical snapshots")

        // 4. SQLite change-gated T3Client caching avoids redundant CLI invocations when DB is unchanged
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

        // Cold listProjects() honors custom stateDatabasePath and produces deterministic UUIDs for non-UUID project_id rows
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

        // First poll populates cache (1 list + 1 detail = 2 calls)
        await cachedClient.prepareRefresh(force: false)
        _ = try await cachedClient.list(project: cachedProj)
        _ = try await cachedClient.detail(id: "t-cache-1")
        try check(try cliCallCount() == 2, "Initial cached T3Client poll invokes list and detail once each")

        // Second poll with unchanged SQLite DB uses cache (0 new calls)
        await cachedClient.prepareRefresh(force: false)
        _ = try await cachedClient.list(project: cachedProj)
        _ = try await cachedClient.detail(id: "t-cache-1")
        try check(try cliCallCount() == 2, "Unchanged SQLite DB reuses cached list and detail with zero CLI subprocesses")

        // Mutating SQLite (e.g. pending runtime request) invalidates affected project & thread
        try execSQL("INSERT INTO orchestration_v2_projection_runtime_requests VALUES ('req-1', 't-cache-1', 'pending', '2026-12-18T00:00:05Z', NULL);")
        await cachedClient.prepareRefresh(force: false)
        _ = try await cachedClient.list(project: cachedProj)
        _ = try await cachedClient.detail(id: "t-cache-1")
        try check(try cliCallCount() == 4, "SQLite state mutation invalidates affected project and thread cache immediately")

        // Forced manual refresh always runs fresh CLI calls even if DB is unchanged
        await cachedClient.prepareRefresh(force: true)
        _ = try await cachedClient.list(project: cachedProj)
        _ = try await cachedClient.detail(id: "t-cache-1")
        try check(try cliCallCount() == 6, "Forced refresh bypasses SQLite cache and runs fresh CLI calls")

        // 5. Unseen failure tracking: errorCount & ambient ignore settled OR already-visited failures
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

        // Viewing a failed thread updates hasUnseenError without changing status/settled -> observeIfChanged must clear red flash immediately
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

        // Updating only lastVisitedAt in SQLite enriches cached threads without re-invoking the CLI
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

        // 6. Permission requirement evaluation & deep-link URLs
        let defaultPrefs = DeckPreferences.initial(project: nil)
        let partialSnap = DeckPermissionSnapshot(accessibility: .denied, inputMonitoring: .notDetermined, notifications: .notDetermined)
        let defaultReqs = DeckPermissionRequirement.evaluate(snapshot: partialSnap, preferences: defaultPrefs)
        let axReq = defaultReqs.first { $0.kind == .accessibility }
        let hidReq = defaultReqs.first { $0.kind == .inputMonitoring }
        let notifReq = defaultReqs.first { $0.kind == .notifications }
        try check(axReq?.needsAttention == true
            && hidReq?.neededByCurrentConfig == false && hidReq?.needsAttention == false
            && notifReq?.neededByCurrentConfig == false && notifReq?.needsAttention == false,
            "Default config flags only Accessibility for unbound slots while Input Monitoring & Notifications remain optional")

        var fullPrefs = defaultPrefs
        let boundProj = DeckProject(path: dir.path)
        fullPrefs.projects = [boundProj]
        for slot in 1...SessionBoard.size { fullPrefs.slotProjects[String(slot)] = boundProj.id }
        fullPrefs.nativeKeyboard = true
        fullPrefs.notifications = true
        let fullSnap = DeckPermissionSnapshot(accessibility: .denied, inputMonitoring: .granted, notifications: .denied)
        let fullReqs = DeckPermissionRequirement.evaluate(snapshot: fullSnap, preferences: fullPrefs)
        try check(fullReqs.first { $0.kind == .accessibility }?.neededByCurrentConfig == false
            && fullReqs.first { $0.kind == .inputMonitoring }?.needsAttention == false
            && fullReqs.first { $0.kind == .notifications }?.needsAttention == true
            && fullSnap.grantedCount == 1
            && DeckPermissionKind.allCases.allSatisfy { $0.systemSettingsURL?.scheme == "x-apple.systempreferences" },
            "Permission evaluator adapts requirements to slot bindings, hardware/notification toggles, and valid macOS settings deep links")

        // 7. Background task waits must report `.running` (blue), never `.waiting` (yellow)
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

private actor CodexRuntimeFake: T3Serving {
    private var refreshes = 0
    private var fails = false
    private(set) var writes = 0
    func failReads() { fails = true }
    private func row(_ index: Int) -> T3Thread {
        T3Thread(threadId: "codex-\(index)", projectId: "project", title: "Slot \(index)", link: nil,
                 status: refreshes > 1 ? ["running", "waiting", "completed", "error", "idle", "unknown"][index] : "running",
                 model: "test", providerInstanceId: index.isMultiple(of: 2) ? "claudeAgent" : "pi", updatedAt: nil,
                 pinned: false, settled: nil, blockedOnThreadWait: false, pendingRequestCount: 0, archived: false)
    }
    func list(project: DeckProject) async throws -> [T3Thread] {
        if fails { throw Failure(description: "Offline") }
        refreshes += 1; return (0..<6).map(row)
    }
    func detail(id: String) async throws -> T3Thread { row(Int(id.split(separator: "-").last!)!) }
    func perform(_ intent: ActionIntent) async throws { writes += 1 }
    func openProject(_ project: DeckProject) async throws { writes += 1 }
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
        // New running thread promoted into slot 0 under autoSort=true + 6 extra running threads to exceed parallelism=4.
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
            // Omit lastVisitedAt / lastRunAt just like real `t3 thread show`.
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

@MainActor private func testInteractionFlows(dir: URL) async throws {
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
    // Select a non-waiting session under project A filter, then jump & cycle across all waiting sessions.
    store.filter = projA.id
    store.selectSession("run-1")
    let firstWait = store.selectNextSession(matching: { !$0.stale && $0.state == .waiting })
    let secondWait = store.selectNextSession(matching: { !$0.stale && $0.state == .waiting })
    let wrappedWait = store.selectNextSession(matching: { !$0.stale && $0.state == .waiting })
    try check(firstWait?.id == "wait-1" && store.filter == nil && secondWait?.id == "wait-2" && wrappedWait?.id == "wait-1", "Telemetry counter jump cycles across waiting sessions and clears restrictive project filter")

    // Reactive DeckStore checks: favorite toggle immediately promotes session under liveSlotOrder, followSlot triggers didUpdate, and explicit hardwareConnected governs isHardwareConnected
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
    _ = store.edit(.nativeKeyboard(true))
    store.hardwareMessage = "已连接 0.4.1" // text alone must not spoof connection state
    try check(!store.isHardwareConnected, "Hardware connection status ignores text spoofing until explicit ready callback")
    store.setHardwareConnected(true)
    try check(store.isHardwareConnected && boardUpdateCount == 3,
              "Explicit setHardwareConnected updates isHardwareConnected and notifies UI/menu bar")

    // PopoverInteractionModel: partitioning, stale project auto-fallback, layered Escape, focus wraparound
    let popover = PopoverInteractionModel()
    let initialParts = popover.partitionSessions(in: store)
    try check(initialParts.attention.map(\.id) == ["err-1", "wait-2", "wait-1"]
        && !initialParts.secondary.contains(where: { $0.id == "err-1" || $0.id == "wait-2" || $0.id == "wait-1" }),
        "PopoverInteractionModel partitions attention and secondary sessions without duplicates")
    popover.selectedProjectID = UUID() // stale/removed project ID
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

    // StatusBarIconRenderer tone/badge/tooltip priority & SettingsSearchIndex multi-token search
    let errSig = MenuBarStatusSignature(running: 2, pending: 1, errors: 3, hasSyncError: true, style: .smartCount, hardwareConnected: true, ambientActive: true)
    let waitSig = MenuBarStatusSignature(running: 2, pending: 4, errors: 0, hasSyncError: false, style: .statusDot, hardwareConnected: false, ambientActive: false)
    let syncSig = MenuBarStatusSignature(running: 0, pending: 0, errors: 0, hasSyncError: true, style: .smartCount, hardwareConnected: false, ambientActive: false)
    try check(StatusBarIconRenderer.tone(for: errSig) == .error
        && StatusBarIconRenderer.badgeTitle(for: errSig) == " 3"
        && StatusBarIconRenderer.tooltip(for: errSig).contains("MADE90 已连接")
        && StatusBarIconRenderer.tone(for: waitSig) == .waiting
        && StatusBarIconRenderer.badgeTitle(for: waitSig).isEmpty
        && StatusBarIconRenderer.tone(for: syncSig) == .syncWarning,
        "StatusBarIconRenderer prioritizes error > waiting > running > syncWarning and respects display style")

    let searchHits = SettingsSearchIndex.search("made90 201")
    let searchEmpty = SettingsSearchIndex.search("   ")
    try check(searchHits.map(\.id) == ["made90-ambient"] && searchEmpty.isEmpty,
              "SettingsSearchIndex precomputed haystack matches multi-token queries cleanly")

    // DeckTimeFormatter relative labels & Color.deckHex sRGB round-trip
    let refNow = DeckSession.parseISO8601("2026-12-18T12:00:00Z")!
    try check(DeckTimeFormatter.shortRelative("2026-12-18T11:59:30Z", now: refNow) == "刚刚"
        && DeckTimeFormatter.shortRelative("2026-12-18T11:45:00Z", now: refNow) == "15m"
        && DeckTimeFormatter.shortRelative("2026-12-18T09:00:00Z", now: refNow) == "3h"
        && DeckTimeFormatter.shortRelative("2026-12-16T12:00:00Z", now: refNow) == "2d"
        && Color(deckHex: "2484FF").deckHex == "2484FF",
        "DeckTimeFormatter formats relative intervals and Color.deckHex round-trips sRGB cleanly")

    // CLI option parsers reject duplicates & out-of-range values
    try check(Made90ArrivalCheck.Options(arguments: ["--made90-check", "--seconds", "45", "--lights"])?.seconds == 45
        && Made90ArrivalCheck.Options(arguments: ["--made90-check", "--seconds", "999"]) == nil
        && Made90AmbientCheck.Options(arguments: ["--made90-ambient-check", "--seconds", "10"])?.seconds == 10
        && Made90AmbientCheck.Options(arguments: ["--made90-ambient-check", "--seconds", "0"]) == nil,
        "MADE90 CLI diagnostic option parsers validate ranges and reject invalid flags")
}
