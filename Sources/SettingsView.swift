import AppKit
import SwiftUI

// MARK: - Commands Studio (C1–C7)

struct CommandsView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 2)
    private let hotkeyLetters = ["Q", "W", "E", "R", "T", "Y", "U"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Header Banner
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(DeckPalette.accentSoft)
                        Image(systemName: "command")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(DeckPalette.accent)
                    }
                    .frame(width: 36, height: 36)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("自定义命令键")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(DeckPalette.textPrimary)
                        Text("配置 7 个高频 Prompt 宏键（C1–C7）；触发后仅准备草稿，需二次确认才发送至 T3。")
                            .font(.system(size: 12))
                            .foregroundStyle(DeckPalette.textSecondary)
                    }

                    Spacer()

                    Button {
                        store.edit(.resetCommands)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 11, weight: .semibold))
                            Text("恢复默认命令")
                        }
                    }
                    .buttonStyle(DeckSecondaryButtonStyle())
                }

                // Symmetric 4x2 Grid (C1–C7 + Quick Guide Card)
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(Array(store.preferences.commands.enumerated()), id: \.element.id) { index, command in
                        commandEditorCard(index: index, command: command)
                    }
                    commandGuideCard
                }
            }
            .padding(20)
        }
    }

    private func commandEditorCard(index: Int, command: DeckCommand) -> some View {
        let letter = hotkeyLetters.indices.contains(index) ? hotkeyLetters[index] : nil
        let canDraft = store.selection != nil && store.selection?.stale != true && !store.isSending
        let currentPrompt = store.preferences.commands.first(where: { $0.id == command.id })?.prompt ?? command.prompt

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                KeycapBadge(text: "C\(index + 1)", highlighted: false, fontSize: 11)
                if let letter {
                    Text("⌃⌥⌘\(letter)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                }
                Spacer()
                Button {
                    store.input(.command(index))
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "paperplane")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("测试草稿")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .disabled(!canDraft)
                .help(canDraft ? "使用当前选中的会话生成确认草稿" : "请先在控制台选择一个有效会话")
            }

            // Title input
            HStack(spacing: 6) {
                Image(systemName: "tag")
                    .font(.system(size: 10.5))
                    .foregroundStyle(DeckPalette.textTertiary)
                TextField("命令名称", text: Binding(
                    get: { store.preferences.commands.first(where: { $0.id == command.id })?.title ?? command.title },
                    set: { value in store.edit(.commandTitle(command.id, value)) }
                ))
                .textFieldStyle(.plain)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(DeckPalette.textPrimary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))

            // Prompt input
            TextEditor(text: Binding(
                get: { store.preferences.commands.first(where: { $0.id == command.id })?.prompt ?? command.prompt },
                set: { value in store.edit(.commandPrompt(command.id, value)) }
            ))
            .font(.system(size: 12))
            .foregroundStyle(DeckPalette.textPrimary)
            .scrollContentBackground(.hidden)
            .padding(6)
            .frame(height: 76)
            .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))

            HStack {
                Text("自动保存")
                    .font(.system(size: 10))
                    .foregroundStyle(DeckPalette.textTertiary)
                Spacer()
                Text("\(currentPrompt.count) 字符")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(DeckPalette.textTertiary)
            }
        }
        .padding(14)
        .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))
        .shadow(color: DeckPalette.cardShadow(for: scheme), radius: scheme == .dark ? 8 : 5, x: 0, y: 2)
    }

    private var commandGuideCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(DeckPalette.accentSoft)
                    Image(systemName: "keyboard.badge.ellipsis")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DeckPalette.accent)
                }
                .frame(width: 28, height: 28)

                Text("触发方式与安全边界")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
            }

            VStack(alignment: .leading, spacing: 8) {
                guideBullet(icon: "hand.tap", text: "在「控制台」底部 4×2 宏键区直接点击触发")
                guideBullet(icon: "command", text: "开启全局快捷键后，按 ⌃⌥⌘ + Q/W/E/R/T/Y/U 呼出对应草稿")
                guideBullet(icon: "keyboard", text: "连接 MADE90 时，可将 ACT06–ACT12 功能键映射至 C1–C7")
                guideBullet(icon: "checkmark.shield", text: "所有触发方式均只生成确认草稿，绝不静默发送或自动审批")
            }

            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(DeckPalette.surfaceRecessed.opacity(scheme == .dark ? 0.65 : 0.60))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(DeckPalette.borderStrong, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        )
    }

    private func guideBullet(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(DeckPalette.accent)
                .frame(width: 15)
                .padding(.top, 2)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(DeckPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Studio Settings View

struct SettingsView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    @ObservedObject var ui: DeckViewState
    @StateObject private var permissions = DeckPermissionsMonitor()
    let openLighting: () -> Void

    private var projectPath: String {
        get { ui.projectPath }
        nonmutating set { ui.projectPath = newValue }
    }
    private var profileName: String {
        get { ui.profileName }
        nonmutating set { ui.profileName = newValue }
    }

    private let slotGridColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                permissionsSection
                projectsSection
                slotBindingSection
                hardwareSection
                syncAndHotkeysSection
                profilesSection
            }
            .padding(20)
        }
        .onAppear { permissions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
        }
        .onChange(of: permissions.snapshot) { _, _ in
            store.preferencesChanged?()
        }
    }

    // MARK: - 0. System Permissions & Quick Authorization

    private var permissionsSection: some View {
        let requirements = DeckPermissionRequirement.evaluate(
            snapshot: permissions.snapshot,
            preferences: store.preferences
        )
        let missingRequired = requirements.filter(\.needsAttention).count
        let granted = permissions.snapshot.grantedCount
        let total = permissions.snapshot.totalCount
        let summaryHex = missingRequired > 0 ? "F59E0B" : "22C55E"

        return StudioSectionCard(
            "系统权限与授权",
            subtitle: "按功能按需授权；基础会话监控、指令确认与全局快捷键 ⌃⌥⌘ 无需额外权限。",
            icon: "checkmark.shield.fill",
            accent: Color(deckHex: missingRequired > 0 ? "F59E0B" : "10B981"),
            trailing: {
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color(deckHex: summaryHex))
                            .frame(width: 6.5, height: 6.5)
                        Text(missingRequired > 0 ? "待授权 \(missingRequired) 项" : "当前已就绪 · \(granted)/\(total)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.deckInk(hex: summaryHex, scheme: scheme))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.deckTintFill(hex: summaryHex, scheme: scheme, emphasis: 1.1), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.deckInk(hex: summaryHex, scheme: scheme).opacity(0.22), lineWidth: 0.75)
                    )

                    Button {
                        permissions.refresh()
                        store.preferencesChanged?()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("重新检测")
                        }
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    .help("立即重新检测辅助功能、输入监控与通知权限状态")
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 8) {
                    ForEach(requirements, id: \.kind) { req in
                        permissionRow(req)
                    }
                }

                if let note = permissions.statusNote {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(DeckPalette.accent)
                            .padding(.top, 1)
                        Text(note)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(DeckPalette.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8.5)
                    .background(DeckPalette.accentSoft.opacity(scheme == .dark ? 0.65 : 0.75), in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                            .strokeBorder(DeckPalette.accent.opacity(0.28), lineWidth: 0.85)
                    )
                }

                StudioDivider()

                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: permissions.signingStatus.isStable ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(permissions.signingStatus.isStable ? Color(deckHex: "10B981") : Color(deckHex: "F59E0B"))
                        Text(permissions.signingStatus.isStable
                             ? "已用稳定证书签名（重编译授权不失效）；若系统里仍勾着旧版却无效，请先点「清理旧授权」。"
                             : "当前为临时 ad-hoc 签名：每次重编译需点「清理旧授权」或删掉旧条目后重勾并重启。")
                            .font(.system(size: 11))
                            .foregroundStyle(DeckPalette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 6)

                    Button {
                        permissions.resetStaleTCCEntries()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "eraser")
                                .font(.system(size: 10.5, weight: .medium))
                            Text("清理旧授权")
                        }
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    .help("运行系统 tccutil 清除旧签名残留的辅助功能与输入监控缓存，解决“已勾选但不生效”")

                    Button {
                        permissions.revealAppInFinder()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                                .font(.system(size: 10.5, weight: .medium))
                            Text("访达定位")
                        }
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    .help("在访达中定位 AgentDeck.app，方便拖拽添加到系统隐私列表")

                    let highlightRelaunch = requirements.contains { $0.kind == .inputMonitoring && $0.needsAttention }
                    Button {
                        permissions.relaunchApp()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("重启应用")
                        }
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .strokeBorder(highlightRelaunch ? Color(deckHex: "F59E0B").opacity(0.55) : .clear, lineWidth: 1)
                    )
                    .help("安全释放键盘连接并重启 AgentDeck，使新授予的「输入监控」权限立即生效")
                }
            }
        }
    }

    private func permissionRow(_ req: DeckPermissionRequirement) -> some View {
        let badgeHex: String = req.status.isGranted ? "22C55E" : (req.needsAttention ? "F59E0B" : "9BA2AD")
        let badgeInk = Color.deckInk(hex: badgeHex, scheme: scheme)
        let iconTint = req.status.isGranted
            ? Color(deckHex: "10B981")
            : (req.needsAttention ? Color(deckHex: "F59E0B") : DeckPalette.textSecondary)

        return HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        req.status.isGranted
                            ? Color(deckHex: "10B981").opacity(scheme == .dark ? 0.18 : 0.12)
                            : (req.needsAttention
                                ? Color(deckHex: "F59E0B").opacity(scheme == .dark ? 0.20 : 0.13)
                                : DeckPalette.surface)
                    )
                Image(systemName: req.kind.icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(iconTint)
            }
            .frame(width: 34, height: 34)
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        req.needsAttention ? Color(deckHex: "F59E0B").opacity(0.32) : DeckPalette.border,
                        lineWidth: 0.75
                    )
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(req.kind.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)

                    // Status pill
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Color(deckHex: badgeHex))
                            .frame(width: 5.5, height: 5.5)
                        Text(req.status.badgeTitle)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(badgeInk)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.deckTintFill(hex: badgeHex, scheme: scheme, emphasis: 1.0), in: Capsule())

                    // Contextual usage chip
                    Text(req.reasonBadge)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(req.needsAttention ? badgeInk : DeckPalette.textTertiary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(DeckPalette.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))
                }

                Text(req.kind.scopeSummary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if req.needsAttention && req.kind.requiresRestartAfterGrant {
                    Text("勾选授权后需点击下方「重启应用」生效 · \(req.kind.settingsPathHint)")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.deckInk(hex: "F59E0B", scheme: scheme))
                }
            }

            Spacer(minLength: 10)

            if req.needsAttention {
                Button {
                    permissions.requestOrOpen(req.kind) {
                        store.preferencesChanged?()
                    }
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: req.kind == .notifications && req.status == .notDetermined ? "bell.badge" : "arrow.up.forward.app")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(req.primaryActionTitle)
                    }
                }
                .buttonStyle(DeckProminentButtonStyle(tint: DeckPalette.accent, compact: true))
                .help(req.kind.settingsPathHint)
            } else {
                Button {
                    permissions.requestOrOpen(req.kind) {
                        store.preferencesChanged?()
                    }
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: req.status.isGranted ? "gearshape" : "arrow.up.forward.app")
                            .font(.system(size: 10.5, weight: .medium))
                        Text(req.primaryActionTitle)
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .help(req.kind.settingsPathHint)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(
                    req.needsAttention
                        ? Color.deckTintFill(hex: "F59E0B", scheme: scheme, emphasis: 0.55)
                        : DeckPalette.surfaceRecessed.opacity(0.62)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    req.needsAttention ? Color(deckHex: "F59E0B").opacity(0.36) : DeckPalette.border,
                    lineWidth: req.needsAttention ? 1 : 0.75
                )
        )
    }

    // MARK: - 1. T3 Projects

    private var projectsSection: some View {
        StudioSectionCard(
            "T3 项目与工作区",
            subtitle: "AgentDeck 仅以只读方式监控这些项目目录，不修改 T3 注册表。",
            icon: "folder.badge.gearshape",
            trailing: {
                Text("\(store.allProjects.count) 个监控中")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(DeckPalette.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(DeckPalette.accentSoft, in: Capsule())
            }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                StudioToggleRow(
                    title: "监听全局 T3 工程（自动发现本机全部 T3 项目）",
                    subtitle: store.preferences.watchAllT3Projects
                        ? "已开启自动发现，T3 新建工程后自动生效，无需逐个添加。"
                        : "已关闭自动发现，仅监听下方手动添加的目录。",
                    isOn: Binding(
                        get: { store.preferences.watchAllT3Projects },
                        set: { value in store.edit(.watchAllT3Projects(value)) }
                    )
                )

                // Discovered project chips preview when auto-watch is on
                if store.preferences.watchAllT3Projects && !store.discoveredProjects.isEmpty {
                    HStack(spacing: 6) {
                        Text("自动发现")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(DeckPalette.textTertiary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(store.discoveredProjects) { project in
                                    HStack(spacing: 4) {
                                        Image(systemName: "folder.fill")
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(DeckPalette.accent)
                                        Text(project.name)
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(DeckPalette.textPrimary)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(DeckPalette.surfaceRecessed, in: Capsule())
                                    .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))
                                    .help(project.path)
                                }
                            }
                        }
                    }
                }

                // Manually added projects list
                if !store.preferences.projects.isEmpty {
                    StudioDivider()
                    VStack(spacing: 6) {
                        ForEach(store.preferences.projects) { project in
                            HStack(spacing: 10) {
                                Image(systemName: "folder.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(DeckPalette.accent)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(project.name)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(DeckPalette.textPrimary)
                                    Text(project.path)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(DeckPalette.textTertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Button {
                                    store.removeProject(project.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
                                .help("仅从 AgentDeck 移除")
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background(DeckPalette.surfaceRecessed.opacity(0.65), in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                        }
                    }
                }

                // Add extra project path bar
                HStack(spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 12))
                            .foregroundStyle(DeckPalette.textTertiary)
                        TextField("手动添加额外项目路径（可选）", text: $ui.projectPath)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7.5)
                    .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 1))

                    Button("添加") {
                        if store.addProject(projectPath) { projectPath = "" }
                    }
                    .buttonStyle(DeckProminentButtonStyle(compact: true))
                    .disabled(projectPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("选择文件夹…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK, let url = panel.url {
                            store.addProject(url.path)
                        }
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                }
            }
        }
    }

    // MARK: - 2. Visual 3x2 Slot Binding Grid

    private var slotBindingSection: some View {
        StudioSectionCard(
            "槽位 A1–A6 工程绑定",
            subtitle: "未绑定时按下直接触发 T3 的 ⌘1–6 快捷键；绑定后按下对应键直达该工程最新会话或新建。",
            icon: "square.grid.3x2.fill"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                StudioToggleRow(
                    title: "槽位实时排序（与 T3 左侧活跃列表同步）",
                    subtitle: "控制面板卡片与 A1–A6 键位状态灯按 T3 活跃顺序实时同步。",
                    isOn: Binding(
                        get: { store.preferences.liveSlotOrder },
                        set: { value in store.edit(.liveSlotOrder(value)) }
                    )
                )

                StudioDivider()

                LazyVGrid(columns: slotGridColumns, spacing: 10) {
                    ForEach(0..<SessionBoard.size, id: \.self) { index in
                        slotBinderTile(index)
                    }
                }
            }
        }
    }

    private func slotBinderTile(_ index: Int) -> some View {
        let bound = store.preferences.slotProject(at: index)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                KeycapBadge(text: "A\(index + 1)", highlighted: bound != nil, fontSize: 10.5)
                Spacer()
                Text(bound != nil ? "已固定工程" : "自动匹配")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(bound != nil ? DeckPalette.accent : DeckPalette.textTertiary)
            }

            Menu {
                Button {
                    store.bindSlot(index, to: nil)
                } label: {
                    HStack {
                        Text("跟随 T3 快捷键 ⌘\(index + 1)")
                        if bound == nil { Image(systemName: "checkmark") }
                    }
                }
                if !store.allProjects.isEmpty {
                    Divider()
                    ForEach(store.allProjects) { project in
                        Button {
                            store.bindSlot(index, to: project)
                        } label: {
                            HStack {
                                Text(project.name)
                                if bound?.path == project.path { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: bound != nil ? "folder.fill" : "sparkles")
                        .font(.system(size: 10.5))
                        .foregroundStyle(bound != nil ? DeckPalette.accent : DeckPalette.textTertiary)
                    Text(bound?.name ?? "默认 ⌘\(index + 1)")
                        .font(.system(size: 12, weight: bound != nil ? .semibold : .medium))
                        .foregroundStyle(bound != nil ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(DeckPalette.textTertiary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6.5)
                .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 0.9))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(bound != nil ? DeckPalette.accentSoft.opacity(scheme == .dark ? 0.5 : 0.45) : DeckPalette.surfaceRecessed.opacity(0.62))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(bound != nil ? DeckPalette.accent.opacity(0.42) : DeckPalette.border, lineWidth: 1)
        )
    }

    // MARK: - 3. MADE90 Hardware Integration

    private var hardwareSection: some View {
        StudioSectionCard(
            "实体 MADE90 硬件接入",
            subtitle: "原生有线 USB Codex 协议（0xFF00）与顶部 201 颗氛围光幕（0xFF60）",
            icon: "keyboard.fill",
            accent: Color(deckHex: "8B5CF6"),
            trailing: {
                HStack(spacing: 6) {
                    hardwareBadge("0xFF00", enabled: store.preferences.nativeKeyboard)
                    hardwareBadge("0xFF60", enabled: store.preferences.nativeAmbient)
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                StudioToggleRow(
                    title: "启用 MADE90 原生键盘接入（0xFF00）",
                    subtitle: store.hardwareMessage,
                    isOn: Binding(
                        get: { store.preferences.nativeKeyboard },
                        set: { value in store.edit(.nativeKeyboard(value)) }
                    )
                )

                StudioToggleRow(
                    title: "将 ACT06–ACT12 功能键映射到命令 1–7（仅准备草稿）",
                    subtitle: "触发后弹出确认弹窗，不会未经确认直接发送。",
                    isOn: Binding(
                        get: { store.preferences.nativeCommands },
                        set: { value in store.edit(.nativeCommands(value)) }
                    ),
                    disabled: !store.preferences.nativeKeyboard
                )

                StudioDivider()

                StudioToggleRow(
                    title: "启用顶部 201 颗氛围灯控制（0xFF60）",
                    subtitle: store.ambientMessage,
                    isOn: Binding(
                        get: { store.preferences.nativeAmbient },
                        set: { value in store.edit(.nativeAmbient(value)) }
                    )
                )

                // Quick-jump Studio Banner to Lighting Tab
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(DeckPalette.hardwareStage)
                        Image(systemName: "sparkles")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color(deckHex: "58A7FF"))
                    }
                    .frame(width: 34, height: 34)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("光幕颜色、动效优先级与 6 键配色")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(DeckPalette.textPrimary)
                        Text("在「灯光」工作室实时预览 201 颗光幕动效并微调缓动过渡。")
                            .font(.system(size: 11))
                            .foregroundStyle(DeckPalette.textSecondary)
                    }
                    Spacer()
                    Button {
                        openLighting()
                    } label: {
                        HStack(spacing: 5) {
                            Text("打开灯光工作室")
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10.5, weight: .bold))
                        }
                    }
                    .buttonStyle(DeckProminentButtonStyle(compact: true))
                }
                .padding(11)
                .background(DeckPalette.surfaceRecessed.opacity(0.68), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))
            }
        }
    }

    private func hardwareBadge(_ code: String, enabled: Bool) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(enabled ? Color(deckHex: "22C55E") : DeckPalette.textTertiary.opacity(0.45))
                .frame(width: 6, height: 6)
            Text(code)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(enabled ? DeckPalette.textPrimary : DeckPalette.textTertiary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(DeckPalette.surfaceRecessed, in: Capsule())
        .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))
    }

    // MARK: - 4. Sync, Hotkeys & Notifications

    private var syncAndHotkeysSection: some View {
        StudioSectionCard(
            "同步频率、全局快捷键与通知",
            subtitle: "配置后台轮询节奏、系统级热键和状态变更通知。",
            icon: "bolt.horizontal.circle.fill",
            accent: Color(deckHex: "F59E0B")
        ) {
            VStack(alignment: .leading, spacing: 12) {
                // Refresh interval pill row
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("T3 轮询刷新间隔")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(DeckPalette.textPrimary)
                        Text("间隔越短状态越实时，同时略微增加本地 CLI 调用频次。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        ForEach(DeckPreferences.refreshIntervals, id: \.self) { interval in
                            let active = store.preferences.refreshSeconds == interval
                            Button {
                                store.edit(.refreshInterval(interval))
                            } label: {
                                Text("\(Int(interval))s")
                                    .font(.system(size: 11.5, weight: active ? .bold : .medium, design: .monospaced))
                                    .foregroundStyle(active ? DeckPalette.accent : DeckPalette.textSecondary)
                                    .frame(width: 42, height: 26)
                                    .background(
                                        active ? DeckPalette.accentSoft : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                            .strokeBorder(active ? DeckPalette.accent.opacity(0.45) : .clear, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                }

                StudioDivider()

                StudioToggleRow(
                    title: "启用全局快捷键（统一前缀 ⌃⌥⌘）",
                    subtitle: store.hotkeyMessage ?? "支持组合键映射的实体键盘可直接使用以下热键；不区分键盘来源。",
                    isOn: Binding(
                        get: { store.preferences.globalHotkeys },
                        set: { value in store.edit(.hotkeys(value)) }
                    )
                )

                // Visual Shortcut Cheat-Sheet Strip
                HStack(spacing: 8) {
                    shortcutChip(keys: "⌃⌥⌘ 1–6", label: "选择 Agent")
                    shortcutChip(keys: "⌃⌥⌘ Q–U", label: "命令 1–7")
                    shortcutChip(keys: "⌃⌥⌘ [ ]", label: "翻页")
                    shortcutChip(keys: "⌃⌥⌘ 0", label: "刷新")
                    shortcutChip(keys: "⌃⌥⌘ D", label: "控制台")
                }

                StudioDivider()

                StudioToggleRow(
                    title: "任务完成、等待处理或失败时发送系统通知",
                    subtitle: "锁屏及横幅通知不暴露项目或线程名，保障工作区隐私。",
                    isOn: Binding(
                        get: { store.preferences.notifications },
                        set: { value in store.edit(.notifications(value)) }
                    )
                )
            }
        }
    }

    private func shortcutChip(keys: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            KeycapBadge(text: keys, fontSize: 10.5)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(DeckPalette.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DeckPalette.surfaceRecessed.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
    }

    // MARK: - 5. Profiles

    private var profilesSection: some View {
        StudioSectionCard(
            "配置档 Profiles",
            subtitle: "一键保存并切换当前 7 个快捷命令、状态灯配色以及顶部光幕动效方案。",
            icon: "tray.full.fill",
            accent: Color(deckHex: "10B981")
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textTertiary)
                        TextField("输入新配置档名称（如：夜间专注 / Code Review）", text: $ui.profileName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7.5)
                    .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 1))

                    Button("保存当前配置") {
                        if store.edit(.saveProfile(profileName)) { profileName = "" }
                    }
                    .buttonStyle(DeckProminentButtonStyle(compact: true))
                    .disabled(profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if store.preferences.profiles.isEmpty {
                    Text("尚未保存配置档。输入名称后可将当前命令键和灯光方案存为快照。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DeckPalette.textTertiary)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 7) {
                        ForEach(store.preferences.profiles) { profile in
                            let cfg = profile.lighting ?? .standard
                            HStack(spacing: 10) {
                                HStack(spacing: 4) {
                                    ForEach([AmbientStateKey.error, .waiting, .running, .idle], id: \.self) { k in
                                        StatusLEDOrb(hex: cfg.rule(for: k).color, size: 6.5, active: true, pulse: false)
                                            .frame(width: 9, height: 9)
                                    }
                                }
                                Text(profile.name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(DeckPalette.textPrimary)
                                Text("\(profile.commands.count) 命令")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(DeckPalette.textTertiary)
                                Spacer()
                                Button("应用") { store.edit(.applyProfile(profile.id)) }
                                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                                Button {
                                    store.edit(.removeProfile(profile.id))
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background(DeckPalette.surfaceRecessed.opacity(0.65), in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                        }
                    }
                }
            }
        }
    }
}
