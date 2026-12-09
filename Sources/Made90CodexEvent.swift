import Foundation

/// Semantic decoder for the compact Codex notification format found in the
/// official MADE90 V1.0.6 firmware. The AG00–AG05 mapping and act=0/1
/// interpretation are corroborated by original Codex Micro observations.
/// This is not a physical HID transport or a proof of actual MADE90 traffic.
enum Made90CodexEvent {
    static let commandKeyIndices = ["ACT06": 0, "ACT07": 1, "ACT08": 2, "ACT09": 3,
                                    "ACT10": 4, "ACT11": 5, "ACT12": 6]

    private struct Notification: Decodable {
        struct Parameters: Decodable {
            let k: String
            let act: Int
            let ag: Int?
        }
        let m: String
        let p: Parameters
    }

    static func decode(_ data: Data, actionBindings: [String: Int] = [:]) -> Made90Simulator.Signal? {
        guard data.count <= 1024,
              let notification = try? JSONDecoder().decode(Notification.self, from: data),
              notification.m == "v.oai.hid" else { return nil }
        // k identifies the pressed key; ag may describe the active Agent instead.
        let key: Made90Simulator.Key
        if let index = ["AG00", "AG01", "AG02", "AG03", "AG04", "AG05"].firstIndex(of: notification.p.k) {
            key = .agent(index)
        } else if commandKeyIndices[notification.p.k] != nil,
                  let index = actionBindings[notification.p.k], DeckCommand.defaults.indices.contains(index),
                  actionBindings.values.filter({ $0 == index }).count == 1 {
            // Explicit local mapping only. Never interpret factory approval keys
            // as confirmation, permission decisions, or immediate execution.
            key = .command(index)
        } else { return nil }
        switch notification.p.act {
        case 0: return .keyUp(key)
        case 1: return .keyDown(key)
        default: return nil
        }
    }
}
