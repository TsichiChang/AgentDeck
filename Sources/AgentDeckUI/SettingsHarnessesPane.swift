import AgentDeckDomain
import AgentDeckRuntime
import AppKit
import SwiftUI

// MARK: - Pane 2: Managed Setup, Per-Launch Plugins & T3 Host Integration

struct SettingsHarnessesPane: View {
    let store: DeckStore
    @ObservedObject private var preferencesSlice: DeckPreferencesSlice
    @ObservedObject var navigation: SettingsNavigationState
    @ObservedObject var harnessOnboarding: HarnessOnboardingController
    @State private var expandedPreviewPaths: Set<String> = []

    @MainActor
    init(
        store: DeckStore,
        navigation: SettingsNavigationState,
        harnessOnboarding: HarnessOnboardingController
    ) {
        self.store = store
        self.preferencesSlice = store.preferencesSlice
        self.navigation = navigation
        self.harnessOnboarding = harnessOnboarding
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StudioSectionCard(
                "会话监控",
                subtitle: "接入后可实时接收状态变化。写入前自动备份原文件。",
                icon: "point.3.connected.trianglepath.dotted",
                trailing: {
                    HStack(spacing: 6) {
                        Button("预览批量接入") {
                            Task { await harnessOnboarding.previewSetup() }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        .disabled(harnessOnboarding.isBusy)

                        Button("批量接入") {
                            Task {
                                await harnessOnboarding.applySetup()
                                if harnessOnboarding.errorMessage == nil {
                                    navigation.showNotice("已更新接入配置")
                                }
                            }
                        }
                        .buttonStyle(DeckProminentButtonStyle(compact: true))
                        .disabled(harnessOnboarding.isBusy)
                    }
                }
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    if let error = harnessOnboarding.errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.octagon.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(DeckPalette.signalRed)
                            Text(error)
                                .font(.system(size: 11.5))
                                .foregroundStyle(DeckPalette.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                        }
                        .padding(10)
                        .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }

                    if let backupDir = harnessOnboarding.lastBackupDirectory {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "archivebox.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(DeckPalette.signalGreen)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("已备份 \(harnessOnboarding.lastBackups.count) 个文件")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(DeckPalette.textPrimary)
                                Text(backupDir)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(DeckPalette.textSecondary)
                                    .textSelection(.enabled)
                            }
                            Spacer(minLength: 6)
                            Button("在访达中打开") {
                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: backupDir)
                            }
                            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        }
                        .padding(10)
                        .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                    }

                    if let preview = harnessOnboarding.activePreviewPlan {
                        harnessPlanPreviewCard(preview)
                    }

                    if let report = harnessOnboarding.report {
                        VStack(spacing: 9) {
                            ForEach(report.harnesses) { item in
                                harnessStatusRow(item, runtime: report.repo.repoDir)
                            }
                        }

                        if report.harnesses.contains(where: \.hasManagedConfig) {
                            HStack {
                                Text("移除接入时会保留你的自定义配置。")
                                    .font(.system(size: 11))
                                    .foregroundStyle(DeckPalette.textTertiary)
                                Spacer()
                                Button("预览全部移除") {
                                    Task { await harnessOnboarding.previewUninstall() }
                                }
                                .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
                                .disabled(harnessOnboarding.isBusy)
                            }
                            .padding(.top, 2)
                        }
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在检查接入状态…")
                                .font(.system(size: 12))
                                .foregroundStyle(DeckPalette.textSecondary)
                        }
                        .padding(.vertical, 12)
                    }
                }
            }
            .settingsSearchHighlight(["harness-onboarding"], highlightedID: navigation.highlightedEntryID)

            if let report = harnessOnboarding.report {
                ForEach(harnessOnboarding.harnessCatalog.definitions) { definition in
                    if !report.harnesses.contains(where: { $0.harness == definition.id }),
                       let command = definition.launchCommand(runtime: report.repo.repoDir) {
                        pluginCard(definition, command: command)
                    }
                }
            }
            t3HostIntegrationCard
        }
        .task {
            if harnessOnboarding.report == nil {
                await harnessOnboarding.refresh()
            }
        }
    }

    private func pluginCard(_ definition: HarnessDefinition, command: String) -> some View {
        StudioSectionCard(
            "\(definition.displayName) · 只读插件",
            subtitle: "在项目目录中运行下方命令，仅本次启动生效。批量接入不会修改此工具的配置。",
            icon: "puzzlepiece.extension",
            trailing: {
                Button("复制启动命令") {
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString(command, forType: .string) {
                        navigation.showNotice("已复制 \(harnessOnboarding.harnessCatalog.shortLabel(for: definition.id)) 启动命令")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            }
        ) {
            Text(command)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var t3HostIntegrationCard: some View {
        let detected = preferencesSlice.t3Availability
        let isAuto = (preferencesSlice.preferences.t3IntegrationEnabled == nil)

        return StudioSectionCard(
            "T3 集成",
            subtitle: "可在 T3 中打开会话、发送指令和新建会话。",
            icon: "macwindow.badge.plus",
            trailing: {
                HStack(spacing: 6) {
                    if !isAuto {
                        Button("恢复自动检测") {
                            if store.edit(.t3IntegrationEnabled(nil)) {
                                navigation.showNotice("已恢复自动检测 T3")
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    }
                    Button("重新检测") {
                        Task {
                            await store.refreshT3AvailabilityAsync()
                            navigation.showNotice(preferencesSlice.t3Availability.isAvailable ? "已检测到 T3" : "未检测到 T3")
                        }
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 11) {
                StudioToggleRow(
                    title: "启用 T3 集成",
                    subtitle: isAuto
                        ? (detected.isAvailable ? "已检测到 T3，自动开启。" : "未检测到 T3，可手动开启。")
                        : (preferencesSlice.isT3Enabled ? "已手动开启。" : "已手动关闭，发送和新建会话的入口已隐藏。"),
                    isOn: Binding(
                        get: { preferencesSlice.isT3Enabled },
                        set: { value in
                            if store.edit(.t3IntegrationEnabled(value)) {
                                navigation.showNotice(value ? "已开启 T3 集成" : "已关闭 T3 集成")
                            }
                        }
                    )
                )

                StudioDivider()

                HStack(spacing: 12) {
                    QuietStatusLabel(
                        title: detected.hasCLI ? "命令行可用" : "未找到命令行工具",
                        dotColor: detected.hasCLI ? DeckPalette.signalGreen : DeckPalette.textTertiary,
                        textColor: DeckPalette.textSecondary
                    )
                    QuietStatusLabel(
                        title: detected.hasAppBundle ? "应用已安装" : "未找到应用",
                        dotColor: detected.hasAppBundle ? DeckPalette.signalGreen : DeckPalette.textTertiary,
                        textColor: DeckPalette.textSecondary
                    )
                    QuietStatusLabel(
                        title: detected.hasUserdata ? "会话数据可用" : "未找到会话数据",
                        dotColor: detected.hasUserdata ? DeckPalette.signalGreen : DeckPalette.textTertiary,
                        textColor: DeckPalette.textSecondary
                    )
                    Spacer()
                }
            }
        }
        .settingsSearchHighlight(["t3-host-integration"], highlightedID: navigation.highlightedEntryID)
    }

    private func harnessStatusColor(_ status: HarnessHealthStatus) -> Color {
        switch status {
        case .installed: DeckPalette.signalGreen
        case .notInstalled: DeckPalette.textTertiary
        case .outdated, .partial: DeckPalette.signalAmber
        case .conflict, .invalidConfig: DeckPalette.signalRed
        }
    }

    private func harnessStatusRow(_ item: HarnessInspection, runtime: String) -> some View {
        let color = harnessStatusColor(item.status)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(harnessOnboarding.harnessCatalog.displayName(for: item.harness))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DeckPalette.textPrimary)
                        QuietStatusLabel(
                            title: item.status.title,
                            dotColor: color,
                            textColor: item.status == .notInstalled ? DeckPalette.textSecondary : color
                        )
                    }
                    if item.usesCLI != false && item.executablePath == nil {
                        Text("未找到命令行工具，可先配置接入。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    Button("预览") {
                        Task { await harnessOnboarding.previewSetup(for: [item.harness]) }
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    .disabled(harnessOnboarding.isBusy)

                    if item.status != .installed {
                        Button(item.status == .outdated ? "更新" : "接入") {
                            Task {
                                await harnessOnboarding.applySetup(for: [item.harness])
                                if harnessOnboarding.errorMessage == nil {
                                    navigation.showNotice("已更新 \(item.harness.displayName) 接入配置")
                                }
                            }
                        }
                        .buttonStyle(DeckProminentButtonStyle(compact: true))
                        .disabled(
                            harnessOnboarding.isBusy
                                || item.status == .invalidConfig
                                || (item.status == .conflict && item.files.allSatisfy { $0.status == .conflict })
                        )
                    }

                    if item.hasManagedConfig {
                        Button("移除接入") {
                            Task {
                                await harnessOnboarding.applyUninstall(for: [item.harness])
                                if harnessOnboarding.errorMessage == nil {
                                    navigation.showNotice("已移除 \(item.harness.displayName) 的接入配置")
                                }
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
                        .disabled(harnessOnboarding.isBusy)
                    }
                }
            }

            if let hint = item.harness.definition(in: harnessOnboarding.harnessCatalog)?.setupHint {
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(item.files, id: \.path) { file in
                if let reason = file.reason {
                    Text("\(URL(fileURLWithPath: file.path).lastPathComponent) · \(reason)")
                        .font(.system(size: 11))
                        .foregroundStyle(DeckPalette.signalRed)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if item.executablePath != nil || !item.files.isEmpty {
                DisclosureGroup("配置详情") {
                    VStack(alignment: .leading, spacing: 4) {
                        if let path = item.executablePath {
                            Text("命令行工具  \(path)")
                        }
                        ForEach(item.files, id: \.path) { file in
                            Text("\(file.role)  \(file.path)")
                        }
                        if item.status == .notInstalled,
                           let command = item.harness.definition(in: harnessOnboarding.harnessCatalog)?.launchCommand(runtime: runtime) {
                            Button("复制仅本次生效的启动命令") {
                                NSPasteboard.general.clearContents()
                                if NSPasteboard.general.setString(command, forType: .string) {
                                    navigation.showNotice("已复制 \(harnessOnboarding.harnessCatalog.shortLabel(for: item.harness)) 临时启动命令")
                                }
                            }
                            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        }
                    }
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 11))
            }

            ForEach(item.manualGuidance, id: \.self) { guidance in
                Text(guidance)
                    .font(.system(size: 10.5))
                    .foregroundStyle(DeckPalette.signalAmber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(11)
        .background(DeckPalette.surfaceRecessed.opacity(0.65), in: RoundedRectangle(cornerRadius: 10.5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.8))
    }

    private func harnessPlanPreviewCard(_ plan: HarnessOperationPlan) -> some View {
        let isUninstall = (plan.operation == "uninstall")
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(DeckPalette.accent)
                Text(isUninstall ? "预览移除内容" : "预览接入改动")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                Spacer()
                Button("取消") { harnessOnboarding.dismissPreview() }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                Button(isUninstall ? "确认移除" : "确认写入") {
                    Task {
                        await harnessOnboarding.confirmActivePreview()
                        if harnessOnboarding.errorMessage == nil {
                            navigation.showNotice(isUninstall ? "已移除接入配置" : "已写入接入配置")
                        }
                    }
                }
                .buttonStyle(DeckProminentButtonStyle(compact: true))
                .disabled(!plan.hasChanges || harnessOnboarding.isBusy)
            }

            if plan.needsBackup {
                Text("备份位置  \(plan.backupDir)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .textSelection(.enabled)
            }

            ForEach(plan.files) { file in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(file.action.title)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(file.action == .noop ? DeckPalette.textTertiary : DeckPalette.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(DeckPalette.surface, in: Capsule())
                        Text(file.path)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(DeckPalette.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if let summary = file.summary ?? file.reason {
                            Text(summary)
                                .font(.system(size: 10.5))
                                .foregroundStyle(DeckPalette.textSecondary)
                        }
                        if file.content != nil {
                            Button(expandedPreviewPaths.contains(file.id) ? "收起内容" : "查看内容") {
                                if expandedPreviewPaths.contains(file.id) {
                                    expandedPreviewPaths.remove(file.id)
                                } else {
                                    expandedPreviewPaths.insert(file.id)
                                }
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(DeckPalette.accent)
                            .buttonStyle(.plain)
                        }
                    }
                    if let content = file.content, expandedPreviewPaths.contains(file.id) {
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(content)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(DeckPalette.textSecondary)
                                .textSelection(.enabled)
                                .padding(8)
                        }
                        .frame(maxHeight: 160)
                        .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                    }
                }
            }
        }
        .padding(12)
        .background(DeckPalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(DeckPalette.accent.opacity(0.45), lineWidth: 1))
    }
}
