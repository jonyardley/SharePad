import Foundation

public struct SenderLink: Equatable, Sendable {
    public static let connectTimeout: TimeInterval = 5
    public static let retryDelays: ClosedRange<TimeInterval> = 0.5 ... 5
    public static let livenessTimeout: TimeInterval = 3

    public enum Phase: Equatable, Sendable {
        case idle
        case searching
        case connecting(String)
        case handshaking(String)
        case live(String)
        case paused(String, PauseReason)
        case backingOff
        case incompatible(String, peerVersion: UInt16)

        public var dialling: String? {
            switch self {
            case let .connecting(peer), let .handshaking(peer): peer
            default: nil
            }
        }

        public var connected: Bool {
            switch self {
            case .live, .paused: true
            default: false
            }
        }

        public var browsing: Bool {
            switch self {
            case .searching, .connecting: true
            default: false
            }
        }
    }

    public enum Event: Equatable, Sendable {
        case start
        case stop
        case found([String])
        case connectionReady
        case helloReceived(Hello)
        case pauseReceived(PauseReason)
        case resumeReceived
        case connectionLost
        case connectTimedOut(attempt: Int)
        case retryElapsed
        case messageReceived(isPing: Bool)
        case livenessElapsed(generation: Int)
    }

    public enum Effect: Equatable, Sendable {
        case startBrowsing
        case stopBrowsing
        case connect(String)
        case scheduleConnectTimeout(attempt: Int, after: TimeInterval)
        case closeConnection
        case sendHello
        case startStreaming
        case pauseStreaming
        case resumeStreaming
        case stopStreaming
        case scheduleRetry(after: TimeInterval)
        case scheduleLivenessCheck(generation: Int, after: TimeInterval)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var lastPeer: String?
    public private(set) var retryDelay = Self.retryDelays.lowerBound
    private var attempt = 0
    private var livenessArmed = false
    private var livenessGeneration = 0

    public init(lastPeer: String? = nil) {
        self.lastPeer = lastPeer
    }

    public mutating func reduce(_ event: Event) -> [Effect] {
        let effects = effects(for: event)
        if !phase.connected { livenessArmed = false }
        return effects
    }

    private mutating func effects(for event: Event) -> [Effect] {
        switch event {
        case .start, .retryElapsed:
            startSearching(after: event)
        case .stop:
            stop()
        case let .found(names):
            found(names)
        case .connectionReady:
            connectionReady()
        case let .helloReceived(hello):
            helloReceived(hello)
        case let .pauseReceived(reason):
            pause(reason)
        case .resumeReceived:
            resume()
        case .connectionLost:
            connectionLost()
        case let .connectTimedOut(timedOut):
            connectTimedOut(attempt: timedOut)
        case .messageReceived, .livenessElapsed:
            liveness(event)
        }
    }

    private mutating func startSearching(after event: Event) -> [Effect] {
        switch (event, phase) {
        case (.start, .idle), (.retryElapsed, .backingOff):
            phase = .searching
            return [.startBrowsing]
        default:
            return []
        }
    }

    private mutating func stop() -> [Effect] {
        guard phase != .idle else { return [] }
        phase = .idle
        retryDelay = Self.retryDelays.lowerBound
        return [.stopStreaming, .closeConnection, .stopBrowsing]
    }

    private mutating func found(_ names: [String]) -> [Effect] {
        guard phase == .searching, let pick = pick(from: names) else { return [] }
        phase = .connecting(pick)
        attempt += 1
        return [
            .connect(pick),
            .scheduleConnectTimeout(attempt: attempt, after: Self.connectTimeout),
        ]
    }

    private mutating func connectionReady() -> [Effect] {
        guard case let .connecting(peer) = phase else { return [] }
        phase = .handshaking(peer)
        return [.stopBrowsing, .sendHello]
    }

    private mutating func helloReceived(_ hello: Hello) -> [Effect] {
        guard case let .handshaking(peer) = phase else { return [] }
        guard WireProtocol.supportedVersions.contains(hello.protocolVersion) else {
            phase = .incompatible(peer, peerVersion: hello.protocolVersion)
            return [.closeConnection]
        }
        phase = .live(peer)
        lastPeer = peer
        retryDelay = Self.retryDelays.lowerBound
        return [.startStreaming]
    }

    private mutating func pause(_ reason: PauseReason) -> [Effect] {
        switch phase {
        case let .live(peer):
            phase = .paused(peer, reason)
            return [.pauseStreaming]
        case let .paused(peer, _):
            phase = .paused(peer, reason)
            return []
        default:
            return []
        }
    }

    private mutating func resume() -> [Effect] {
        guard case let .paused(peer, _) = phase else { return [] }
        phase = .live(peer)
        return [.resumeStreaming]
    }

    private mutating func connectionLost() -> [Effect] {
        switch phase {
        case .connecting, .handshaking:
            backOff()
        case .live, .paused:
            [.stopStreaming] + backOff()
        case .idle, .searching, .backingOff, .incompatible:
            []
        }
    }

    private mutating func connectTimedOut(attempt timedOut: Int) -> [Effect] {
        guard timedOut == attempt else { return [] }
        switch phase {
        case .connecting, .handshaking:
            return [.closeConnection] + backOff()
        default:
            return []
        }
    }

    // Only a ping arms it, so a 1.3.0 Mac that never pings never trips it
    // (specs/wireless-liveness.md, key decision 3).
    private mutating func liveness(_ event: Event) -> [Effect] {
        switch event {
        case let .messageReceived(isPing):
            messageReceived(isPing: isPing)
        case let .livenessElapsed(generation):
            livenessElapsed(generation: generation)
        default:
            []
        }
    }

    private mutating func messageReceived(isPing: Bool) -> [Effect] {
        guard phase.connected, livenessArmed || isPing else { return [] }
        livenessArmed = true
        livenessGeneration += 1
        return [.scheduleLivenessCheck(generation: livenessGeneration, after: Self.livenessTimeout)]
    }

    private mutating func livenessElapsed(generation: Int) -> [Effect] {
        guard livenessArmed, generation == livenessGeneration, phase.connected else { return [] }
        return [.closeConnection, .stopStreaming] + backOff()
    }

    public static func droppedSilentLink(_ event: Event, was: Phase, now: Phase) -> Bool {
        guard case .livenessElapsed = event else { return false }
        return was.connected && !now.connected
    }

    private mutating func backOff() -> [Effect] {
        phase = .backingOff
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, Self.retryDelays.upperBound)
        return [.stopBrowsing, .scheduleRetry(after: delay)]
    }

    private func pick(from names: [String]) -> String? {
        if let lastPeer, names.contains(lastPeer) { return lastPeer }
        return names.first
    }
}
