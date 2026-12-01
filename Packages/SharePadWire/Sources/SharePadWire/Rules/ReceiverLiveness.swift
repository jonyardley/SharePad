import Foundation

// Bytes, not whole messages, count as heard: on weak Wi-Fi a keyframe can take
// longer than the limit to arrive (specs/wireless-liveness.md).
public struct ReceiverLiveness: Equatable, Sendable {
    public static let pingInterval: TimeInterval = 1
    public static let silenceLimit: TimeInterval = 3

    public enum Effect: Equatable, Sendable {
        case sendPing(ConnectionID)
        case close(ConnectionID)
    }

    public private(set) var watched: ConnectionID?
    public private(set) var lastHeard: TimeInterval = 0

    public init() {}

    public mutating func heard(_ id: ConnectionID, at now: TimeInterval) {
        guard id == watched else { return }
        lastHeard = now
    }

    public mutating func tick(live: ConnectionID?, at now: TimeInterval) -> Effect? {
        guard let live else {
            watched = nil
            return nil
        }
        guard live == watched else {
            watched = live
            lastHeard = now
            return .sendPing(live)
        }
        guard now - lastHeard < Self.silenceLimit else {
            watched = nil
            return .close(live)
        }
        return .sendPing(live)
    }
}
