import CoreMedia
import CoreVideo
@testable import SharePadPad
import SharePadWire
import XCTest

final class CaptureContextTests: XCTestCase {
    func testACanvasOnlyFrameGoesOutWholeWithNoLayout() throws {
        let decision = try CaptureContext().decide(for: frame(isCanvasOnly: true), at: 0)
        XCTAssertEqual(decision, .init(allowed: true, crop: .whole(width: 40, height: 30)))
    }

    func testACanvasOnlyFrameIgnoresOverlays() throws {
        let context = CaptureContext()
        context.overlay(.settings, shown: true, at: 0)
        XCTAssertTrue(try context.decide(for: frame(isCanvasOnly: true), at: 1).allowed)
    }

    func testAScreenFrameWithNoLayoutIsHeld() throws {
        let decision = try CaptureContext().decide(for: frame(isCanvasOnly: false), at: 0)
        XCTAssertEqual(decision, .init(allowed: false, crop: nil))
    }

    func testASecondLayoutHoldsFramesUntilTheRecropInterval() throws {
        let context = CaptureContext()
        context.setLayout(layout(), at: 0)
        let changedAt: TimeInterval = 10
        context.setLayout(
            layout(canvas: CGRect(x: 0, y: 0, width: 400, height: 150)),
            at: changedAt
        )
        let crop = CanvasRect(x: 0, y: 0, width: 40, height: 15)

        XCTAssertEqual(
            try context.decide(
                for: frame(isCanvasOnly: false),
                at: changedAt + FrameGate.recrop - 0.01
            ),
            .init(allowed: false, crop: crop)
        )
        XCTAssertEqual(
            try context.decide(
                for: frame(isCanvasOnly: false),
                at: changedAt + FrameGate.recrop + 0.01
            ),
            .init(allowed: true, crop: crop)
        )
    }

    func testTheFirstLayoutSendsFramesAtOnce() throws {
        let context = CaptureContext()
        context.setLayout(layout(), at: 10)
        XCTAssertTrue(try context.decide(for: frame(isCanvasOnly: false), at: 10).allowed)
    }

    func testALayoutThatKeepsTheShareableAreaDoesNotHoldFrames() throws {
        let context = CaptureContext()
        let canvas = CGRect(x: 0, y: 0, width: 400, height: 250)
        context.setLayout(layout(canvas: canvas), at: 0)
        context.setLayout(
            layout(canvas: canvas, obstructions: [CGRect(x: 0, y: 260, width: 400, height: 40)]),
            at: 10
        )
        XCTAssertTrue(try context.decide(for: frame(isCanvasOnly: false), at: 10).allowed)
    }

    func testAScreenFrameWithALayoutIsHeldWhileAnOverlayIsShown() throws {
        let context = CaptureContext()
        context.setLayout(layout(), at: 0)
        context.overlay(.settings, shown: true, at: 0)
        XCTAssertEqual(
            try context.decide(for: frame(isCanvasOnly: false), at: 1),
            .init(allowed: false, crop: .whole(width: 40, height: 30))
        )
    }

    func testALayoutWithNoShareableAreaIsHeld() throws {
        let context = CaptureContext()
        let canvas = CGRect(x: 0, y: 0, width: 400, height: 300)
        context.setLayout(layout(canvas: canvas, obstructions: [canvas]), at: 0)
        XCTAssertEqual(
            try context.decide(for: frame(isCanvasOnly: false), at: 1),
            .init(allowed: false, crop: nil)
        )
    }

    func testCropInputsAreLoggedOnlyWhenTheyChange() {
        var logged: CropInputs?
        let first = CropInputs(
            layout: layout(),
            bufferWidth: 40,
            bufferHeight: 30,
            orientation: .up
        )
        let rotated = CropInputs(
            layout: layout(),
            bufferWidth: 40,
            bufferHeight: 30,
            orientation: .right
        )

        XCTAssertTrue(logged.replace(with: first))
        XCTAssertFalse(logged.replace(with: first))
        XCTAssertTrue(logged.replace(with: rotated))
    }

    func testCropSummaryNamesEveryInput() {
        let inputs = CropInputs(
            layout: layout(),
            bufferWidth: 40,
            bufferHeight: 30,
            orientation: .up
        )
        XCTAssertEqual(
            inputs.summary(crop: CanvasRect(x: 0, y: 0, width: 40, height: 30)),
            "window=(400.0, 300.0) canvas=(0.0, 0.0, 400.0, 300.0) "
                + "shareable=(0.0, 0.0, 400.0, 300.0) obstructions=[] buffer=40x30 "
                + "orientation=1 pixels=0,0 40x30"
        )
    }

    private func layout(
        canvas: CGRect = CGRect(x: 0, y: 0, width: 400, height: 300),
        obstructions: [CGRect] = []
    ) -> CanvasLayout {
        CanvasLayout(
            canvas: canvas,
            window: CGSize(width: 400, height: 300),
            obstructions: obstructions
        )
    }

    private func frame(isCanvasOnly: Bool) throws -> CapturedFrame {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 40, 30, kCVPixelFormatType_32BGRA, nil, &buffer)
        return try CapturedFrame(
            pixelBuffer: XCTUnwrap(buffer),
            presentationTime: .zero,
            orientation: .up,
            isCanvasOnly: isCanvasOnly
        )
    }
}

final class CaptureLaunchTests: XCTestCase {
    private func defaults(_ values: [String: Any]) throws -> UserDefaults {
        let name = "CaptureLaunchTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        values.forEach { defaults.set($1, forKey: $0) }
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return defaults
    }

    func testNoSourceMeansNoSpike() throws {
        XCTAssertNil(try CaptureLaunch.current(defaults([:])))
    }

    func testAMistypedSourceIsRefusedRatherThanRunningReplayKit() throws {
        XCTAssertNil(try CaptureLaunch.current(defaults(["captureSource": "hierachy"])))
    }

    func testReplayKitRunsTheProbeWithoutARenderer() throws {
        let launch = try XCTUnwrap(CaptureLaunch.current(defaults(["captureSource": "replayKit"])))
        XCTAssertNil(launch.method)
        XCTAssertEqual(launch.scale, 1)
    }

    func testARendererSourceKeepsItsScale() throws {
        let launch = try XCTUnwrap(CaptureLaunch.current(
            defaults(["captureSource": "layer", "captureScale": 0.5])
        ))
        XCTAssertEqual(launch.method, .layer)
        XCTAssertEqual(launch.scale, 0.5)
    }
}
