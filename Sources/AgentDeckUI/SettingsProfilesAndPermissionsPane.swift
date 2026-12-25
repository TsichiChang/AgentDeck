import AgentDeckDomain
import AgentDeckRuntime
import SwiftUI

// MARK: - Pure Permissions Ordering & Troubleshooting Helpers

public enum SettingsPermissionsOrdering {
    /// Places permissions needing attention at the top while preserving original order within each group.
    public static func prioritized(_ requirements: [DeckPermissionRequirement]) -> [DeckPermissionRequirement] {
        requirements.filter(\.needsAttention) + requirements.filter { !$0.needsAttention }
    }

    public static func defaultTroubleshootingExpanded(
        missingPermissionCount: Int,
        signingIsStable: Bool,
        highlightedEntryID: String?
    ) -> Bool {
        missingPermissionCount > 0 || !signingIsStable || highlightedEntryID == "perm-tcc-reset"
    }
}

// MARK: - Pane 6: Profiles

struct SettingsProfilesPane: View {
    let store: DeckStore
    @ObservedObject private var preferencesSlice: DeckPreferencesSlice
    @ObservedObject var navigation: SettingsNavigationState

    @State private var profileName = ""
    @State private var pendingDeleteProfile: DeckProfile?

    @MainActor
    init(store: DeckStore, navigation: SettingsNavigationState) {
        self.store = store
        self.preferencesSlice = store.preferencesSlice
        self.navigation = navigation
    }

    private var preferences: DeckPreferences {
        preferencesSlice.preferences
    }

    var body: some View {
        StudioSectionCard(
            "保存当前设置",
            subtitle: "方案包含命令、配色和灯效，可从菜单栏切换。",
            icon: "tray.full.fill"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textTertiary)
                        TextField("方案名称", text: $profileName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7.5)
                    .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 1))

                    Button("保存") {
                        guard let name = profileName.nonEmptyTrimmed else { return }
                        if store.edit(.saveProfile(name)) {
                            profileName = ""
                            navigation.showNotice("已保存配置方案「\(name)」")
                        }
                    }
                    .buttonStyle(DeckProminentButtonStyle(compact: true))
                    .disabled(profileName.nonEmptyTrimmed == nil)
                }

                if preferences.profiles.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "tray")
                            .font(.system(size: 18))
                            .foregroundStyle(DeckPalette.textTertiary)
                        Text("暂无已保存的方案")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(DeckPalette.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
                    .background(DeckPalette.surfaceRecessed.opacity(0.45), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                } else {
                    VStack(spacing: 7) {
                        ForEach(preferences.profiles) { profile in
                            let cfg = profile.lighting ?? .standard
                            let isCurrentMatch = profile.matches(preferences)
                            HStack(spacing: 10) {
                                HStack(spacing: 4) {
                                    ForEach([AmbientStateKey.error, .waitingInput, .finished, .working, .idle], id: \.self) { k in
                                        StatusLEDOrb(hex: cfg.rule(for: k).color, size: 6.5, active: true, pulse: false)
                                            .frame(width: 9, height: 9)
                                    }
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(profile.name)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(DeckPalette.textPrimary)
                                        if isCurrentMatch {
                                            QuietStatusLabel(title: "使用中", dotColor: DeckPalette.accent, textColor: DeckPalette.textSecondary)
                                        }
                                    }
                                    Text("\(profile.commands.count) 个命令 · 亮度 \(Int((cfg.brightness * 100).rounded()))%")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(DeckPalette.textTertiary)
                                }
                                Spacer()
                                Button("更新") {
                                    if store.edit(.updateProfile(profile.id)) {
                                        navigation.showNotice("已更新「\(profile.name)」")
                                    }
                                }
                                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                                .help("用当前设置覆盖这个方案")

                                Button("应用") {
                                    if store.edit(.applyProfile(profile.id)) {
                                        navigation.showNotice("已切换至「\(profile.name)」")
                                    }
                                }
                                .buttonStyle(DeckProminentButtonStyle(compact: true))
                                .disabled(isCurrentMatch)

                                Button {
                                    pendingDeleteProfile = profile
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                                .help("删除「\(profile.name)」")
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 9)
                            .background(
                                DeckPalette.surfaceRecessed.opacity(0.65),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(isCurrentMatch ? DeckPalette.borderStrong : DeckPalette.border, lineWidth: 0.85)
                            )
                        }
                    }
                }
            }
        }
        .settingsSearchHighlight(["profiles-save"], highlightedID: navigation.highlightedEntryID)
        .alert("删除配置方案", isPresented: Binding(
            get: { pendingDeleteProfile != nil },
            set: { if !$0 { pendingDeleteProfile = nil } }
        ), presenting: pendingDeleteProfile) { profile in
            Button("取消", role: .cancel) { pendingDeleteProfile = nil }
            Button("删除", role: .destructive) {
                if store.edit(.removeProfile(profile.id)) {
                    navigation.showNotice("已删除配置方案「\(profile.name)」")
                }
                pendingDeleteProfile = nil
            }
        } message: { profile in
            Text("确定要删除配置方案「\(profile.name)」吗？此操作无法撤销。")
        }
    }
}

// MARK: - Pane 7: Permissions & Security

struct SettingsPermissionsPane: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var permissions: DeckPermissionsMonitor
    @ObservedObject var navigation: SettingsNavigationState
    let permissionRequirements: [DeckPermissionRequirement]

    @State private var troubleshootingExpandedOverride: Bool? = nil
    @State private var confirmResetTCC = false

    private var missingPermissionCount: Int {
        permissionRequirements.filter(\.needsAttention).count
    }

    private var isTroubleshootingExpanded: Bool {
        troubleshootingExpandedOverride ?? SettingsPermissionsOrdering.defaultTroubleshootingExpanded(
            missingPermissionCount: missingPermissionCount,
            signingIsStable: permissions.signingStatus.isStable,
            highlightedEntryID: navigation.highlightedEntryID
        )
    }

    private var isResetHighlighted: Bool {
        navigation.highlightedEntryID == "perm-tcc-reset"
    }

    var body: some View {
        let sortedRequirements = SettingsPermissionsOrdering.prioritized(permissionRequirements)

        return VStack(alignment: .leading, spacing: 14) {
            StudioSectionCard(
                "应用权限",
                subtitle: "查看会话状态和录制快捷键无需额外授权。",
                icon: "checkmark.shield.fill"
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(sortedRequirements, id: \.kind) { req in
                        permissionRow(req)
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
                        .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                                .strokeBorder(DeckPalette.borderStrong, lineWidth: 0.85)
                        )
                    }
                }
            }
            .settingsSearchHighlight(["perm-accessibility", "perm-notifications"], highlightedID: navigation.highlightedEntryID)

            // Smart Progressive Troubleshooting Card: auto-expands when issues exist, collapses cleanly when healthy
            VStack(alignment: .leading, spacing: isTroubleshootingExpanded ? 12 : 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        troubleshootingExpandedOverride = !isTroubleshootingExpanded
                    }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: permissions.signingStatus.isStable ? "checkmark.seal" : "exclamationmark.triangle")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(permissions.signingStatus.isStable ? DeckPalette.textSecondary : DeckPalette.signalAmber)
                            .frame(width: 20, height: 20)
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("授权问题排查")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(DeckPalette.textPrimary)
                            Text(permissions.signingStatus.isStable ? "应用已签名" : "临时签名，重新构建后可能需要再次授权")
                                .font(.system(size: 11))
                                .foregroundStyle(DeckPalette.textSecondary)
                        }
                        Spacer()
                        Image(systemName: isTroubleshootingExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isTroubleshootingExpanded {
                    StudioDivider()
                    HStack(spacing: 8) {
                        Button {
                            confirmResetTCC = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "eraser")
                                    .font(.system(size: 11, weight: .medium))
                                Text("重置辅助功能授权")
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        .help("重置后需重新授权")

                        Button {
                            permissions.revealAppInFinder()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "folder")
                                    .font(.system(size: 11, weight: .medium))
                                Text("在访达中显示")
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        .help("在访达中显示 AgentDeck.app")

                        Spacer()

                        Button {
                            permissions.relaunchApp()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("重启应用")
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        .help("断开 MADE90 后重启 AgentDeck")
                    }
                }
            }
            .padding(16)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(DeckPalette.surface)
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(DeckPalette.surfaceSheen(for: scheme))
                }
            )
            .overlay(
                Group {
                    if isResetHighlighted {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(DeckPalette.accent.opacity(0.65), lineWidth: 2)
                    } else {
                        SpecularRimBorder(cornerRadius: 14, lineWidth: 0.9, emphasis: 1.0)
                    }
                }
            )
            .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.55), radius: 1, x: 0, y: 0.5)
            .shadow(color: DeckPalette.cardShadow(for: scheme), radius: scheme == .dark ? 8 : 5, x: 0, y: 2)
        }
        .alert("重置辅助功能授权", isPresented: $confirmResetTCC) {
            Button("取消", role: .cancel) {}
            Button("重置授权", role: .destructive) {
                permissions.resetStaleTCCEntries()
            }
        } message: {
            Text("重置后，需要在系统设置中重新允许 AgentDeck 使用辅助功能。")
        }
    }

    private func permissionRow(_ req: DeckPermissionRequirement) -> some View {
        let dotColor: Color = req.status.isGranted
            ? DeckPalette.signalGreen
            : (req.needsAttention ? DeckPalette.signalAmber : DeckPalette.textTertiary.opacity(0.5))
        let statusColor: Color = req.needsAttention ? DeckPalette.signalAmber : DeckPalette.textSecondary

        return HStack(spacing: 0) {
            if req.needsAttention {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(DeckPalette.signalAmber)
                    .frame(width: 2.5)
                    .padding(.vertical, 10)
                    .padding(.leading, 9)
            }

            HStack(alignment: .center, spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(DeckPalette.surface)
                    Image(systemName: req.kind.icon)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(req.needsAttention ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                }
                .frame(width: 30, height: 30)
                .overlay(SpecularRimBorder(cornerRadius: 7.5, lineWidth: 0.75, emphasis: 0.9))

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 8) {
                        Text(req.kind.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DeckPalette.textPrimary)

                        QuietStatusLabel(title: req.status.badgeTitle, dotColor: dotColor, textColor: statusColor)

                        if req.needsAttention {
                            Text("· \(req.reasonBadge)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(DeckPalette.textTertiary)
                                .lineLimit(1)
                        }
                    }

                    if req.needsAttention {
                        Text(req.kind.scopeSummary)
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 8)

                if req.needsAttention {
                    Button {
                        permissions.requestOrOpen(req.kind)
                    } label: {
                        Text(req.primaryActionTitle)
                    }
                    .buttonStyle(DeckProminentButtonStyle(tint: DeckPalette.accent, compact: true))
                    .help(req.kind.settingsPathHint)
                } else {
                    Button {
                        permissions.requestOrOpen(req.kind)
                    } label: {
                        Text(req.status.isGranted ? "管理" : "前往设置")
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    .help("\(req.kind.scopeSummary)（\(req.kind.settingsPathHint)）")
                }
            }
            .padding(.leading, req.needsAttention ? 9 : 12)
            .padding(.trailing, 12)
            .padding(.vertical, req.needsAttention ? 10.5 : 8.5)
        }
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                    .fill(req.needsAttention ? DeckPalette.surfaceElevated : DeckPalette.surfaceRecessed.opacity(0.55))
                if req.needsAttention {
                    RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                        .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                }
            }
        )
        .overlay(
            Group {
                if req.needsAttention {
                    SpecularRimBorder(cornerRadius: 10.5, lineWidth: 0.9, emphasis: 1.1)
                } else {
                    RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                        .strokeBorder(DeckPalette.border, lineWidth: 0.75)
                }
            }
        )
        .shadow(color: req.needsAttention ? DeckPalette.contactShadow(for: scheme).opacity(0.45) : .clear, radius: 1.5, x: 0, y: 1)
        .help(req.needsAttention ? "" : req.kind.scopeSummary)
    }
}
