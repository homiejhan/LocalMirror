import SwiftUI

struct PhoneLinkView: View {
    let isPaired: Bool
    let status: LinkStatus
    let lastCloseReason: LinkSession.CloseReason?
    let paste: (URL) -> Void
    let forget: () -> Void

    @State private var confirmsForget = false

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            if isPaired { linkState } else { pairingHelp }
            Spacer()
            if isPaired {
                Button("Forget This Mac", role: .destructive) { confirmsForget = true }
                    .confirmationDialog("Forget this Mac?", isPresented: $confirmsForget) {
                        Button("Forget This Mac", role: .destructive, action: forget)
                    } message: {
                        Text("To connect again, scan the code on your Mac.")
                    }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }

    private var pairingHelp: some View {
        VStack(spacing: 24) {
            LinkMessageView(
                symbol: "qrcode.viewfinder", tint: .accentColor, title: "Pair with your Mac",
                detail: "Open LocalMirror on your Mac, then point the iPhone’s Camera app at the code.")
            VStack(spacing: 8) {
                Text("Or right-click the code on your Mac, copy the link and paste it here.")
                    .font(.callout).foregroundStyle(.secondary)
                PasteButton(payloadType: String.self) { strings in
                    guard let url = strings.first.flatMap(URL.init(string:)) else { return }
                    Task { @MainActor in paste(url) }
                }
            }
            .multilineTextAlignment(.center)
        }
    }

    @ViewBuilder private var linkState: some View {
        switch status {
        case .connected(let peer):
            LinkMessageView(
                symbol: "laptopcomputer", tint: .green, title: "Connected to \(peer.name)",
                detail: peer.summary)
        case .needsLocalNetworkPermission:
            LinkMessageView(
                symbol: "lock.shield", tint: .orange, title: "Local network access is off",
                detail: "Turn it on in Settings > Apps > LocalMirror, so this iPhone can find your Mac.")
        case .failed(let reason):
            LinkMessageView(
                symbol: "exclamationmark.triangle", tint: .orange, title: "Can’t look for your Mac",
                detail: "Check that Wi-Fi is on. Trying again.\n\(reason)")
        case .stopped, .searching, .connecting:
            LinkMessageView(
                symbol: "laptopcomputer.slash", tint: .secondary, title: "Looking for your Mac",
                detail: searchHint)
        }
    }

    private var searchHint: String {
        switch lastCloseReason {
        case .neverConnected:
            "Your Mac is nearby but isn’t answering. If this goes on, scan its code again."
        case .versionMismatch:
            "The Mac app is a different version. Update LocalMirror on both devices."
        default:
            "Open LocalMirror on your Mac and keep Wi-Fi on for both. If you made a new code, scan it."
        }
    }
}
