@testable import SharePad
import XCTest

@MainActor
final class WhatsNewFlowTests: XCTestCase {
    private final class CountingPairing: PairingOffering {
        var windowsOpened = 0

        func openPairingWindow() {
            windowsOpened += 1
        }
    }

    private let pairing = CountingPairing()
    private var resolved = 0
    private var seen = 0

    private func flow(wireless: @escaping () -> Bool = { true }) -> WhatsNewFlow {
        WhatsNewFlow(
            pairing: { [weak self] in
                self?.resolved += 1
                return wireless() ? self?.pairing : nil
            },
            onSeen: { [weak self] in self?.seen += 1 }
        )
    }

    func testShowingWhatsNewTouchesNoPairing() {
        _ = flow()

        XCTAssertEqual(resolved, 0)
        XCTAssertEqual(pairing.windowsOpened, 0)
    }

    func testPairOpensThePairingWindow() {
        let flow = flow()

        flow.pair()
        flow.closed()

        XCTAssertEqual(pairing.windowsOpened, 1)
        XCTAssertEqual(seen, 1)
    }

    func testPairFindsWiFiThatArrivedAfterTheWindowOpened() {
        var wireless = false
        let flow = flow(wireless: { wireless })

        wireless = true
        flow.pair()

        XCTAssertEqual(pairing.windowsOpened, 1)
    }

    func testPairWithoutWiFiOpensNothing() {
        flow(wireless: { false }).pair()

        XCTAssertEqual(pairing.windowsOpened, 0)
    }

    func testClosingWithoutPairingTouchesNoPairingAndMarksSeen() {
        flow().closed()

        XCTAssertEqual(resolved, 0)
        XCTAssertEqual(pairing.windowsOpened, 0)
        XCTAssertEqual(seen, 1)
    }
}
