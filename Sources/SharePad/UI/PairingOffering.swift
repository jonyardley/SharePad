import Foundation

@MainActor
protocol PairingOffering: AnyObject {
    func openPairingWindow()
}

@MainActor
final class ModelPairingOffer: PairingOffering {
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
    }

    func openPairingWindow() {
        let display = PairingCodeDisplay(model.wirelessStatus.pairing, at: .now, requestedAt: nil)
        PairingPanel.present(model: model, mintingCode: !display.hasLiveCode)
    }
}
