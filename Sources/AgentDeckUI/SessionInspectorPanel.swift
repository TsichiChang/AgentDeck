import AgentDeckDomain
import AgentDeckRuntime
import SwiftUI

// MARK: - Right Session Inspector & Prompt Composer

struct SessionInspectorPanel: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var ui: DeckViewState
    let selectedItem: DeckSurfaceSessionItem?
    let hasVisibleItems: Bool
    let projectFilter: UUID?
    let allProjects: [DeckProject]
    let canCreateNewT3Session: Bool
    let canUseQuickCommandsOnSelectedSession: Bool
    let isSending: Bool
    let onToggleFavorite: (DeckSession) -> Void
    let onOpenSelection: () -> Void
    let onOpenNewSessionInHost: (String) -> Void
    let onPrepareNew: (DeckProject, String) -> Void
    let onPrepareSend: (String) -> Void

    private var selectedSession: DeckSession? {
        selectedItem?.session
    }

    private var prompt: String { ui.prompt }

    private var newMode: Bool {
        get { ui.newMode }
        nonmutating set { ui.newMode = newValue }
    }

    private var newProject: UUID? {
        get { ui.newProject }
        nonmutating set { ui.newProject = newValue }
    }

    var body: some View {
        let showComposer = (newMode && canCreateNewT3Session)
            || (!newMode && canUseQuickCommandsOnSelectedSession)

        VStack(alignment: .leading, spacing: 15) {
            if canCreateNewT3Session {
                inspectorModeBar
            }

            if newMode && canCreateNewT3Session {
                newSessionCard
            } else if let item = selectedItem {
                selectedSessionCard(item)
            } else if hasVisibleItems {
                noSelectionCard
            }

            if showComposer {
                StudioDivider()
                composerCard
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var inspectorModeBar: some View {
        SegmentedPillBar(style: .recessed, spacing: 3, padding: 3, cornerRadius: 10.5) {
            inspectorModePill(title: "当前会话", icon: "cpu", active: !newMode) {
                withAnimation(.easeInOut(duration: 0.16)) { newMode = false }
            }
            inspectorModePill(title: "新建会话", icon: "plus.circle", active: newMode) {
                withAnimation(.easeInOut(duration: 0.16)) {
                    newMode = true
                    if newProject == nil {
                        newProject = selectedSession?.project.id ?? projectFilter ?? allProjects.first?.id
                    }
                }
            }
            .keyboardShortcut("n", modifiers: .command)
            .help("新建 T3 会话（⌘N）")
        }
    }

    private func inspectorModePill(title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(active ? DeckPalette.textPrimary : DeckPalette.textSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background {
                if active {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .fill(DeckPalette.surfaceElevated)
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                    }
                    .overlay(SpecularRimBorder(cornerRadius: 7.5, lineWidth: 0.85, emphasis: 1.2))
                    .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.55), radius: 1.2, x: 0, y: 1)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func selectedSessionCard(_ item: DeckSurfaceSessionItem) -> some View {
        let session = item.session
        let isFav = item.isFavorite
        let pending = session.pendingBlockers.count
        let isWaiting = session.state == .waitingInput
        let isFailed = session.hasUnseenError || session.state == .error
        let signal = DeckSessionSignal(session: session)

        let metaItems = [
            session.branchLabel,
            session.model,
            DeckTimeFormatter.shortRelative(session.updatedAt)
        ].compactMap { $0 }

        return VStack(alignment: .leading, spacing: 11) {
            // Status + Harness + Constant Anchor Badges + Pin
            HStack(spacing: 8) {
                QuietStatusLabel(title: signal.detailLabel, dotColor: signal.dotColor, textColor: signal.textColor)
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4)
                    .background(DeckPalette.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.8))

                KeycapBadge(text: item.harnessLabel, fontSize: 10)

                ForEach(Array(item.anchorLabels.enumerated()), id: \.offset) { _, label in
                    AnchorBadge(
                        label: label,
                        icon: "pin.square.fill",
                        fontSize: 10,
                        horizontalPadding: 6.5,
                        verticalPadding: 2.5
                    )
                }

                Spacer()

                Button {
                    onToggleFavorite(session)
                } label: {
                    Image(systemName: isFav ? "pin.fill" : "pin")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isFav ? DeckPalette.accent : DeckPalette.textSecondary)
                        .frame(width: 26, height: 26)
                        .background(
                            isFav ? DeckPalette.accentSoft : DeckPalette.surfaceRecessed,
                            in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                .strokeBorder(isFav ? DeckPalette.accent.opacity(0.35) : DeckPalette.border, lineWidth: 0.9)
                        )
                }
                .buttonStyle(TactilePadStyle(scale: 0.94))
                .help(isFav ? "取消置顶" : "置顶该会话")
            }

            // Title + Compact Inline Metadata
            VStack(alignment: .leading, spacing: 5) {
                Text(session.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                if !metaItems.isEmpty {
                    Text(metaItems.joined(separator: " · "))
                        .font(.system(size: 11.5))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .lineLimit(2)
                        .help("上次更新 \(DeckTimeFormatter.compact(session.updatedAt))")
                }

                if let workspacePath = session.workspacePath {
                    Text(workspacePath)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(DeckPalette.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }

            // Critical-Moment Contextual Banner (hidden when session is calm/running normally)
            if isWaiting {
                inspectorCallout(
                    icon: "exclamationmark.triangle.fill",
                    iconColor: DeckPalette.signalAmber,
                    title: pending > 0 ? "\(pending) 项请求需要回复" : "等待你的回复",
                    detail: session.displaySummary ?? "请在原会话中处理。AgentDeck 不会自动批准。"
                )
            } else if isFailed {
                inspectorCallout(
                    icon: "exclamationmark.octagon.fill",
                    iconColor: DeckPalette.signalRed,
                    title: "执行失败",
                    detail: session.displaySummary ?? "打开原会话查看错误详情。"
                )
            }

            if session.host.supportsJump {
                Button(action: onOpenSelection) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.right.square.fill")
                            .font(.system(size: 12.5))
                        Text("在 \(session.host.shortLabel) 中打开")
                    }
                }
                .buttonStyle(DeckProminentButtonStyle(fullWidth: true, compact: true))
            } else {
                inspectorCallout(
                    icon: "eye",
                    iconColor: DeckPalette.textSecondary,
                    title: "\(session.host.displayName) 仅支持查看状态",
                    detail: "请在原应用中打开会话。"
                )
            }
        }
    }

    private func inspectorCallout(icon: String, iconColor: Color, title: String, detail: String) -> some View {
        HStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(iconColor)
                .frame(width: 2.5)
                .padding(.vertical, 9)
                .padding(.leading, 9)

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 11.5))
                    .foregroundStyle(iconColor)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.leading, 9)
            .padding(.trailing, 11)
            .padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(DeckPalette.surface)
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(DeckPalette.surfaceSheen(for: scheme))
            }
        )
        .overlay(SpecularRimBorder(cornerRadius: 11, lineWidth: 0.85, emphasis: 1.05))
        .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.45), radius: 1.5, x: 0, y: 1)
    }

    private var newSessionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("目标工作区")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DeckPalette.textSecondary)

            Menu {
                Button("选择工作区") { ui.newProject = nil }
                if !allProjects.isEmpty {
                    Divider()
                    ForEach(allProjects) { project in
                        Button {
                            ui.newProject = project.id
                        } label: {
                            HStack {
                                Text(project.name)
                                if ui.newProject == project.id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 12.5))
                        .foregroundStyle(DeckPalette.accent)
                    Text(allProjects.first(where: { $0.id == ui.newProject })?.name ?? "选择 T3 工作区…")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(ui.newProject == nil ? DeckPalette.textTertiary : DeckPalette.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(DeckPalette.textTertiary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 1))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)

            if let selectedProject = allProjects.first(where: { $0.id == ui.newProject }) {
                Button {
                    onOpenNewSessionInHost(selectedProject.path)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 11.5))
                        Text("在 T3 中打开工作区")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            }

            Text("创建前需确认工作区和指令。")
                .font(.system(size: 11.5))
                .foregroundStyle(DeckPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))
    }

    private var noSelectionCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 22))
                .foregroundStyle(DeckPalette.textTertiary)
            Text("选择左侧会话查看详情。")
                .font(.system(size: 11.5))
                .foregroundStyle(DeckPalette.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 26)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))
    }

    private var composerCard: some View {
        let canSend = !isSending
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (newMode
                ? allProjects.contains(where: { $0.id == newProject })
                : (selectedSession != nil && selectedSession?.isStale != true))

        return VStack(alignment: .leading, spacing: 9) {
            ZStack(alignment: .topLeading) {
                if ui.prompt.isEmpty {
                    Text(newMode ? "描述要完成的任务…" : "输入指令…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(DeckPalette.textTertiary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $ui.prompt)
                    .accessibilityLabel(newMode ? "初始指令" : "发送指令")
                    .font(.system(size: 12.5))
                    .foregroundStyle(DeckPalette.textPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 108, maxHeight: 150)
            }
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                        .fill(DeckPalette.inputWell)
                    RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.black.opacity(scheme == .dark ? 0.22 : 0.035), Color.clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: scheme == .dark
                                ? [Color.black.opacity(0.32), Color.white.opacity(0.11)]
                                : [Color.black.opacity(0.13), Color.black.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.95
                    )
            )

            HStack(spacing: 10) {
                if !ui.prompt.isEmpty {
                    Button("清空") { ui.prompt = "" }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .buttonStyle(.plain)
                }
                Button {
                    if newMode, let project = allProjects.first(where: { $0.id == newProject }) {
                        onPrepareNew(project, prompt)
                    } else if !newMode {
                        onPrepareSend(prompt)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: newMode ? "sparkles" : "paperplane.fill")
                            .font(.system(size: 11.5))
                        Text(newMode ? "创建会话…" : "发送指令…")
                        Spacer(minLength: 4)
                        Text("⌘↩")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .opacity(0.75)
                    }
                }
                .buttonStyle(DeckProminentButtonStyle(
                    tint: DeckPalette.accent,
                    fullWidth: true
                ))
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }
}
