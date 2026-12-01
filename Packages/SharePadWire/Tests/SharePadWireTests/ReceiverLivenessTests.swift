@testable import SharePadWire
import XCTest

final class ReceiverLivenessTests: XCTestCase {
    func testNothingLiveMeansNoPings() {
        var liveness = ReceiverLiveness()
        XCTAssertNil(liveness.tick(live: nil, at: 0))
    }

    func testANewLiveConnectionIsPingedAtOnce() {
        var liveness = ReceiverLiveness()
        XCTAssertEqual(liveness.tick(live: 1, at: 10), .sendPing(1))
        XCTAssertEqual(liveness.watched, 1)
        XCTAssertEqual(liveness.lastHeard, 10)
    }

    func testBytesKeepTheLinkAlive() {
        var liveness = ReceiverLiveness()
        _ = liveness.tick(live: 1, at: 0)
        for second in 1 ... 10 {
            liveness.heard(1, at: Double(second) - 0.5)
            XCTAssertEqual(liveness.tick(live: 1, at: Double(second)), .sendPing(1))
        }
    }

    func testThreeSecondsOfSilenceClosesTheLink() {
        var liveness = ReceiverLiveness()
        _ = liveness.tick(live: 1, at: 0)
        XCTAssertEqual(liveness.tick(live: 1, at: 1), .sendPing(1))
        XCTAssertEqual(liveness.tick(live: 1, at: 2), .sendPing(1))
        XCTAssertEqual(liveness.tick(live: 1, at: 2.9), .sendPing(1))
        XCTAssertEqual(liveness.tick(live: 1, at: 3), .close(1))
        XCTAssertNil(liveness.watched)
    }

    func testBytesFromAnotherConnectionDoNotCount() {
        var liveness = ReceiverLiveness()
        _ = liveness.tick(live: 1, at: 0)
        liveness.heard(2, at: 2.5)
        XCTAssertEqual(liveness.tick(live: 1, at: 3), .close(1))
    }

    func testAReplacedConnectionStartsAFreshWatch() {
        var liveness = ReceiverLiveness()
        _ = liveness.tick(live: 1, at: 0)
        XCTAssertEqual(liveness.tick(live: 2, at: 2.5), .sendPing(2))
        XCTAssertEqual(liveness.tick(live: 2, at: 5), .sendPing(2))
        XCTAssertEqual(liveness.tick(live: 2, at: 5.5), .close(2))
    }

    func testAConnectionAdoptedAfterALongSilenceIsNotMeasuredAgainstTheOldOne() {
        var liveness = ReceiverLiveness()
        _ = liveness.tick(live: 1, at: 0)
        liveness.heard(2, at: 9)
        XCTAssertEqual(liveness.tick(live: 2, at: 10), .sendPing(2))
        XCTAssertEqual(liveness.lastHeard, 10)
        XCTAssertEqual(liveness.tick(live: 2, at: 12.9), .sendPing(2))
    }

    func testAHoldStopsTheWatchAndTheSamePeerReturningStartsAgain() {
        var liveness = ReceiverLiveness()
        _ = liveness.tick(live: 1, at: 0)
        XCTAssertNil(liveness.tick(live: nil, at: 1))
        XCTAssertNil(liveness.watched)
        XCTAssertEqual(liveness.tick(live: 1, at: 9), .sendPing(1))
        XCTAssertEqual(liveness.tick(live: 1, at: 11), .sendPing(1))
    }
}
