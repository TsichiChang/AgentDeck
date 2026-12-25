import AgentDeckDomain
import AgentDeckRuntime
import SwiftUI

// MARK: - Shared Settings Chrome

extension View {
    func settingsSearchHighlight(_ entryIDs: [String], highlightedID: String?, cornerRadius: CGFloat = 14) -> some View {
        let active = highlightedID.map { entryIDs.contains($0) } ?? false
        return overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(active ? DeckPalette.accent.opacity(0.65) : .clear, lineWidth: 2)
        )
    }
}

struct SettingsHardwareStatusBadge: View {
    let label: String
    let enabled: Bool
    let active: Bool
    let help: String

    private var dotColor: Color {
        active ? DeckPalette.signalGreen : (enabled ? DeckPalette.signalAmber : DeckPalette.textTertiary.opacity(0.45))
    }

    var body: some View {
        HStack(spacing: 4.5) {
            Circle()
                .fill(dotColor)
                .frame(width: 5.5, height: 5.5)
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(enabled ? DeckPalette.textPrimary : DeckPalette.textTertiary)
        }
        .padding(.horizontal, 8.5)
        .padding(.vertical, 3.5)
        .background(DeckPalette.surfaceRecessed, in: Capsule())
        .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))
        .help(help)
    }
}

struct SettingsHotkeyBindingRow<Extra: View>: View {
    let title: String
    var subtitle: String? = nil
    let target: DeckHotkeyTarget
    @ObservedObject var hotkeyCenter: HotkeyCenter
    var onNotice: (String) -> Void = { _ in }
    @ViewBuilder var extraControl: () -> Extra

    init(
        title: String,
        subtitle: String? = nil,
        target: DeckHotkeyTarget,
        hotkeyCenter: HotkeyCenter,
        onNotice: @escaping (String) -> Void = { _ in },
        @ViewBuilder extraControl: @escaping () -> Extra = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.target = target
        self.hotkeyCenter = hotkeyCenter
        self.onNotice = onNotice
        self.extraControl = extraControl
    }

    var body: some View {
        let issue = hotkeyCenter.issuesByTarget[target]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                extraControl()
                ShortcutRecorderButton(
                    target: target,
                    hotkeyCenter: hotkeyCenter,
                    onNotice: onNotice
                )
            }
            if let issue {
                Text(issue.message)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DeckPalette.signalRed)
            }
        }
        .padding(10)
        .background(DeckPalette.surfaceRecessed.opacity(0.58), in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                .strokeBorder(issue != nil ? DeckPalette.signalRed.opacity(0.65) : DeckPalette.border, lineWidth: issue != nil ? 1.1 : 0.75)
        )
    }
}

// MARK: - Stateless Global Shortcut Recorder

/// Thin, stateless recorder control backed completely by `HotkeyCenter`'s owned recording state machine.
struct ShortcutRecorderButton: View {
    let target: DeckHotkeyTarget
    @ObservedObject var hotkeyCenter: HotkeyCenter
    var compact: Bool = false
    var onNotice: (String) -> Void = { _ in }

    private var isRecording: Bool {
        hotkeyCenter.activeRecordingTarget == target
    }

    private var currentShortcut: HotkeyShortcut? {
        hotkeyCenter.currentShortcut(for: target)
    }

    private var rejectionMessage: String? {
        hotkeyCenter.recordingRejection(for: target)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            HStack(spacing: 4) {
                Button {
                    if isRecording {
                        hotkeyCenter.endRecording(for: target)
                    } else {
                        hotkeyCenter.beginRecording(for: target) { _, outcome in
                            onNotice(hotkeyCenter.noticeMessage(for: outcome, target: target))
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        if isRecording {
                            Circle()
                                .fill(DeckPalette.signalRed)
                                .frame(width: 6, height: 6)
                            Text("按键录制中…")
                                .font(.system(size: compact ? 10.5 : 11, weight: .semibold))
                                .foregroundStyle(DeckPalette.accent)
                        } else if let shortcut = currentShortcut {
                            Text(shortcut.displayString)
                                .font(.system(size: compact ? 11 : 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(DeckPalette.textPrimary)
                        } else {
                            Image(systemName: "record.circle")
                                .font(.system(size: 10.5))
                                .foregroundStyle(DeckPalette.textTertiary)
                            Text("录制")
                                .font(.system(size: compact ? 10.5 : 11, weight: .medium))
                                .foregroundStyle(DeckPalette.textSecondary)
                        }
                    }
                    .padding(.horizontal, compact ? 8 : 10)
                    .padding(.vertical, compact ? 5 : 6)
                    .background(
                        isRecording ? DeckPalette.accentSoft : DeckPalette.surface,
                        in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .strokeBorder(
                                isRecording ? DeckPalette.accent : DeckPalette.borderStrong,
                                lineWidth: isRecording ? 1.35 : 0.85
                            )
                    )
                }
                .buttonStyle(.plain)
                .help("按下快捷键进行录制，Delete 清除，Esc 取消。")
                .accessibilityLabel("录制「\(hotkeyCenter.title(for: target))」快捷键")
                .accessibilityValue(currentShortcut?.displayString ?? "未绑定")

                if currentShortcut != nil && !isRecording {
                    Button {
                        let outcome = hotkeyCenter.bind(nil, to: target)
                        onNotice(hotkeyCenter.noticeMessage(for: outcome, target: target))
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("解除快捷键绑定")
                }
            }

            if let rejectionMessage {
                Text(rejectionMessage)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(DeckPalette.signalAmber)
                    .lineLimit(2)
            }
        }
        .onDisappear {
            hotkeyCenter.endRecording(for: target)
        }
    }
}

// MARK: - MADE90 97-Key Physical Indicator Picker

struct Made90PhysicalKeyPicker: View {
    let mode: DeckKeyIndicatorMode
    let inferredKey: DeckKeyCode?
    let onSelectMode: (DeckKeyIndicatorMode) -> Void

    private var hasExplicitCustomization: Bool {
        mode != .automatic
    }

    private var labelText: String {
        switch mode {
        case .explicit(let key):
            return "指示键 \(key.legend)"
        case .disabled:
            return "不点亮"
        case .automatic:
            if let inferredKey {
                return "自动 \(inferredKey.legend)"
            }
            return "指示键"
        }
    }

    var body: some View {
        Menu {
            Button {
                onSelectMode(.automatic)
            } label: {
                HStack {
                    Text(inferredKey.map { "自动跟随单键（\($0.legend)）" } ?? "自动（无对应按键时不点亮）")
                    if mode == .automatic { Image(systemName: "checkmark") }
                }
            }

            Button {
                onSelectMode(.disabled)
            } label: {
                HStack {
                    Text("不点亮")
                    if mode == .disabled { Image(systemName: "checkmark") }
                }
            }

            Divider()

            Menu("数字小键盘") {
                ForEach(DeckKeyCode.numpadDigits + DeckKeyCode.numpadOperators, id: \.self) { key in
                    keyMenuItem(key)
                }
            }

            Menu("功能键（F1–F12）") {
                ForEach(DeckKeyCode.functionRowKeys, id: \.self) { key in
                    keyMenuItem(key)
                }
            }

            Menu("数字键（1–0）") {
                ForEach(DeckKeyCode.numberRowDigits, id: \.self) { key in
                    keyMenuItem(key)
                }
            }

            Menu("导航键和方向键") {
                ForEach(DeckKeyCode.navigationColumn + DeckKeyCode.arrowCluster, id: \.self) { key in
                    keyMenuItem(key)
                }
            }

            Menu("全部按键") {
                ForEach(Array(DeckKeyCode.allCases), id: \.self) { key in
                    keyMenuItem(key)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: mode == .disabled ? "lightbulb.slash" : "lightbulb.led")
                    .font(.system(size: 9.5))
                Text(labelText)
                    .font(.system(size: 10.5, weight: hasExplicitCustomization ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(mode.explicitKey != nil ? DeckPalette.accent : DeckPalette.textSecondary)
            .padding(.horizontal, 7.5)
            .padding(.vertical, 5)
            .background(
                mode.explicitKey != nil ? DeckPalette.accentSoft : DeckPalette.surface,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(mode.explicitKey != nil ? DeckPalette.accent.opacity(0.45) : DeckPalette.border, lineWidth: 0.8)
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("选择 MADE90 上显示状态的按键。组合键和 F13–F20 需手动指定。")
    }

    private func keyMenuItem(_ key: DeckKeyCode) -> some View {
        Button {
            onSelectMode(.explicit(key))
        } label: {
            HStack {
                Text("\(key.legend)  (LED #\(key.made90LEDIndex ?? key.rawValue))")
                if mode == .explicit(key) { Image(systemName: "checkmark") }
            }
        }
    }
}
