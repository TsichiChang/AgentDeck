import AgentDeckDomain
import AgentDeckRuntime
import Foundation
import SwiftUI

// MARK: - Timestamp Formatter

@MainActor enum DeckTimeFormatter {
    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let dayClockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    nonisolated static func parse(_ raw: String?) -> Date? {
        DeckSession.parseISO8601(raw)
    }

    static func compact(_ raw: String?, now: Date = Date()) -> String {
        guard let date = parse(raw) else { return raw ?? "—" }
        let delta = max(0, now.timeIntervalSince(date))
        let clock = clockFormatter.string(from: date)
        if delta < 60 { return "刚刚 · \(clock)" }
        if delta < 3600 { return "\(Int(delta / 60)) 分钟前 · \(clock)" }
        if delta < 86_400 { return "\(Int(delta / 3600)) 小时前 · \(clock)" }
        if delta < 172_800 { return "昨天 \(clock)" }
        return dayClockFormatter.string(from: date)
    }

    static func shortRelative(_ raw: String?, now: Date = Date()) -> String? {
        guard let date = parse(raw) else { return nil }
        let delta = max(0, now.timeIntervalSince(date))
        if delta < 60 { return "刚刚" }
        if delta < 3600 { return "\(Int(delta / 60))m" }
        if delta < 86_400 { return "\(Int(delta / 3600))h" }
        return "\(Int(delta / 86_400))d"
    }
}

// MARK: - Semantic Session Signal Presentation

/// Shared semantic status presentation for a `DeckSession` across Dashboard cards,
/// Inspector badges, Quick Switcher rows, and Menu Bar popover rows so color/label semantics stay unified.
struct DeckSessionSignal {
    let dotColor: Color
    let textColor: Color
    let compactLabel: String
    let detailLabel: String
    let hasActiveSignal: Bool

    init(session: DeckSession, mutedTextColor: Color = DeckPalette.textSecondary) {
        let attentionState = session.effectiveAttentionState
        switch session.state {
        case .stale:
            dotColor = DeckPalette.textTertiary
            textColor = DeckPalette.textTertiary
            compactLabel = session.state.title
            detailLabel = compactLabel
            hasActiveSignal = false
        case .error:
            let unseen = (attentionState == .error)
            dotColor = DeckPalette.signalRed
            textColor = unseen ? DeckPalette.signalRed : mutedTextColor
            compactLabel = unseen ? "异常" : "异常（已读）"
            detailLabel = compactLabel
            hasActiveSignal = unseen
        case .waitingInput:
            dotColor = DeckPalette.signalAmber
            textColor = DeckPalette.signalAmber
            let pending = session.pendingBlockers.count
            compactLabel = pending > 0 ? "待处理 \(pending)" : session.state.title
            detailLabel = pending > 0 ? "等待输入 · \(pending)" : session.state.title
            hasActiveSignal = true
        case .working:
            dotColor = DeckPalette.signalBlue
            textColor = DeckPalette.textPrimary
            compactLabel = session.state.title
            detailLabel = session.state.title
            hasActiveSignal = true
        case .finished:
            if attentionState == .finished {
                dotColor = DeckPalette.signalGreen
                textColor = DeckPalette.signalGreen
                compactLabel = "待验收"
                detailLabel = "待验收"
                hasActiveSignal = true
            } else {
                dotColor = DeckPalette.textTertiary.opacity(0.55)
                textColor = mutedTextColor
                compactLabel = session.state.title
                detailLabel = session.state.title
                hasActiveSignal = false
            }
        case .idle:
            dotColor = DeckPalette.textTertiary.opacity(0.55)
            textColor = mutedTextColor
            compactLabel = session.state.title
            detailLabel = session.state.title
            hasActiveSignal = false
        }
    }
}
