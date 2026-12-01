@testable import SharePad
import XCTest

@MainActor
final class WhatsNewFlowTests: XCTestCase {
    private final class CountingPairing: PairingOffering {
        var offers = 0
        var ends = 0
        var windowsOpened = 0

        func display(at _: Date) -> PairingCodeDisplay {
            .waiting
        }

        func requestNewOffer() {
            offers += 1
        }

        func endOffer() {
            ends += 1
        }

        func openPairingWindow() {
            windowsOpened += 1
        }
    }

    private let pairing = CountingPairing()
    private var seen = 0

    private func flow() -> WhatsNewFlow {
        WhatsNewFlow(pairing: pairing, onSeen: { [weak self] in self?.seen += 1 })
    }

    func testShowingWhatsNewMakesNoOffer() {
        _ = flow()

        XCTAssertEqual(pairing.offers, 0)
        XCTAssertEqual(pairing.windowsOpened, 0)
    }

    func testPairOpensThePairingWindowWithoutAnOfferOfItsOwn() {
        let flow = flow()

        flow.pair()
        flow.closed()

        XCTAssertEqual(pairing.windowsOpened, 1)
        XCTAssertEqual(pairing.offers, 0)
        XCTAssertEqual(pairing.ends, 0)
        XCTAssertEqual(seen, 1)
    }

    func testClosingWithoutPairingTouchesNoPairingAndMarksSeen() {
        flow().closed()

        XCTAssertEqual(pairing.offers, 0)
        XCTAssertEqual(pairing.ends, 0)
        XCTAssertEqual(pairing.windowsOpened, 0)
        XCTAssertEqual(seen, 1)
    }
}
