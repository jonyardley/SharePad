import CoreVideo
import Foundation
import ImageIO
import os
import SharePadWire

final class CaptureContext: Sendable {
    struct Decision: Equatable {
        let allowed: Bool
        let crop: CanvasRect?
    }

    private struct State {
        var gate = FrameGate()
        var layout: CanvasLayout?
        var loggedInputs: CropInputs?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let log = Logger(subsystem: "co.sharepad.ipad", category: "capture")

    func overlay(_ overlay: Overlay, shown: Bool, at now: TimeInterval) {
        state.withLock { $0.gate.overlay(overlay, shown: shown, at: now) }
    }

    func setLayout(_ layout: CanvasLayout, at now: TimeInterval) {
        state.withLock { state in
            let changed = state.layout.map(CanvasCrop.shareableRect) != CanvasCrop
                .shareableRect(of: layout)
            if changed, state.layout != nil {
                state.gate.hold(for: FrameGate.recrop, at: now)
            }
            state.layout = layout
        }
    }

    func decide(for frame: CapturedFrame, at now: TimeInterval) -> Decision {
        if frame.isCanvasOnly {
            state.withLock { $0.loggedInputs = nil }
            return Decision(allowed: true, crop: .whole(
                width: Int32(CVPixelBufferGetWidth(frame.pixelBuffer)),
                height: Int32(CVPixelBufferGetHeight(frame.pixelBuffer))
            ))
        }
        let (gate, layout) = state.withLock { ($0.gate, $0.layout) }
        guard let layout else { return Decision(allowed: false, crop: nil) }
        let inputs = CropInputs(
            layout: layout,
            bufferWidth: CVPixelBufferGetWidth(frame.pixelBuffer),
            bufferHeight: CVPixelBufferGetHeight(frame.pixelBuffer),
            orientation: frame.orientation
        )
        let crop = CanvasCrop.pixelRect(
            for: layout,
            bufferWidth: inputs.bufferWidth,
            bufferHeight: inputs.bufferHeight,
            orientation: inputs.orientation
        )
        if state.withLock({ $0.loggedInputs.replace(with: inputs) }) {
            log.notice("crop \(inputs.summary(crop: crop), privacy: .public)")
        }
        return Decision(allowed: crop != nil && gate.allowsFrame(at: now), crop: crop)
    }
}

// ── Crop diagnostics (#168) ──

struct CropInputs: Equatable {
    let layout: CanvasLayout
    let bufferWidth: Int
    let bufferHeight: Int
    let orientation: CGImagePropertyOrientation

    func summary(crop: CanvasRect?) -> String {
        let area = CanvasCrop.shareableRect(of: layout)
        let pixels = crop.map { "\($0.x),\($0.y) \($0.width)x\($0.height)" } ?? "none"
        return "window=\(layout.window) canvas=\(layout.canvas) shareable=\(area) "
            + "obstructions=\(layout.obstructions) buffer=\(bufferWidth)x\(bufferHeight) "
            + "orientation=\(orientation.rawValue) pixels=\(pixels)"
    }
}

extension CropInputs? {
    mutating func replace(with inputs: CropInputs) -> Bool {
        guard self != inputs else { return false }
        self = inputs
        return true
    }
}
