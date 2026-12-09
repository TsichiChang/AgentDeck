import SwiftUI

struct Made90SimulatorView: View {
    @ObservedObject var store: DeckStore
    @Binding var device: Made90Simulator

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("MADE90 软件模拟器").font(.title2.bold())
                        Text("模拟逻辑按键及灯光，不模拟 USB 身份或未知 HID 协议。连接到真实的 T3 会话控制链路。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(device.isConnected ? "模拟拔出" : "模拟接入") {
                        _ = device.handle(device.isConnected ? .disconnected : .connected, frame: store.frame)
                    }
                }
                HStack {
                    Label(device.isConnected ? "模拟设备已接入" : "模拟设备未接入", systemImage: device.isConnected ? "checkmark.circle" : "circle.dashed")
                    Spacer()
                    Text("已接收灯光帧：\(device.framesDelivered)").monospacedDigit()
                }.font(.callout).foregroundStyle(.secondary)
                GroupBox("Agent 数字区 · A1–A6") {
                    VStack(spacing: 8) {
                        ForEach([3, 0], id: \.self) { start in
                            HStack(spacing: 8) {
                                ForEach(start..<(start + 3), id: \.self) { index in agentKey(index) }
                            }
                        }
                        HStack {
                            Text("氛围灯")
                            RoundedRectangle(cornerRadius: 5)
                                .fill(device.displayedFrame?.ambient.map { Color(deckHex: $0) } ?? Color.secondary.opacity(0.15))
                                .frame(height: 12)
                            Text(device.displayedFrame?.ambient.map { "#\($0)" } ?? "关闭").monospaced()
                        }.font(.caption)
                    }.padding(6)
                }
                GroupBox("可映射的逻辑命令键") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach([0, 4], id: \.self) { start in
                            HStack(spacing: 8) {
                                ForEach(start..<min(start + 4, store.preferences.commands.count), id: \.self) { index in
                                    Button("C\(index + 1) · \(store.preferences.commands[index].title)") { tap(.command(index)) }
                                        .frame(maxWidth: .infinity)
                                }
                            }
                        }
                        Text("命令键只生成草稿，确认后才实际发送给 T3。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(6).disabled(!device.isConnected)
                }
                HStack {
                    Button("上一页") { tap(.previousPage) }.disabled(!device.isConnected || store.page == 0)
                    Text("\(store.page + 1) / \(store.pageCount)").monospacedDigit()
                    Button("下一页") { tap(.nextPage) }.disabled(!device.isConnected || store.page + 1 >= store.pageCount)
                    Spacer()
                    Button("刷新 T3") { tap(.refresh) }.disabled(!device.isConnected || store.isRefreshing)
                }
            }.padding(20)
        }
    }

    private func agentKey(_ index: Int) -> some View {
        let light = device.displayedFrame?.slots.first { $0.slot == index + 1 }
        let session = store.slots[index]
        let selected = session != nil && session?.id == store.selectedID
        return Button { tap(.agent(index)) } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("A\(index + 1)").font(.title3.bold().monospaced())
                    Spacer()
                    Circle().fill(light.map { Color(deckHex: $0.color) } ?? Color.secondary.opacity(0.18)).frame(width: 13, height: 13)
                }
                Text(session?.thread.title ?? "未分配").font(.callout).lineLimit(1)
                Text(light.flatMap { DeckState(rawValue: $0.state)?.title } ?? "未接入").font(.caption).foregroundStyle(.secondary)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 2))
        }.buttonStyle(.plain).disabled(!device.isConnected)
    }

    private func tap(_ key: Made90Simulator.Key) {
        if let input = device.handle(.keyDown(key), frame: store.frame) { store.input(input) }
        _ = device.handle(.keyUp(key), frame: store.frame)
    }
}
