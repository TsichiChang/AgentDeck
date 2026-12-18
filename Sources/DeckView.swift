import AppKit
import SwiftUI

// Observable UI state also works with standalone Command Line Tools SDKs without SwiftUI macros.
final class DeckViewState: ObservableObject {
    @Published var tab = 0
    @Published var prompt = ""
    @Published var newMode = false
    @Published var newProject: UUID?
    @Published var projectPath = ""
    @Published var profileName = ""
    @Published var simulator = Made90Simulator()
}

private enum DeckTab: Int, CaseIterable, Identifiable {
    case dashboard = 0
    case commands = 1
    case lighting = 2
    case settings = 3
    case simulator = 4

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .dashboard: "控制台"
        case .commands: "命令"
        case .lighting: "灯光"
        case .settings: "设置"
        case .simulator: "模拟器"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: "square.grid.2x2.fill"
        case .commands: "command"
        case .lighting: "sparkles"
        case .settings: "slider.horizontal.3"
        case .simulator: "keyboard"
        }
    }
}

struct DeckView: View {
    @ObservedObject var store: DeckStore
    @ObservedObject var visibility: DeckWindowVisibility
    @StateObject private var ui: DeckViewState
    @AppStorage("agentdeck.appearance") private var appearanceRaw = DeckAppearance.system.rawValue
    @Namespace private var tabNamespace
    @State private var hoveredTab: DeckTab?

    @MainActor init(store: DeckStore, visibility: DeckWindowVisibility? = nil, initialTab: Int = 0) {
        self.store = store
        self.visibility = visibility ?? DeckWindowVisibility()
        let state = DeckViewState()
        state.tab = initialTab
        _ui = StateObject(wrappedValue: state)
    }

    private var appearance: DeckAppearance {
        DeckAppearance(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        ZStack {
            DeckPalette.canvas
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                    .zIndex(10)
                StudioDivider()
                    .zIndex(10)

                ZStack(alignment: .bottom) {
                    activeTabContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()

                    if store.message != nil || !store.errors.isEmpty {
                        toastOverlay
                            .padding(.horizontal, 16)
                            .padding(.bottom, 12)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .clipped()
                .animation(.spring(response: 0.28, dampingFraction: 0.85), value: store.message)
                .animation(.spring(response: 0.28, dampingFraction: 0.85), value: store.errors)

                StudioDivider()
                statusBar
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .frame(minWidth: 900, minHeight: 640)
        .environment(\.deckWindowVisible, visibility.isVisible)
        .preferredColorScheme(appearance.colorScheme)
        .onChange(of: store.frame) { _, frame in ui.simulator.receive(frame: frame) }
        .sheet(item: Binding(get: { store.intent }, set: { if $0 == nil { store.cancelIntent() } })) { intent in
            ConfirmationSheet(intent: intent, onCancel: { store.cancelIntent() }, onConfirm: { store.confirm(intent) })
                .preferredColorScheme(appearance.colorScheme)
        }
    }

    // MARK: - Active Tab Content

    @ViewBuilder
    private var activeTabContent: some View {
        switch DeckTab(rawValue: ui.tab) ?? .dashboard {
        case .dashboard:
            DashboardView(store: store, ui: ui, editCommands: { withAnimation(.easeInOut(duration: 0.16)) { ui.tab = DeckTab.commands.rawValue } })
        case .commands:
            CommandsView(store: store)
        case .lighting:
            LightingView(store: store)
        case .settings:
            SettingsView(store: store, ui: ui, openLighting: { withAnimation(.easeInOut(duration: 0.16)) { ui.tab = DeckTab.lighting.rawValue } })
        case .simulator:
            Made90SimulatorView(store: store, device: $ui.simulator)
        }
    }

    // MARK: - Unified Top Navigation Bar

    private var topBar: some View {
        HStack(spacing: 8) {
            brandCluster
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 6)
            tabPillBar
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 6)
            telemetryAndActions
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.leading, 78)
        .padding(.trailing, 14)
        .frame(height: 52)
        .background(DeckPalette.chrome)
    }

    private var brandCluster: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.16, green: 0.44, blue: 0.98),
                                Color(red: 0.34, green: 0.25, blue: 0.92)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
                    )
                    .shadow(color: Color(red: 0.22, green: 0.38, blue: 0.96).opacity(0.32), radius: 5, x: 0, y: 2)
                Image(systemName: "command")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 28, height: 28)

            HStack(spacing: 6) {
                Text("AgentDeck")
                    .font(.system(size: 14.5, weight: .bold, design: .rounded))
                    .foregroundStyle(DeckPalette.textPrimary)
                Text("T3")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(DeckPalette.accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(DeckPalette.accentSoft, in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            }
        }
    }

    private var tabPillBar: some View {
        HStack(spacing: 3) {
            ForEach(DeckTab.allCases) { tab in
                let active = ui.tab == tab.rawValue
                let hovered = hoveredTab == tab
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                        ui.tab = tab.rawValue
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                        Text(tab.title)
                            .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(
                        active ? DeckPalette.textPrimary : (hovered ? DeckPalette.textPrimary.opacity(0.85) : DeckPalette.textSecondary)
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background {
                        if active {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(DeckPalette.surfaceElevated)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(DeckPalette.borderStrong, lineWidth: 0.8)
                                )
                                .shadow(color: Color.black.opacity(0.08), radius: 3, x: 0, y: 1)
                                .matchedGeometryEffect(id: "activeDeckTab", in: tabNamespace)
                        } else if hovered {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(DeckPalette.surfaceElevated.opacity(0.45))
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { isHovering in
                    hoveredTab = isHovering ? tab : (hoveredTab == tab ? nil : hoveredTab)
                }
            }
        }
        .padding(3.5)
        .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(DeckPalette.border, lineWidth: 1)
        )
    }

    private var telemetryAndActions: some View {
        HStack(spacing: 8) {
            // Live counters capsule
            HStack(spacing: 6) {
                telemetryCounter(
                    hex: store.preferences.lighting.rule(for: .running).color,
                    count: store.runningCount,
                    tooltip: "\(store.runningCount) 个运行中会话",
                    pulse: store.runningCount > 0
                )
                telemetryCounter(
                    hex: store.preferences.lighting.rule(for: .waiting).color,
                    count: store.pendingCount,
                    tooltip: "\(store.pendingCount) 个等待处理会话",
                    pulse: store.pendingCount > 0,
                    emphasize: store.pendingCount > 0
                )
                if store.errorCount > 0 {
                    telemetryCounter(
                        hex: store.preferences.lighting.rule(for: .error).color,
                        count: store.errorCount,
                        tooltip: "\(store.errorCount) 个未查看的失败会话",
                        pulse: false,
                        emphasize: true
                    )
                }
            }

            // Appearance quick cycle
            Button {
                appearanceRaw = appearance.next.rawValue
            } label: {
                Image(systemName: appearance.icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .frame(width: 28, height: 28)
                    .background(DeckPalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(DeckPalette.border, lineWidth: 1)
                    )
            }
            .buttonStyle(TactilePadStyle(scale: 0.94))
            .help("外观：\(appearance.title)（点击切换）")

            // Refresh trigger
            Button {
                store.input(.refresh)
            } label: {
                Group {
                    if store.isRefreshing && visibility.isVisible {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.72)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(store.isRefreshing ? DeckPalette.accent : DeckPalette.textPrimary)
                    }
                }
                .frame(width: 28, height: 28)
                .background(DeckPalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(DeckPalette.border, lineWidth: 1)
                )
            }
            .buttonStyle(TactilePadStyle(scale: 0.94))
            .disabled(store.isRefreshing)
            .help("立即刷新 T3 会话")
        }
    }

    private func telemetryCounter(hex: String, count: Int, tooltip: String, pulse: Bool, emphasize: Bool = false) -> some View {
        HStack(spacing: 4) {
            StatusLEDOrb(hex: hex, size: 7, active: count > 0, pulse: pulse)
                .frame(width: 11, height: 11)
            Text("\(count)")
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .contentTransition(.numericText())
                .foregroundStyle(count > 0 ? DeckPalette.textPrimary : DeckPalette.textTertiary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            emphasize
                ? Color(deckHex: hex).opacity(0.14)
                : DeckPalette.surfaceElevated,
            in: Capsule()
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    emphasize ? Color(deckHex: hex).opacity(0.35) : DeckPalette.border,
                    lineWidth: 1
                )
        )
        .help(tooltip)
    }

    // MARK: - Floating Toast Banner

    private var toastOverlay: some View {
        VStack(spacing: 6) {
            if let message = store.message {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(DeckPalette.accent)
                    Text(message)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DeckPalette.textPrimary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button { store.message = nil } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .frame(width: 20, height: 20)
                            .background(DeckPalette.surfaceRecessed, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(DeckPalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(DeckPalette.accent.opacity(0.28), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 4)
            }

            if !store.errors.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.orange)
                    Text(store.errors.joined(separator: "  ·  "))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DeckPalette.textPrimary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(DeckPalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.40), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 4)
            }
        }
    }

    // MARK: - Compact Studio Status Bar

    private var statusBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                if store.isRefreshing {
                    if visibility.isVisible {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                    }
                    Text("正在同步 T3 会话…")
                        .foregroundStyle(DeckPalette.textSecondary)
                } else {
                    let ok = store.errors.isEmpty && store.lastRefresh != nil
                    Circle()
                        .fill(ok ? Color(deckHex: "22C55E") : (store.errors.isEmpty ? DeckPalette.textTertiary : Color.orange))
                        .frame(width: 6.5, height: 6.5)
                    Text(store.lastRefresh.map { "已同步 \($0.formatted(date: .omitted, time: .standard))" } ?? "等待首次同步")
                        .foregroundStyle(DeckPalette.textSecondary)
                        .monospacedDigit()
                }
            }

            Spacer()

            HStack(spacing: 6) {
                statusBadge("T3 CLI", active: store.errors.isEmpty && store.lastRefresh != nil, hex: "22C55E")
                if store.preferences.nativeKeyboard {
                    let ready = store.hardwareMessage.contains("已连接") || store.hardwareMessage.contains("0.4.1")
                    statusBadge("MADE90 HID", active: ready, hex: ready ? "2484FF" : "FFB800")
                }
                if store.preferences.nativeAmbient {
                    statusBadge("201-LED", active: store.ambientLive.snapshot.hardwareActive, hex: store.ambientLive.snapshot.hardwareActive ? "68D99A" : "FFB800")
                } else if !store.preferences.nativeKeyboard {
                    statusBadge("虚拟控制台", active: false, hex: "9BA2AD")
                }
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(DeckPalette.chrome)
    }

    private func statusBadge(_ label: String, active: Bool, hex: String) -> some View {
        HStack(spacing: 4.5) {
            Circle()
                .fill(active ? Color(deckHex: hex) : DeckPalette.textTertiary.opacity(0.45))
                .frame(width: 5.5, height: 5.5)
            Text(label)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(active ? DeckPalette.textPrimary : DeckPalette.textSecondary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(DeckPalette.surfaceRecessed, in: Capsule())
        .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))
    }
}

// MARK: - High-Trust Confirmation Sheet

struct ConfirmationSheet: View {
    @Environment(\.colorScheme) private var scheme
    let intent: ActionIntent
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var isNewSession: Bool {
        if case .new = intent.target { return true }
        return false
    }

    private var targetProjectName: String {
        switch intent.target {
        case .existing(_, _, let project), .new(let project):
            return project.name
        }
    }

    private var targetThreadTitle: String? {
        switch intent.target {
        case .existing(_, let title, _): return title
        case .new: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill((isNewSession ? Color(deckHex: "10B981") : DeckPalette.accent).opacity(scheme == .dark ? 0.22 : 0.12))
                    Image(systemName: isNewSession ? "sparkles" : "paperplane.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(isNewSession ? Color(deckHex: "10B981") : DeckPalette.accent)
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 2) {
                    Text(isNewSession ? "确认新建 T3 会话" : "确认发送指令到 T3")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(DeckPalette.textPrimary)
                    Text("单次确认 · 目标已锁定，不会随槽位切换变化")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DeckPalette.textSecondary)
                }
                Spacer()
            }

            // Target Summary Card
            HStack(spacing: 10) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(DeckPalette.accent)
                Text(targetProjectName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                if let title = targetThreadTitle {
                    Text("/")
                        .foregroundStyle(DeckPalette.textTertiary)
                    Text(title)
                        .font(.system(size: 12.5))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))

            // Prompt Preview
            VStack(alignment: .leading, spacing: 6) {
                Text("指令内容")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DeckPalette.textSecondary)
                ScrollView {
                    Text(intent.prompt)
                        .font(.system(size: 13))
                        .foregroundStyle(DeckPalette.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(12)
                }
                .frame(minHeight: 110, maxHeight: 230)
                .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 1))
            }

            // Safety note
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 12))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .padding(.top, 1)
                Text("发送后由 T3 按当前项目的权限和会话设置执行。若会话正在运行，消息将排队进入下一轮。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(DeckPalette.textSecondary)
            }

            StudioDivider()

            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .buttonStyle(DeckSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)

                Button {
                    onConfirm()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isNewSession ? "plus.circle.fill" : "paperplane.fill")
                            .font(.system(size: 12))
                        Text(isNewSession ? "确认新建" : "确认发送")
                        Text("⌘↩")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .opacity(0.75)
                    }
                }
                .buttonStyle(DeckProminentButtonStyle(tint: isNewSession ? Color(deckHex: "10B981") : DeckPalette.accent))
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(22)
        .frame(width: 500)
        .background(DeckPalette.surface)
    }
}
