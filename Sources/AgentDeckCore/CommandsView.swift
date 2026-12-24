import SwiftUI

// MARK: - Commands Studio (C1–C7)

struct CommandsView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 2)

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
                let canDraft = store.canUseQuickCommandsOnSelection && !store.isSending
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(Array(store.preferences.commands.enumerated()), id: \.element.id) { index, command in
                        HostActionEditorCard(
                            index: index,
                            command: command,
                            hotkeyDisplay: store.preferences.hotkeyBindings.t3Commands[command.id]?.displayString,
                            canDraft: canDraft,
                            onSaveTitle: { value in
                                guard store.preferences.commands.contains(where: { $0.id == command.id }) else { return }
                                store.edit(.commandTitle(command.id, value))
                            },
                            onSavePrompt: { value in
                                guard store.preferences.commands.contains(where: { $0.id == command.id }) else { return }
                                store.edit(.commandPrompt(command.id, value))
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

/// Debounced editor card for a single preset Host Action so typing stays silky-smooth
/// instead of performing synchronous atomic `preferences.json` writes on every character.
private struct HostActionEditorCard: View {
    @Environment(\.colorScheme) private var scheme
    let index: Int
    let command: DeckCommand
    let hotkeyDisplay: String?
    let canDraft: Bool
    let onSaveTitle: (String) -> Void
    let onSavePrompt: (String) -> Void
    let onTestDraft: () -> Void

    @State private var draftTitle: String
    @State private var draftPrompt: String
    @State private var saveTask: Task<Void, Never>?

    init(
        index: Int,
        command: DeckCommand,
        hotkeyDisplay: String?,
        canDraft: Bool,
        onSaveTitle: @escaping (String) -> Void,
        onSavePrompt: @escaping (String) -> Void,
        onTestDraft: @escaping () -> Void
    ) {
        self.index = index
        self.command = command
        self.hotkeyDisplay = hotkeyDisplay
        self.canDraft = canDraft
        self.onSaveTitle = onSaveTitle
        self.onSavePrompt = onSavePrompt
        self.onTestDraft = onTestDraft
        _draftTitle = State(initialValue: command.title)
        _draftPrompt = State(initialValue: command.prompt)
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
                    flushPendingSaves()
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
                TextField("命令名称", text: $draftTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                    .onSubmit { flushPendingSaves() }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))

            // Prompt input
            TextEditor(text: $draftPrompt)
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
        .onChange(of: draftTitle) { _, _ in scheduleSave() }
        .onChange(of: draftPrompt) { _, _ in scheduleSave() }
        .onChange(of: command) { _, updated in
            if saveTask == nil {
                if draftTitle != updated.title { draftTitle = updated.title }
                if draftPrompt != updated.prompt { draftPrompt = updated.prompt }
            }
        }
        .onDisappear { flushPendingSaves() }
    }

    private func scheduleSave() {
        guard draftTitle != command.title || draftPrompt != command.prompt else {
            saveTask?.cancel()
            saveTask = nil
            return
        }
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            flushPendingSaves()
        }
    }

    private func flushPendingSaves() {
        saveTask?.cancel()
        saveTask = nil
        if draftTitle != command.title {
            onSaveTitle(draftTitle)
        }
        if draftPrompt != command.prompt {
            onSavePrompt(draftPrompt)
        }
    }
}
