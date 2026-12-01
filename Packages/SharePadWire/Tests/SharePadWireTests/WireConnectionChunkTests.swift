import Foundation
import Network
@testable import SharePadWire
import XCTest

private final class ChunkRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [WireConnection] = []
    private var reads: [Int] = []
    private var received: [WireMessage] = []

    func keep(_ connection: WireConnection) {
        lock.withLock { kept.append(connection) }
    }

    func read(_ count: Int) {
        lock.withLock { reads.append(count) }
    }

    func record(_ message: WireMessage) {
        lock.withLock { received.append(message) }
    }

    var connections: [WireConnection] {
        lock.withLock { kept }
    }

    var byteReads: [Int] {
        lock.withLock { reads }
    }

    var messages: [WireMessage] {
        lock.withLock { received }
    }
}

final class WireConnectionChunkTests: XCTestCase {
    private let queue = DispatchQueue(label: "wire-connection-chunk-tests")

    func testABodyReadInChunksReportsProgressAndStillDecodes() throws {
        let recorder = ChunkRecorder()
        let arrived = expectation(description: "frame arrived")
        let frame = WireMessage.frame(EncodedVideoFrame(
            sequence: 7,
            isKeyframe: true,
            captureWallClock: 1.5,
            avcc: Data((0 ..< 10000).map { UInt8($0 % 251) })
        ))
        let listener = try WireListener(serviceName: nil, security: .unauthenticated, queue: queue)
        let ready = expectation(description: "listening")
        listener.onStateChange = { if case .ready = $0 { ready.fulfill() } }
        listener.onConnection = { connection in
            recorder.keep(connection)
            connection.onEvent = { event in
                if case .ready = event { connection.send(frame) }
            }
            connection.start()
        }
        listener.start()
        defer { listener.cancel() }
        wait(for: [ready], timeout: 5)

        let port = try XCTUnwrap(listener.port.flatMap(NWEndpoint.Port.init(rawValue:)))
        let client = WireConnection(
            connection: NWConnection(
                to: .hostPort(host: "127.0.0.1", port: port),
                using: WireParameters.stream()
            ),
            queue: queue,
            bodyChunkLength: 1000
        )
        defer {
            client.cancel()
            recorder.connections.forEach { $0.cancel() }
        }
        client.onBytesReceived = { recorder.read($0) }
        client.onEvent = { event in
            guard case let .message(message) = event else { return }
            recorder.record(message)
            arrived.fulfill()
        }
        client.start()
        wait(for: [arrived], timeout: 5)

        XCTAssertEqual(recorder.messages, [frame])
        let reads = recorder.byteReads
        XCTAssertEqual(reads.reduce(0, +), frame.encoded().count)
        XCTAssertGreaterThan(reads.count, 10)
        XCTAssertTrue(reads.allSatisfy { $0 <= 1000 })
    }
}
