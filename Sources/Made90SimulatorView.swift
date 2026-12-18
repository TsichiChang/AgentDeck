import SwiftUI

struct Made90SimulatorView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    @Binding var device: Made90Simulator

    private let macroColumns = Array(repeating: GridItem(.flexible(), spacing: 9), count: 4)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerRow
                hardwareChassis
                if store.pageCount > 1 {
                    controlFooterRow
                }
            }
            .padding(18)
        }
    }

    // MARK: - Header & Connection Power Switch

    private var headerRow: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(DeckPalette.surfaceElevated)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                Image(systemName: "keyboard")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
            }
            .frame(width: 36, height: 36)
            .overlay(SpecularRimBorder(cornerRadius: 10, lineWidth: 0.9, emphasis: 1.15))
            .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.5), radius: 1.5, x: 0, y: 1)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("MADE90 模拟器")
                        .font(.system(size: 16.5, weight: .bold))
                        .foregroundStyle(DeckPalette.textPrimary)
                    QuietStatusLabel(
                        title: device.isConnected ? "已接入" : "未接入",
                        dotColor: device.isConnected ? DeckPalette.signalGreen : DeckPalette.textTertiary.opacity(0.45),
                        textColor: device.isConnected ? DeckPalette.textPrimary : DeckPalette.textSecondary
                    )
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(DeckPalette.surfaceRecessed, in: Capsule())
                    .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))
                }
                Text("离线测试逻辑按键与灯光帧，直连真实 T3 会话控制链路。")
                    .font(.system(size: 12))
                    .foregroundStyle(DeckPalette.textSecondary)
            }

            Spacer()

            HStack(spacing: 8) {
                if device.isConnected {
                    HStack(spacing: 5) {
                        Text("灯光帧")
                            .font(.system(size: 11))
                            .foregroundStyle(DeckPalette.textSecondary)
                        Text("\(device.framesDelivered)")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(DeckPalette.textPrimary)
                            .contentTransition(.numericText())
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(SpecularRimBorder(cornerRadius: 8, lineWidth: 0.85))
                }

                if device.isConnected {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                            _ = device.handle(.disconnected, frame: store.frame)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "eject.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("模拟拔出")
                        }
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                } else {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                            _ = device.handle(.connected, frame: store.frame)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "cable.connector")
                                .font(.system(size: 11, weight: .semibold))
                            Text("模拟接入")
                        }
                    }
                    .buttonStyle(DeckProminentButtonStyle(compact: true))
                }
            }
        }
    }

    // MARK: - Anodized MADE90 Keyboard Hardware Deck

    private var hardwareChassis: some View {
        VStack(alignment: .leading, spacing: 15) {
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
                        accentHex: nil,
                        disabled: !device.isConnected || store.isRefreshing
                    ) {
                        tap(.refresh)
                    }
                }
            }
        }
        .padding(18)
        .background(
            ZStack {
                DeckPalette.hardwareStage
                LinearGradient(
                    colors: [Color.white.opacity(0.065), Color.clear, Color.black.opacity(0.28)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.24), Color.white.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.1
                )
        )
        .shadow(color: Color.black.opacity(scheme == .dark ? 0.58 : 0.24), radius: 18, x: 0, y: 7)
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
            // Sculpted PBT Mechanical Keycap with precision recessed LED slit (Dieter Rams / Teenage Engineering craft)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("A\(index + 1)")
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(selected ? .white : (device.isConnected ? Color.white.opacity(0.90) : Color.white.opacity(0.32)))
                    if selected {
                        Circle()
                            .fill(DeckPalette.accent)
                            .frame(width: 5.5, height: 5.5)
                    }
                    Spacer()
                    StatusLEDOrb(
                        hex: hex,
                        size: 7.5,
                        active: device.isConnected && light != nil,
                        pulse: device.isConnected && (session?.state == .running || session?.state == .waiting)
                    )
                    .frame(width: 11, height: 11)
                }

                Text(session?.thread.title ?? "空闲槽位")
                    .font(.system(size: 12, weight: session != nil ? .medium : .regular))
                    .foregroundStyle(
                        session != nil
                            ? (device.isConnected ? Color.white.opacity(0.88) : Color.white.opacity(0.32))
                            : Color.white.opacity(0.32)
                    )
                    .lineLimit(1)

                HStack {
                    Text(stateTitle)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(device.isConnected && light != nil ? Color.white.opacity(0.60) : Color.white.opacity(0.28))
                    Spacer()
                }

                // Precision recessed LED diffuser slit at bottom of PBT keycap
                Capsule()
                    .fill(device.isConnected && light != nil ? ledColor : Color.white.opacity(0.08))
                    .frame(height: 2.5)
                    .shadow(
                        color: device.isConnected && light != nil ? ledColor.opacity(0.65) : .clear,
                        radius: 4,
                        x: 0,
                        y: -0.5
                    )
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                // Sculpted inner concave PBT keycap dish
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
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(device.isConnected ? 0.18 : 0.06), Color.white.opacity(0.03)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.85
                            )
                    )
                    .padding(3.5)
            )
            .background(
                RoundedRectangle(cornerRadius: 13.5, style: .continuous)
                    .fill(Color.black.opacity(0.58))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13.5, style: .continuous)
                    .strokeBorder(
                        selected
                            ? DeckPalette.accent
                            : Color.white.opacity(device.isConnected ? 0.12 : 0.06),
                        lineWidth: selected ? 1.6 : 0.9
                    )
            )
            .shadow(
                color: selected ? DeckPalette.accent.opacity(0.32) : Color.black.opacity(0.45),
                radius: selected ? 9 : 3,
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
                        LinearGradient(
                            colors: [Color.white.opacity(disabled ? 0.06 : 0.18), Color.white.opacity(0.04)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.9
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
