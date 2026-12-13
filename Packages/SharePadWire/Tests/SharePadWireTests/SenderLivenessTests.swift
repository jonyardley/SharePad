import Foundation
@testable import SharePadWire
import XCTest

final class SenderLivenessTests: XCTestCase {
    private let mac = Hello(deviceID: UUID(), deviceName: "Mac")

    private let timedOut: [SenderLink.Effect] = [
        .closeConnection, .stopStreaming, .stopBrowsing, .scheduleRetry(after: 0.5),
    ]

    private func live(_ link: inout SenderLink, peer: String = "Studio") {
        _ = link.reduce(.start)
        _ = link.reduce(.found([peer]))
        _ = link.reduce(.connectionReady)
        _ = link.reduce(.helloReceived(mac))
    }

    private func redial(_ link: inout SenderLink) {
        _ = link.reduce(.connectionLost)
        _ = link.reduce(.retryElapsed)
        _ = link.reduce(.found(["Studio"]))
        _ = link.reduce(.connectionReady)
        _ = link.reduce(.helloReceived(mac))
    }

    private func ping(_ link: inout SenderLink) -> Int? {
        let effects = link.reduce(.messageReceived(isPing: true))
        guard case let .scheduleLivenessCheck(generation, after) = effects.first else { return nil }
        XCTAssertEqual(after, 3)
        return generation
    }

    func testNothingArmsLivenessBeforeTheFirstPing() {
        var link = SenderLink()
        live(&link)
        XCTAssertEqual(link.reduce(.messageReceived(isPing: false)), [])
        _ = link.reduce(.pauseReceived(.cable))
        XCTAssertEqual(link.reduce(.messageReceived(isPing: false)), [])
        for generation in 0 ... 3 {
            XCTAssertEqual(link.reduce(.livenessElapsed(generation: generation)), [])
        }
        XCTAssertEqual(link.phase, .paused("Studio", .cable))
    }

    func testAPingBeforeTheLinkIsLiveArmsNothing() {
        var link = SenderLink()
        _ = link.reduce(.start)
        _ = link.reduce(.found(["Studio"]))
        _ = link.reduce(.connectionReady)
        XCTAssertEqual(link.reduce(.messageReceived(isPing: true)), [])
        _ = link.reduce(.helloReceived(mac))
        XCTAssertEqual(link.reduce(.messageReceived(isPing: false)), [])
    }

    func testOnceArmedAnyMessageResetsTheCheck() throws {
        var link = SenderLink()
        live(&link)
        let first = try XCTUnwrap(ping(&link))
        XCTAssertEqual(
            link.reduce(.messageReceived(isPing: false)),
            [.scheduleLivenessCheck(generation: first + 1, after: 3)]
        )
        XCTAssertEqual(link.reduce(.livenessElapsed(generation: first)), [])
        XCTAssertEqual(link.phase, .live("Studio"))
        XCTAssertEqual(link.reduce(.livenessElapsed(generation: first + 1)), timedOut)
        XCTAssertEqual(link.phase, .backingOff)
    }

    func testATimeoutFromLiveClosesStopsAndBacksOff() throws {
        var link = SenderLink()
        live(&link)
        let generation = try XCTUnwrap(ping(&link))
        XCTAssertEqual(link.reduce(.livenessElapsed(generation: generation)), timedOut)
        XCTAssertEqual(link.phase, .backingOff)
        XCTAssertEqual(link.reduce(.connectionLost), [])
        XCTAssertEqual(link.reduce(.retryElapsed), [.startBrowsing])
    }

    func testATimeoutFromPausedClosesStopsAndBacksOff() throws {
        var link = SenderLink()
        live(&link)
        _ = ping(&link)
        _ = link.reduce(.pauseReceived(.cable))
        let generation = try XCTUnwrap(ping(&link))
        XCTAssertEqual(link.reduce(.livenessElapsed(generation: generation)), timedOut)
        XCTAssertEqual(link.phase, .backingOff)
    }

    func testLeavingLiveOrPausedDisarms() throws {
        var link = SenderLink()
        live(&link)
        let generation = try XCTUnwrap(ping(&link))
        _ = link.reduce(.connectionLost)
        XCTAssertEqual(link.reduce(.livenessElapsed(generation: generation)), [])
        XCTAssertEqual(link.reduce(.messageReceived(isPing: false)), [])

        link = SenderLink()
        live(&link)
        _ = ping(&link)
        _ = link.reduce(.pauseReceived(.trial))
        let paused = try XCTUnwrap(ping(&link))
        _ = link.reduce(.stop)
        XCTAssertEqual(link.reduce(.livenessElapsed(generation: paused)), [])
        XCTAssertEqual(link.phase, .idle)
    }

    func testACheckFromTheLastConnectionDoesNothingOnAnUnpingedNewOne() throws {
        var link = SenderLink()
        live(&link)
        let old = try XCTUnwrap(ping(&link))
        redial(&link)
        XCTAssertEqual(link.reduce(.messageReceived(isPing: false)), [])
        XCTAssertEqual(link.reduce(.livenessElapsed(generation: old)), [])
        XCTAssertEqual(link.phase, .live("Studio"))
    }

    func testACheckFromTheLastConnectionDoesNothingOnAPingedNewOne() throws {
        var link = SenderLink()
        live(&link)
        let old = try XCTUnwrap(ping(&link))
        redial(&link)
        let new = try XCTUnwrap(ping(&link))
        XCTAssertGreaterThan(new, old)
        XCTAssertEqual(link.reduce(.livenessElapsed(generation: old)), [])
        XCTAssertEqual(link.phase, .live("Studio"))
    }

    func testPingsOnAnArmedLinkLeaveThePhaseAsItIs() throws {
        var link = SenderLink()
        live(&link)
        let first = try XCTUnwrap(ping(&link))
        let second = try XCTUnwrap(ping(&link))
        XCTAssertEqual(link.reduce(.livenessElapsed(generation: first)), [])
        XCTAssertEqual(second, first + 1)
        XCTAssertEqual(link.phase, .live("Studio"))
        _ = link.reduce(.pauseReceived(.cable))
        _ = ping(&link)
        XCTAssertEqual(link.phase, .paused("Studio", .cable))
    }

    func testOnlyALivenessTimeoutFromLiveOrPausedCountsAsASilentDrop() throws {
        var link = SenderLink()
        live(&link)
        let generation = try XCTUnwrap(ping(&link))
        let before = link.phase
        let event = SenderLink.Event.livenessElapsed(generation: generation)
        _ = link.reduce(event)
        XCTAssertTrue(SenderLink.droppedSilentLink(event, was: before, now: link.phase))

        XCTAssertTrue(SenderLink.droppedSilentLink(
            event,
            was: .paused("Studio", .trial),
            now: .backingOff
        ))
        XCTAssertFalse(SenderLink.droppedSilentLink(
            event,
            was: .live("Studio"),
            now: .live("Studio")
        ))
        XCTAssertFalse(SenderLink.droppedSilentLink(event, was: .backingOff, now: .backingOff))
        XCTAssertFalse(SenderLink.droppedSilentLink(
            .connectionLost,
            was: .live("Studio"),
            now: .backingOff
        ))
    }
}
