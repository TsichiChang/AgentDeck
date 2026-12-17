import SwiftUI
import AppKit

extension Color {
    init(deckHex: String) {
        let clean = deckHex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let value = UInt32(clean, radix: 16) ?? 0x51565f
        self.init(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
    var deckHex: String {
        guard let rgb = NSColor(self).usingColorSpace(.deviceRGB) else { return "51565F" }
        return String(format: "%02X%02X%02X", Int(rgb.redComponent * 255), Int(rgb.greenComponent * 255), Int(rgb.blueComponent * 255))
    }
}

// Observable UI state also works with standalone Command Line Tools SDKs without SwiftUI macros.
final class DeckViewState: ObservableObject {
    @Published var tab = 0
    @Published var prompt = ""
    @Published var newMode = false
    @Published var newProject: UUID?
    @Published var projectPath = ""
    @Published var profileName = ""
    @Published var simulator = Made90Simulator()
}

struct DeckView: View {
    @ObservedObject var store: DeckStore
    @StateObject private var ui = DeckViewState()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if ui.tab == 0 { DashboardView(store: store, ui: ui, editCommands: { ui.tab = 1 }) }
            else if ui.tab == 1 { CommandsView(store: store) }
            else if ui.tab == 2 { SettingsView(store: store, ui: ui) }
            else { Made90SimulatorView(store: store, device: $ui.simulator) }
            Divider()
            footer
        }
        .frame(minWidth: 760, minHeight: 580)
        .onChange(of: store.frame) { _, frame in ui.simulator.receive(frame: frame) }
        .sheet(item: Binding(get: { store.intent }, set: { if $0 == nil { store.cancelIntent() } })) { intent in confirmation(intent) }
    }
    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "command.square.fill").font(.system(size: 28)).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("AgentDeck").font(.title2.bold())
                Text("T3 Code Control Center").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Picker("", selection: $ui.tab) { Text("控制台").tag(0); Text("命令").tag(1); Text("设置").tag(2); Text("模拟器").tag(3) }
                .pickerStyle(.segmented).labelsHidden().frame(width: 310)
            Spacer()
            HStack(spacing: 12) {
                Label("\(store.runningCount)", systemImage: "circle.fill").foregroundStyle(Color(deckHex: DeckState.running.hex))
                Label("\(store.pendingCount)", systemImage: "exclamationmark.circle.fill").foregroundStyle(Color(deckHex: DeckState.waiting.hex))
                Button { store.input(.refresh) } label: { Image(systemName: "arrow.clockwise") }.help("立即刷新").disabled(store.isRefreshing)
            }
            .font(.callout)
        }.padding(15)
    }
    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let message = store.message { HStack { Text(message).font(.caption).textSelection(.enabled); Spacer(); Button { store.message = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain) } }
            if !store.errors.isEmpty { Text(store.errors.joined(separator: "  ·  ")).font(.caption).foregroundStyle(.orange).lineLimit(2).textSelection(.enabled) }
            HStack {
                if store.isRefreshing { ProgressView().controlSize(.small); Text("同步中") }
                else { Image(systemName: store.errors.isEmpty && store.lastRefresh != nil ? "checkmark.circle" : "circle.dashed"); Text(store.lastRefresh.map { "上次同步：\($0.formatted(date: .omitted, time: .standard))" } ?? "等待首次同步") }
                Spacer(); Text(store.preferences.nativeKeyboard || store.preferences.nativeAmbient ? "本地 T3 CLI · MADE90 原生接入" : "本地 T3 CLI · 虚拟控制台")
            }.font(.caption).foregroundStyle(.secondary)
        }.padding(10)
    }
    private func confirmation(_ intent: ActionIntent) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("确认 T3 操作").font(.title2.bold())
            Text(intent.title).font(.headline)
            ScrollView { Text(intent.prompt).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(10) }.frame(minHeight: 100, maxHeight: 220).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            Text("发送后由 T3 按其权限和会话设置执行。请核对目标；切换槽位不会改变这次请求。 ").font(.caption).foregroundStyle(.secondary)
            HStack { Spacer(); Button("取消") { store.cancelIntent() }.keyboardShortcut(.cancelAction); Button("确认发送") { store.confirm(intent) }.buttonStyle(.borderedProminent) }
        }.padding(20).frame(width: 480)
    }
}
