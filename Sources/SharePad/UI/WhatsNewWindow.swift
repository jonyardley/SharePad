import AppKit
import SwiftUI

@MainActor
enum WhatsNewWindow {
    static let windowID = NSUserInterfaceItemIdentifier("SharePad.whatsNewWindow")

    private static var window: WhatsNewPanel?

    static func present(model: AppModel, pairing: @escaping () -> (any PairingOffering)?) {
        guard window == nil else { return }
        let win = WhatsNewPanel()
        let flow = WhatsNewFlow(pairing: pairing, onSeen: { model.markWhatsNewSeen() })
        win.onClose = {
            flow.closed()
            window = nil
        }
        let hosting = NSHostingController(
            rootView: WhatsNewView(
                model: model,
                onDismiss: { [weak win] in win?.close() },
                onPair: { [weak win] in
                    flow.pair()
                    win?.close()
                }
            )
        )
        win.contentViewController = hosting
        win.setContentSize(hosting.view.fittingSize)
        win.center()
        window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }
}

// A pairing code starts the listener, which raises the Local Network prompt (#277).
@MainActor
final class WhatsNewFlow {
    private let pairing: () -> (any PairingOffering)?
    private let onSeen: () -> Void

    init(pairing: @escaping () -> (any PairingOffering)?, onSeen: @escaping () -> Void) {
        self.pairing = pairing
        self.onSeen = onSeen
    }

    func pair() {
        pairing()?.openPairingWindow()
    }

    func closed() {
        onSeen()
    }
}

private final class WhatsNewPanel: NSWindow {
    var onClose: (() -> Void)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: WhatsNewView.width, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        title = "What's New in SharePad"
        identifier = WhatsNewWindow.windowID
        isReleasedWhenClosed = false
        // Set before it is ordered in: the sharing guard sweeps on becoming key, and a
        // window shown while another app is active may never become key.
        sharingType = .none
    }

    override func cancelOperation(_: Any?) {
        close()
    }

    override func close() {
        let onClose = onClose
        self.onClose = nil
        onClose?()
        super.close()
    }
}

struct WhatsNewView: View {
    let model: AppModel
    let onDismiss: () -> Void
    let onPair: () -> Void

    static let width: CGFloat = 440

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.section) {
            VStack(alignment: .leading, spacing: Theme.Spacing.row) {
                Text("Draw without the cable")
                    .font(.title2.bold())
                Text("""
                Your iPad can now share over Wi-Fi with the free SharePad app from \
                the App Store. Pair once, then open it and draw.
                """)
                .fixedSize(horizontal: false, vertical: true)
            }
            switch model.whatsNewGuidance {
            case .pairHere:
                Text("""
                Pair an iPad… shows a code to scan with your iPad's camera. It gets the \
                iPad app and pairs in one go.
                """)
                .fixedSize(horizontal: false, vertical: true)
            case .pairFromMenu:
                Text("To pair, click the SharePad icon in the menu bar, then Pair an iPad…")
                    .fixedSize(horizontal: false, vertical: true)
            case let .paired(iPad):
                Label("Paired with \(iPad)", systemImage: "checkmark.circle.fill")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text("The cable still works as before.")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                switch model.whatsNewButtons {
                case .pairOrNotNow:
                    Button("Not Now", action: onDismiss)
                        .keyboardShortcut(.cancelAction)
                    Button("Pair an iPad…", action: onPair)
                        .keyboardShortcut(.defaultAction)
                case .done:
                    Button("Done", action: onDismiss)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(Theme.Spacing.window)
        .frame(width: Self.width)
    }
}
