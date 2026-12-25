import AgentDeckDomain
import AgentDeckRuntime
import SwiftUI

// MARK: - Commands Studio (C1–C7)

struct CommandsView: View {
    @Environment(\.colorScheme) private var scheme
    let store: DeckStore
    @ObservedObject private var preferencesSlice: DeckPreferencesSlice
    @ObservedObject private var commandGateSlice: CommandGateSlice
    @State private var resetGeneration = 0
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 2)

    @MainActor
    init(store: DeckStore) {
        self.store = store
        self.preferencesSlice = store.preferencesSlice
        self.commandGateSlice = store.commandGateSlice
    }

    private var preferences: DeckPreferences {
        preferencesSlice.preferences
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Header Banner
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(DeckPalette.surfaceElevated)
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                        Image(systemName: "command")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(DeckPalette.textPrimary)
                    }
                    .frame(width: 36, height: 36)
                    .overlay(SpecularRimBorder(cornerRadius: 10, lineWidth: 0.9, emphasis: 1.15))
                    .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.5), radius: 1.5, x: 0, y: 1)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("快捷命令")
                            .font(.system(size: 16.5, weight: .bold))
                            .foregroundStyle(DeckPalette.textPrimary)
                        Text("编辑后自动保存。发送到 T3 前，需确认目标和内容。")
                            .font(.system(size: 12))
                            .foregroundStyle(DeckPalette.textSecondary)
                    }

                    Spacer()

                    Button {
                        resetGeneration &+= 1
                        store.edit(.resetCommands)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 11, weight: .semibold))
                            Text("恢复默认")
                        }
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                }

                // Symmetric 4x2 Grid (C1–C7 + Quick Guide Card)
                let canDraft = commandGateSlice.canUseQuickCommandsOnSelection && !commandGateSlice.isSending
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(Array(preferences.commands.enumerated()), id: \.element.id) { index, command in
                        HostActionEditorCard(
                            index: index,
                            command: command,
                            hotkeyDisplay: preferences.hotkeyBindings.t3Commands[command.id]?.displayString,
                            canDraft: canDraft,
                            resetGeneration: resetGeneration,
                            onSave: { [weak store = self.store] updated in
                                guard let store,
                                      let current = store.preferencesSlice.preferences.commands.first(where: { $0.id == command.id })
                                else { return }
                                if updated.title != current.title {
                                    store.edit(.commandTitle(command.id, updated.title))
                                }
                                if updated.prompt != current.prompt {
                                    store.edit(.commandPrompt(command.id, updated.prompt))
                                }
                            },
                            onTestDraft: { store.input(.command(index)) }
                        )
                    }
                    commandGuideCard
                }
            }
            .padding(20)
        }
    }

    private var commandGuideCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "keyboard")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(DeckPalette.textSecondary)
                Text("使用快捷命令")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
            }

            VStack(alignment: .leading, spacing: 8) {
                guideBullet(icon: "hand.tap", text: "在控制台或菜单栏选择会话，再点击命令。")
                guideBullet(icon: "command", text: "在「设置 → 快捷键与通知」绑定快捷键。")
            }

            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(DeckPalette.surfaceRecessed.opacity(scheme == .dark ? 0.58 : 0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(DeckPalette.border, style: StrokeStyle(lineWidth: 0.9, dash: [4, 3]))
        )
    }

    private func guideBullet(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(DeckPalette.textTertiary)
                .frame(width: 15)
                .padding(.top, 2)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(DeckPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct HostActionDraft: Equatable {
    var title: String
    var prompt: String

    init(_ command: DeckCommand) {
        self.title = command.title
        self.prompt = command.prompt
    }
}

/// Debounced editor card for a single preset Host Action so typing stays silky-smooth
/// instead of performing synchronous atomic `preferences.json` writes on every character.
private struct HostActionEditorCard: View {
    @Environment(\.colorScheme) private var scheme
    let index: Int
    let command: DeckCommand
    let hotkeyDisplay: String?
    let canDraft: Bool
    let resetGeneration: Int
    let onTestDraft: () -> Void

    @StateObject private var draft: DebouncedPreferenceDraft<HostActionDraft>

    init(
        index: Int,
        command: DeckCommand,
        hotkeyDisplay: String?,
        canDraft: Bool,
        resetGeneration: Int,
        onSave: @escaping (HostActionDraft) -> Void,
        onTestDraft: @escaping () -> Void
    ) {
        self.index = index
        self.command = command
        self.hotkeyDisplay = hotkeyDisplay
        self.canDraft = canDraft
        self.resetGeneration = resetGeneration
        self.onTestDraft = onTestDraft
        _draft = StateObject(wrappedValue: DebouncedPreferenceDraft(
            initialValue: HostActionDraft(command),
            debounceInterval: .milliseconds(350),
            onCommit: onSave
        ))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                KeycapBadge(text: "C\(index + 1)", highlighted: false, fontSize: 11)
                if let hotkeyDisplay {
                    Text(hotkeyDisplay)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                }
                Spacer()
                Button {
                    draft.flush()
                    onTestDraft()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "paperplane")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("预览草稿")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .disabled(!canDraft)
                .help(canDraft ? "预览发给当前会话的指令" : "先在控制台选择可发送指令的 T3 会话")
            }

            // Title input
            HStack(spacing: 6) {
                Image(systemName: "tag")
                    .font(.system(size: 10.5))
                    .foregroundStyle(DeckPalette.textTertiary)
                TextField("命令名称", text: draft.stagedBinding(\.title))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                    .onSubmit { draft.flush() }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))

            // Prompt input
            TextEditor(text: draft.stagedBinding(\.prompt))
                .font(.system(size: 12))
                .foregroundStyle(DeckPalette.textPrimary)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 76)
                .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))
        }
        .padding(14)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(DeckPalette.surface)
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(DeckPalette.surfaceSheen(for: scheme))
            }
        )
        .overlay(SpecularRimBorder(cornerRadius: 14, lineWidth: 0.9, emphasis: 1.0))
        .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.5), radius: 1, x: 0, y: 0.6)
        .shadow(color: DeckPalette.cardShadow(for: scheme), radius: scheme == .dark ? 8 : 5, x: 0, y: 2)
        .onAppear {
            draft.syncExternal(HostActionDraft(command))
        }
        .onChange(of: command) { _, updated in
            draft.syncExternal(HostActionDraft(updated))
        }
        .onChange(of: resetGeneration) { _, _ in
            draft.reset(to: HostActionDraft(command))
        }
        .onDisappear { draft.flush() }
    }
}
