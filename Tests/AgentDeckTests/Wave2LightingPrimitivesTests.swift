@testable import AgentDeckDomain
@testable import AgentDeckRuntime
@testable import AgentDeckUI
import Combine
import Foundation
import XCTest

final class Wave2LightingPrimitivesTests: XCTestCase {

    // MARK: - 1. DebouncedPreferenceDraft Coalescing

    @MainActor
    func testDebouncedPreferenceDraftCoalescesRapidEditsIntoSingleCommit() async throws {
        var commits: [Int] = []
        let draft = DebouncedPreferenceDraft(
            initialValue: 0,
            debounceInterval: .milliseconds(45)
        ) { value in
            commits.append(value)
        }

        XCTAssertEqual(draft.value, 0)
        XCTAssertFalse(draft.isDirty)
        XCTAssertFalse(draft.hasPendingSave)

        draft.stage(1)
        XCTAssertEqual(draft.value, 1)
        XCTAssertTrue(draft.isDirty)
        XCTAssertTrue(draft.hasPendingSave)
        XCTAssertTrue(commits.isEmpty)

        try await Task.sleep(for: .milliseconds(15))
        draft.stage(2)
        try await Task.sleep(for: .milliseconds(15))
        draft.stage(3)
        // Re-staging the same pending value must not starve the active timer.
        draft.stage(3)

        XCTAssertEqual(draft.value, 3)
        XCTAssertTrue(draft.isDirty)
        XCTAssertTrue(commits.isEmpty)

        try await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(commits, [3], "Rapid staged edits must coalesce into one commit of the final value")
        XCTAssertFalse(draft.isDirty)
        XCTAssertFalse(draft.hasPendingSave)
    }

    @MainActor
    func testDebouncedPreferenceDraftRevertingToBaselineCancelsPendingSaveWithoutCommit() async throws {
        var commits: [String] = []
        let draft = DebouncedPreferenceDraft(
            initialValue: "original",
            debounceInterval: .milliseconds(40)
        ) { value in
            commits.append(value)
        }

        draft.stage("edited")
        XCTAssertTrue(draft.isDirty)
        XCTAssertTrue(draft.hasPendingSave)

        draft.stage("original")
        XCTAssertEqual(draft.value, "original")
        XCTAssertFalse(draft.isDirty)
        XCTAssertFalse(draft.hasPendingSave)

        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(commits.isEmpty, "Reverting back to baseline before debounce fires must not write")
    }

    // MARK: - 2. External Store Sync Gating While Editing

    @MainActor
    func testDebouncedPreferenceDraftGatesExternalSyncWhileEditingAndAdoptsWhenClean() async throws {
        var commits: [String] = []
        let draft = DebouncedPreferenceDraft(
            initialValue: "v0",
            debounceInterval: .milliseconds(50)
        ) { value in
            commits.append(value)
        }

        // Clean state: external sync updates draft immediately.
        draft.syncExternal("v1")
        XCTAssertEqual(draft.value, "v1")
        XCTAssertFalse(draft.isDirty)
        XCTAssertFalse(draft.hasPendingSave)

        // Actively editing: external sync with a different value must NOT clobber the active draft.
        draft.stage("user-typing")
        draft.syncExternal("external-other")
        XCTAssertEqual(draft.value, "user-typing", "External updates must not clobber active edits")
        XCTAssertTrue(draft.isDirty)
        XCTAssertTrue(draft.hasPendingSave)

        // When debounce expires, user's staged value is committed over the external update.
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(commits, ["user-typing"])
        XCTAssertFalse(draft.isDirty)

        // Actively editing, and external store converges to the exact staged value: clears pending save cleanly.
        draft.stage("converged")
        XCTAssertTrue(draft.hasPendingSave)
        draft.syncExternal("converged")
        XCTAssertEqual(draft.value, "converged")
        XCTAssertFalse(draft.isDirty)
        XCTAssertFalse(draft.hasPendingSave)

        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(commits, ["user-typing"], "Matching external sync must cancel redundant pending commit")

        // Edge case: user stages edit, external changes to X, then user stages back to the OLD baseline (not X).
        // Because baseline tracked X, flushing must still commit the user's value over X.
        draft.stage("draft-a")
        draft.syncExternal("external-x")
        draft.stage("converged")
        XCTAssertTrue(draft.isDirty)
        XCTAssertTrue(draft.flush())
        XCTAssertEqual(commits, ["user-typing", "converged"])
    }

    // MARK: - 3. Immediate flush(), commit(), discard(), reset(to:) & Bindings

    @MainActor
    func testDebouncedPreferenceDraftImmediateFlushAndCommitAreIdempotent() async throws {
        struct Pair: Equatable {
            var title: String
            var count: Int
        }

        var commits: [Pair] = []
        let draft = DebouncedPreferenceDraft(
            initialValue: Pair(title: "Init", count: 1),
            debounceInterval: .seconds(30)
        ) { value in
            commits.append(value)
        }

        // Staged binding updates value and schedules save; flush commits synchronously.
        draft.stagedBinding(\.title).wrappedValue = "Edited"
        XCTAssertEqual(draft.value.title, "Edited")
        XCTAssertTrue(draft.isDirty)
        XCTAssertTrue(draft.hasPendingSave)

        XCTAssertTrue(draft.flush())
        XCTAssertEqual(commits, [Pair(title: "Edited", count: 1)])
        XCTAssertFalse(draft.isDirty)
        XCTAssertFalse(draft.hasPendingSave)

        // Second flush is an idempotent no-op.
        XCTAssertFalse(draft.flush())
        XCTAssertEqual(commits.count, 1)

        // Immediate commit merges with any staged draft and cancels pending debounce.
        draft.stage { $0.title = "Combined" }
        draft.committedBinding(\.count).wrappedValue = 5
        XCTAssertEqual(commits, [
            Pair(title: "Edited", count: 1),
            Pair(title: "Combined", count: 5)
        ])
        XCTAssertFalse(draft.isDirty)
        XCTAssertFalse(draft.hasPendingSave)

        // discard() reverts staged changes without committing; reset(to:) adopts a new external value.
        draft.stage { $0.title = "Uncommitted" }
        draft.discard()
        XCTAssertEqual(draft.value, Pair(title: "Combined", count: 5))
        XCTAssertFalse(draft.isDirty)
        XCTAssertFalse(draft.hasPendingSave)

        draft.stage { $0.title = "PendingReset" }
        draft.reset(to: Pair(title: "Default", count: 0))
        XCTAssertEqual(draft.value, Pair(title: "Default", count: 0))
        XCTAssertFalse(draft.isDirty)
        XCTAssertFalse(draft.hasPendingSave)
        XCTAssertEqual(commits.count, 2)
    }

    // MARK: - 4. Cancellation on deinit

    @MainActor
    func testDebouncedPreferenceDraftCancelsPendingSaveOnDeinit() async throws {
        var commits: [Int] = []
        weak var weakDraft: DebouncedPreferenceDraft<Int>?

        do {
            let draft = DebouncedPreferenceDraft(
                initialValue: 0,
                debounceInterval: .milliseconds(45)
            ) { value in
                commits.append(value)
            }
            weakDraft = draft
            draft.stage(42)
            XCTAssertTrue(draft.hasPendingSave)
        }

        // Because the sleeping Task captures `weak self`, the draft must deallocate immediately.
        XCTAssertNil(weakDraft, "Pending debounce task must not strongly retain DebouncedPreferenceDraft")

        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(commits.isEmpty, "Deallocated draft must cancel its pending save task and never commit")
    }

    @MainActor
    func testDebouncedPreferenceDraftNormalizesLightingConfigAndPersistsViaDeckStore() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-w2-lighting-draft-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = DeckStore(
            persistence: PreferenceStore(url: dir.appendingPathComponent("preferences.json")),
            defaultProject: nil
        )
        let draft = DebouncedPreferenceDraft(
            initialValue: store.preferences.lighting,
            debounceInterval: .seconds(10),
            normalize: { $0.normalized() },
            onCommit: { [weak store] updated in
                store?.edit(.updateLighting(updated))
            }
        )

        // Out-of-range staged brightness is normalized immediately on the draft and on flush.
        draft.stage { $0.brightness = 5.0 }
        XCTAssertEqual(draft.value.brightness, 1.0, accuracy: 0.0001)
        XCTAssertFalse(draft.isDirty, "Clamped value equals default brightness 1.0 so no write is needed")

        draft.stage { $0.brightness = 0.05 }
        XCTAssertEqual(draft.value.brightness, 0.20, accuracy: 0.0001)
        XCTAssertTrue(draft.isDirty)
        XCTAssertTrue(draft.flush())
        XCTAssertEqual(store.preferences.lighting.brightness, 0.20, accuracy: 0.0001)
    }

    // MARK: - 5. LightingTransitionPreset Canonical Round-Trip (No 0.25s/0.26s Drift)

    func testLightingTransitionPresetCanonicalValuesAndRoundTrip() {
        // .soft must match AmbientLightingConfig.standard defaults exactly.
        let standard = AmbientLightingConfig.standard
        XCTAssertEqual(LightingTransitionPreset.matching(standard), .soft)
        XCTAssertTrue(LightingTransitionPreset.soft.matchesExactly(standard))
        XCTAssertEqual(LightingTransitionPreset.soft.transitionSeconds, standard.transitionSeconds, accuracy: 0.0001)
        XCTAssertEqual(LightingTransitionPreset.soft.urgentTransitionSeconds, standard.urgentTransitionSeconds, accuracy: 0.0001)
        XCTAssertEqual(LightingTransitionPreset.soft.transitionCurve, standard.transitionCurve)

        // .extraSoft resolves the former 0.25s vs 0.26s drift to canonical 0.26s (on the 0.02s slider step grid).
        XCTAssertEqual(LightingTransitionPreset.extraSoft.transitionSeconds, 1.40, accuracy: 0.0001)
        XCTAssertEqual(LightingTransitionPreset.extraSoft.urgentTransitionSeconds, 0.26, accuracy: 0.0001)
        XCTAssertEqual(LightingTransitionPreset.extraSoft.transitionCurve, .smootherstep)

        // Every preset round-trips cleanly through apply/matching/matchesExactly and aligns with 0.02s urgent slider steps.
        for preset in LightingTransitionPreset.allCases {
            var config = AmbientLightingConfig.standard
            preset.apply(to: &config)
            let applied = preset.applying(to: .standard)
            XCTAssertEqual(config.normalized(), applied)
            XCTAssertEqual(LightingTransitionPreset.matching(applied), preset, "Round-trip mismatch for \(preset)")
            XCTAssertTrue(preset.matchesExactly(applied), "Exact match failed for \(preset)")

            let urgentGridSteps = preset.urgentTransitionSeconds / 0.02
            XCTAssertEqual(
                urgentGridSteps,
                urgentGridSteps.rounded(),
                accuracy: 1e-9,
                "Preset \(preset) urgentTransitionSeconds (\(preset.urgentTransitionSeconds)) must lie on the 0.02s slider grid"
            )
        }

        // Verify threshold buckets & built-in scenario presets.
        XCTAssertEqual(LightingTransitionPreset.matching(.minimal), .brisk)
        XCTAssertEqual(LightingTransitionPreset.matching(.focus), .extraSoft)
        XCTAssertEqual(LightingTransitionPreset.matching(.menuBarSoft), .extraSoft)

        var noneCurveLongDuration = AmbientLightingConfig.standard
        noneCurveLongDuration.transitionCurve = .none
        noneCurveLongDuration.transitionSeconds = 1.40
        XCTAssertEqual(LightingTransitionPreset.matching(noneCurveLongDuration), .instant)

        var nearZero = AmbientLightingConfig.standard
        nearZero.transitionCurve = .smoothstep
        nearZero.transitionSeconds = 0.04
        XCTAssertEqual(LightingTransitionPreset.matching(nearZero), .instant)

        var briskUpper = AmbientLightingConfig.standard
        briskUpper.transitionSeconds = 0.59
        XCTAssertEqual(LightingTransitionPreset.matching(briskUpper), .brisk)

        var softLower = AmbientLightingConfig.standard
        softLower.transitionSeconds = 0.60
        XCTAssertEqual(LightingTransitionPreset.matching(softLower), .soft)

        var softUpper = AmbientLightingConfig.standard
        softUpper.transitionSeconds = 1.14
        XCTAssertEqual(LightingTransitionPreset.matching(softUpper), .soft)

        var extraSoftLower = AmbientLightingConfig.standard
        extraSoftLower.transitionSeconds = 1.15
        XCTAssertEqual(LightingTransitionPreset.matching(extraSoftLower), .extraSoft)
    }

    // MARK: - 6. AmbientSpeedPreset Quantization & Round-Trip

    func testAmbientSpeedPresetQuantizationRoundTripAndLabels() {
        XCTAssertEqual(AmbientSpeedPreset.slow.title, "慢")
        XCTAssertEqual(AmbientSpeedPreset.medium.title, "中")
        XCTAssertEqual(AmbientSpeedPreset.fast.title, "快")

        // Round-trip across all period-based motion styles (spatial vs temporal) and fallback styles.
        for style in AmbientMotionStyle.allCases {
            for preset in AmbientSpeedPreset.allCases {
                let period = preset.periodSeconds(for: style)
                XCTAssertEqual(
                    AmbientSpeedPreset.matching(periodSeconds: period, style: style),
                    preset,
                    "Expected \(preset) for style \(style) at \(period)s"
                )

                var rule = AmbientLightingConfig.standard.rule(for: .working)
                rule.style = style
                let updated = preset.applying(to: rule)
                XCTAssertEqual(updated.periodSeconds, period, accuracy: 0.0001)
                XCTAssertEqual(AmbientSpeedPreset.matching(rule: updated), preset)
            }
        }

        // Spatial (.pingPong / .flowRight) vs temporal (.breath) quantization boundaries & tie-breaking.
        // Spatial presets: fast=1.8, medium=3.4, slow=4.6 -> midpoints 2.6 and 4.0.
        XCTAssertEqual(AmbientSpeedPreset.matching(periodSeconds: 1.4, style: .pingPong), .fast)
        XCTAssertEqual(AmbientSpeedPreset.matching(periodSeconds: 2.6, style: .pingPong), .fast)
        XCTAssertEqual(AmbientSpeedPreset.matching(periodSeconds: 2.61, style: .pingPong), .medium)
        XCTAssertEqual(AmbientSpeedPreset.matching(periodSeconds: 4.0, style: .flowRight), .medium)
        XCTAssertEqual(AmbientSpeedPreset.matching(periodSeconds: 4.01, style: .flowRight), .slow)

        // Breath presets: fast=0.95, medium=2.2, slow=4.4 -> midpoints 1.575 and 3.3.
        XCTAssertEqual(AmbientSpeedPreset.matching(periodSeconds: 0.4, style: .breath), .fast)
        XCTAssertEqual(AmbientSpeedPreset.matching(periodSeconds: 1.575, style: .breath), .fast)
        XCTAssertEqual(AmbientSpeedPreset.matching(periodSeconds: 1.58, style: .breath), .medium)
        XCTAssertEqual(AmbientSpeedPreset.matching(periodSeconds: 3.3, style: .breath), .medium)
        XCTAssertEqual(AmbientSpeedPreset.matching(periodSeconds: 3.31, style: .breath), .slow)

        // Default rules map cleanly to canonical speed presets.
        let std = AmbientLightingConfig.standard
        XCTAssertEqual(AmbientSpeedPreset.matching(rule: std.rule(for: .waitingInput)), .fast)
        XCTAssertEqual(AmbientSpeedPreset.matching(rule: std.rule(for: .working)), .medium)
        XCTAssertEqual(AmbientSpeedPreset.matching(rule: std.rule(for: .finished)), .medium)
        XCTAssertEqual(AmbientSpeedPreset.matching(rule: std.rule(for: .idle)), .slow)

        // Switching to spatial style clamps period into 1.4...5.0; non-spatial leaves period unchanged.
        XCTAssertEqual(AmbientSpeedPreset.adjustedPeriod(0.8, for: .pingPong), 1.4, accuracy: 0.0001)
        XCTAssertEqual(AmbientSpeedPreset.adjustedPeriod(6.0, for: .flowRight), 5.0, accuracy: 0.0001)
        XCTAssertEqual(AmbientSpeedPreset.adjustedPeriod(3.0, for: .pingPong), 3.0, accuracy: 0.0001)
        XCTAssertEqual(AmbientSpeedPreset.adjustedPeriod(0.8, for: .breath), 0.8, accuracy: 0.0001)
    }

    // MARK: - 7. View Initializer Compatibility & Combine Non-Churn

    @MainActor
    func testViewInitializersRemainCompatibleAndDraftAvoidsSpuriousEmissions() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-w2-view-init-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = DeckStore(
            persistence: PreferenceStore(url: dir.appendingPathComponent("preferences.json")),
            defaultProject: nil
        )
        let navigation = SettingsNavigationState()

        // Verify exact source-compatible view initializers compile and instantiate cleanly.
        _ = LightingView(store: store)
        _ = SettingsMenuBarLightPane(store: store, navigation: navigation)
        _ = CommandsView(store: store)

        // Verify redundant syncExternal does not emit objectWillChange.
        let draft = DebouncedPreferenceDraft(
            initialValue: AmbientLightingConfig.standard,
            debounceInterval: .milliseconds(50),
            normalize: { $0.normalized() },
            onCommit: { _ in }
        )
        var emissions = 0
        let sub = draft.objectWillChange.sink { _ in emissions += 1 }
        defer { sub.cancel() }

        draft.syncExternal(.standard)
        XCTAssertEqual(emissions, 0, "No-op syncExternal must not emit objectWillChange")
    }
}
