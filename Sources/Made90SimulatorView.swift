import SwiftUI

struct Made90SimulatorView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    @Binding var device: Made90Simulator

    private let macroColumns = Array(repeating: GridItem(.flexible(), spacing: 9), count: 4)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerRow
                hardwareChassis
                controlFooterRow
            }
            .padding(20)
        }
    }

    // MARK: - Header & Connection Power Switch

    private var headerRow: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(DeckPalette.hardwareStage)
                Image(systemName: "keyboard.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(device.isConnected ? Color(deckHex: "68D99A") : Color.white.opacity(0.55))
            }
            .frame(width: 38, height: 38)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("MADE90 软件模拟器")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(DeckPalette.textPrimary)
                    HStack(spacing: 5) {
                        StatusLEDOrb(
                            hex: device.isConnected ? "22C55E" : "9BA2AD",
                            size: 6.5,
                            active: device.isConnected,
                            pulse: device.isConnected
                        )
                        .frame(width: 10, height: 10)
                        Text(device.isConnected ? "已接入" : "未接入")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(device.isConnected ? Color.deckInk(hex: "22C55E", scheme: scheme) : DeckPalette.textSecondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        device.isConnected
                            ? Color.deckTintFill(hex: "22C55E", scheme: scheme, emphasis: 1.1)
                            : DeckPalette.surfaceRecessed,
                        in: Capsule()
                    )
                }
                Text("模拟逻辑按键与灯光帧接收，直连真实 T3 会话控制链路（不伪造 USB 身份或私有 HID 报文）。")
                    .font(.system(size: 12))
                    .foregroundStyle(DeckPalette.textSecondary)
            }

            Spacer()

            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "waveform.path")
                        .font(.system(size: 10.5))
                        .foregroundStyle(DeckPalette.textTertiary)
                    Text("灯光帧")
                        .font(.system(size: 11))
                        .foregroundStyle(DeckPalette.textSecondary)
                    Text("\(device.framesDelivered)")
                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(DeckPalette.textPrimary)
                        .contentTransition(.numericText())
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))

                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        _ = device.handle(device.isConnected ? .disconnected : .connected, frame: store.frame)
                    }
                } label: {
                    HStack(spacing: 5.5) {
                        Image(systemName: device.isConnected ? "eject.fill" : "cable.connector")
                            .font(.system(size: 11, weight: .semibold))
                        Text(device.isConnected ? "模拟拔出" : "模拟接入")
                    }
                }
                .buttonStyle(DeckProminentButtonStyle(
                    tint: device.isConnected ? Color(deckHex: "EF4444") : Color(deckHex: "10B981"),
                    compact: true
                ))
            }
        }
    }

    // MARK: - Anodized MADE90 Keyboard Hardware Deck

    private var hardwareChassis: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Top Bezel & 201-LED Optical Light Strip
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("MELGEEK · MADE90 LOGICAL DECK")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .tracking(1.4)
                        .foregroundStyle(Color.white.opacity(0.42))
                    Spacer()
                    let ambientHex = device.isConnected ? device.displayedFrame?.ambient : nil
                    HStack(spacing: 6) {
                        Text("TOP AMBIENT")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.38))
                        Text(ambientHex.map { "#\($0.uppercased())" } ?? "OFF")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(ambientHex != nil ? Color.white.opacity(0.88) : Color.white.opacity(0.35))
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }

                simulatorLightbar
            }

            // Physical Numpad Layout: A4 A5 A6 (top row), A1 A2 A3 (bottom row)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("AGENT NUMPAD · A1–A6")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .tracking(1.0)
                        .foregroundStyle(Color.white.opacity(0.40))
                    Spacer()
                    Text("实体数字区排布（上排 A4–A6 / 下排 A1–A3）")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.white.opacity(0.38))
                }

                VStack(spacing: 10) {
                    ForEach([3, 0], id: \.self) { start in
                        HStack(spacing: 10) {
                            ForEach(start..<(start + 3), id: \.self) { index in
                                mechanicalAgentKeycap(index)
                            }
                        }
                    }
                }
            }

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)

            // Macro Function Row: C1–C7 + Refresh Keycap (symmetric 4x2)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("LOGICAL COMMAND KEYS · C1–C7")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .tracking(1.0)
                        .foregroundStyle(Color.white.opacity(0.40))
                    Spacer()
                    Text("仅准备草稿，需人工二次确认")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.white.opacity(0.38))
                }

                LazyVGrid(columns: macroColumns, spacing: 9) {
                    ForEach(Array(store.preferences.commands.enumerated()), id: \.element.id) { index, command in
                        mechanicalMacroKeycap(
                            legend: "C\(index + 1)",
                            title: command.title,
                            accentHex: nil,
                            disabled: !device.isConnected
                        ) {
                            tap(.command(index))
                        }
                    }

                    // 8th symmetric hardware utility key: Refresh
                    mechanicalMacroKeycap(
                        legend: "SYNC",
                        title: store.isRefreshing ? "同步中…" : "刷新 T3",
                        accentHex: "4C8DFF",
                        disabled: !device.isConnected || store.isRefreshing
                    ) {
                        tap(.refresh)
                    }
                }
            }
        }
        .padding(20)
        .background(
            ZStack {
                DeckPalette.hardwareStage
                LinearGradient(
                    colors: [Color.white.opacity(0.055), Color.clear, Color.black.opacity(0.25)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.18), Color.white.opacity(0.05)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.2
                )
        )
        .shadow(color: Color.black.opacity(scheme == .dark ? 0.55 : 0.22), radius: 16, x: 0, y: 6)
    }

    private var simulatorLightbar: some View {
        let hex = device.isConnected ? device.displayedFrame?.ambient : nil
        let color = hex.map { Color(deckHex: $0) }
        return ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.75))

            if let color {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [color.opacity(0.82), color, color.opacity(0.82)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                // Frosted acrylic sheen
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.32), Color.clear, Color.black.opacity(0.22)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            } else {
                Text(device.isConnected ? "氛围灯已关闭" : "设备未接入 · 灯光离线")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.32))
            }
        }
        .frame(height: 22)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(color != nil ? 0.22 : 0.10), lineWidth: 0.9)
        )
        .shadow(color: (color ?? .clear).opacity(0.55), radius: 12, x: 0, y: 2)
    }

    private func mechanicalAgentKeycap(_ index: Int) -> some View {
        let light = device.isConnected ? device.displayedFrame?.slots.first { $0.slot == index + 1 } : nil
        let session = store.slots[index]
        let selected = device.isConnected && session != nil && session?.id == store.selectedID
        let hex = light?.color ?? "51565F"
        let ledColor = Color(deckHex: hex)
        let stateTitle = light.flatMap { DeckState(rawValue: $0.state)?.title } ?? (device.isConnected ? "未分配" : "离线")

        return Button { tap(.agent(index)) } label: {
            // Outer PBT Keycap Housing with RGB Underglow
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("A\(index + 1)")
                        .font(.system(size: 15, weight: .heavy, design: .monospaced))
                        .foregroundStyle(device.isConnected ? .white : Color.white.opacity(0.35))
                    Spacer()
                    StatusLEDOrb(
                        hex: hex,
                        size: 9,
                        active: device.isConnected && light != nil,
                        pulse: device.isConnected && (session?.state == .running || session?.state == .waiting)
                    )
                }

                Text(session?.thread.title ?? "等待分配会话")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(
                        session != nil
                            ? (device.isConnected ? Color.white.opacity(0.90) : Color.white.opacity(0.35))
                            : Color.white.opacity(0.38)
                    )
                    .lineLimit(1)

                HStack {
                    Text(stateTitle)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(device.isConnected && light != nil ? ledColor : Color.white.opacity(0.32))
                    Spacer()
                    if selected {
                        Text("SELECTED")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(ledColor.opacity(0.8), in: Capsule())
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                // Sculpted inner keycap dish
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [DeckPalette.hardwareKeyDish, DeckPalette.hardwareKeyBase],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(device.isConnected ? 0.11 : 0.05), lineWidth: 0.8)
                    )
                    .padding(3.5)
            )
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.black.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        selected
                            ? ledColor
                            : (device.isConnected && light != nil ? ledColor.opacity(0.42) : Color.white.opacity(0.08)),
                        lineWidth: selected ? 2 : 1
                    )
            )
            .shadow(
                color: device.isConnected && light != nil ? ledColor.opacity(selected ? 0.45 : 0.18) : .clear,
                radius: selected ? 10 : 5,
                x: 0,
                y: 2
            )
        }
        .buttonStyle(TactilePadStyle(scale: 0.965))
        .disabled(!device.isConnected)
    }

    private func mechanicalMacroKeycap(
        legend: String,
        title: String,
        accentHex: String?,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(legend)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(
                            accentHex.map { Color(deckHex: $0) }
                                ?? (disabled ? Color.white.opacity(0.28) : Color.white.opacity(0.58))
                        )
                    Spacer()
                }
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(disabled ? Color.white.opacity(0.32) : Color.white.opacity(0.92))
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [DeckPalette.hardwareKeyDish, DeckPalette.hardwareKeyBase],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        accentHex.map { Color(deckHex: $0).opacity(disabled ? 0.2 : 0.55) }
                            ?? Color.white.opacity(disabled ? 0.06 : 0.14),
                        lineWidth: 1
                    )
            )
            .shadow(color: Color.black.opacity(0.45), radius: 2, x: 0, y: 2)
        }
        .buttonStyle(TactilePadStyle(scale: 0.965))
        .disabled(disabled)
        .opacity(disabled ? 0.65 : 1)
    }

    // MARK: - Pagination & Transport Bar

    private var controlFooterRow: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Button {
                    tap(.previousPage)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .bold))
                        Text("上一页")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .disabled(!device.isConnected || store.page == 0)

                Text("第 \(store.page + 1) / \(store.pageCount) 页")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .padding(.horizontal, 8)

                Button {
                    tap(.nextPage)
                } label: {
                    HStack(spacing: 4) {
                        Text("下一页")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .disabled(!device.isConnected || store.page + 1 >= store.pageCount)
            }

            Spacer()

            Text("重复状态帧自动去重 · 拔出即停止帧投递")
                .font(.system(size: 11))
                .foregroundStyle(DeckPalette.textTertiary)
        }
    }

    private func tap(_ key: Made90Simulator.Key) {
        if let input = device.handle(.keyDown(key), frame: store.frame) { store.input(input) }
        _ = device.handle(.keyUp(key), frame: store.frame)
    }
}
