@testable import AgentDeckDomain
@testable import AgentDeckRuntime
@testable import AgentDeckUI
import XCTest

final class DisplayCopyTests: XCTestCase {
    func testMatchedT3TitleTakesPrecedenceWithoutChangingSessionIdentity() {
        let aggregate = TestSupport.aggregate(
            id: "codex:one", harness: .codex, state: .working, cwd: "/tmp/deck", title: "Native title"
        )
        let host = DeckHost.t3(.init(threadId: "thread", title: "调整按钮焦点"))
        let session = DeckSession(aggregate: aggregate, projects: [], host: host)
        XCTAssertEqual(session.title, "调整按钮焦点")
        XCTAssertEqual(session.id, aggregate.sessionId)
        XCTAssertEqual(session.host.t3ThreadId, "thread")
        XCTAssertEqual(session.state, .working)
        XCTAssertEqual(DeckSession(aggregate: aggregate, projects: []).title, "Native title")
    }

    func testUntitledSessionsAvoidRepeatingAgentAndMissingWorkspace() {
        let session = DeckSession(sessionId: "codex:one", harness: .codex, state: .working, cwd: "/tmp/deck")
        XCTAssertEqual(session.title, "deck")
        let unknown = DeckSession(sessionId: "agy:one", harness: .agy, state: .working)
        XCTAssertEqual(unknown.title, "未命名会话")
    }

    func testDuplicateSummaryDoesNotHideAnotherPendingRequest() {
        let session = DeckSession(
            sessionId: "one", state: .waitingInput, title: "运行测试", summary: " 运行测试 ",
            pendingBlockers: [
                .init(blockerId: "a", kind: "permission_approval", summary: "运行测试"),
                .init(blockerId: "b", kind: "permission_approval", summary: "需要读取测试数据")
            ]
        )
        let snapshot = DeckSurfaceSnapshot(sessions: [session], attentionQueue: [session])
        XCTAssertEqual(snapshot.projectedItems.first?.blockingSummary, "需要读取测试数据")
        XCTAssertEqual(snapshot.projectedAttentionItems.first?.blockingSummary, "需要读取测试数据")
    }

    func testUnknownStatusIsNotReportedAsIdle() {
        let stale = DeckSession(sessionId: "codex:one", state: .stale)
        let snapshot = DeckSurfaceSnapshot(sessions: [stale], attentionQueue: [])
        let tip = StatusBarIconSurface.tooltip(for: MenuBarStatusSignature(snapshot: snapshot))
        XCTAssertTrue(tip.contains("状态未知"))
        XCTAssertFalse(tip.contains("空闲"))
        XCTAssertEqual(DeckState.stale.title, "状态未知")
    }

    func testListShowsWorkspaceOnlyOnceAndSourceOnlyWhenItDistinguishesSessions() {
        let host = DeckHost.t3(.init(threadId: "one"))
        let untitled = DeckSession(sessionId: "one", state: .working, cwd: "/tmp/deck", host: host)
        let named = DeckSession(
            sessionId: "two", state: .working, title: "修复搜索", summary: "修复搜索",
            cwd: "/tmp/deck", host: .t3(.init(threadId: "two"))
        )
        let single = DeckSurfaceSnapshot(sessions: [untitled, named], attentionQueue: []).projectedItems
        XCTAssertNil(single[0].subtitle)
        XCTAssertEqual(single[1].subtitle, "deck")
        XCTAssertNil(single[1].blockingSummary)

        let other = DeckSession(sessionId: "three", state: .idle, host: .cursor(workspacePath: nil))
        let mixed = DeckSurfaceSnapshot(sessions: [untitled, named, other], attentionQueue: []).projectedItems
        XCTAssertEqual(mixed.map(\.subtitle), ["T3", "deck · T3", "Cursor"])
    }

    func testDeliberateLightBarReleaseIsDistinctFromMissingHardware() {
        func status(_ lighting: AmbientLightingConfig, active: Bool = false) -> KeyboardLightStatus {
            DeckSurfaceSnapshot(
                sessions: [], attentionQueue: [], nativeAmbientEnabled: true,
                ambientHardwareActive: active, lighting: lighting
            ).keyboardLightStatus
        }
        XCTAssertEqual(DeckSurfaceSnapshot.empty.keyboardLightStatus, .disabled)
        XCTAssertEqual(status(.standard), .waiting)
        XCTAssertEqual(status(.standard, active: true), .connected)
        XCTAssertEqual(status(.focus), .factory)

        var keys = AmbientLightingConfig.focus
        keys.keyMatrixEnabled = true
        XCTAssertEqual(status(keys), .waiting)
        XCTAssertEqual(status(keys, active: true), .connected)
        XCTAssertEqual(keys.inactiveLightBarLabel, "灯带熄灭")
        XCTAssertEqual(AmbientLightingConfig.focus.inactiveLightBarLabel, "原厂灯效")
    }

    func testPresetNamesIgnoreKeyBacklightWithoutIgnoringLightBarEdits() {
        var config = AmbientLightingConfig.standard
        config.keyMatrixBackgroundColor = "0B1320"
        config.keyMatrixEnabled = true
        XCTAssertTrue(config.matchesPreset(.standard))
        XCTAssertFalse(config.matchesPreset(.focus))
        var focus = config.applyingPreset(.focus)
        XCTAssertTrue(focus.keyMatrixEnabled)
        XCTAssertEqual(focus.keyMatrixBackgroundColor, "0B1320")
        XCTAssertTrue(focus.matchesPreset(.focus))
        focus.brightness = 0.55
        XCTAssertFalse(focus.matchesPreset(.focus))
    }

    func testSettingsSearchSupportsNewNamesAndPreviousTerms() {
        let aliases = [
            "harness-onboarding": ["接入 Agent", "Harness"],
            "anchors": ["快捷入口", "Anchor", "空间锚点"],
            "made90-ambient": ["灯带", "光幕", "0xFF60"],
            "made90-key-matrix": ["按键背光", "97 键", "按键灯"],
            "global-hotkeys": ["全局快捷键", "Attention Queue"],
            "quick-switcher": ["搜索会话", "速切浮窗", "Quick Switcher"],
            "profiles-save": ["配置方案", "配置档"]
        ]
        for (id, terms) in aliases {
            for term in terms {
                XCTAssertTrue(SettingsSearchIndex.search(term).contains { $0.id == id }, "\(term) → \(id)")
            }
        }
    }
}
