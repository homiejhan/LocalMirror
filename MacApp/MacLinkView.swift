import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

struct MacLinkView: View {
    let status: LinkStatus
    let pairing: Pairing
    let note: String?
    @Binding var hidesCode: Bool
    let makeNewCode: () -> Void

    @State private var confirmsNewCode = false

    var body: some View {
        VStack(spacing: 16) {
            content
                .frame(maxHeight: .infinity)
            if let note {
                Text(note).font(.callout).foregroundStyle(.red)
            }
            Button("New Pairing Code…") { confirmsNewCode = true }
                .confirmationDialog("Make a new pairing code?", isPresented: $confirmsNewCode) {
                    Button("Make New Code", action: makeNewCode)
                } message: {
                    Text("An iPhone paired with the current code will disconnect until it scans the new one.")
                }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(width: 380, height: 500)
    }

    @ViewBuilder private var content: some View {
        switch status {
        case .connected(let peer):
            LinkMessageView(
                symbol: "iphone.radiowaves.left.and.right", tint: .green,
                title: "Connected to \(peer.name)", detail: peer.summary)
        case .needsLocalNetworkPermission:
            VStack(spacing: 16) {
                LinkMessageView(
                    symbol: "lock.shield", tint: .orange, title: "Local network access is off",
                    detail: "LocalMirror needs it to find your iPhone. Turn it on in Privacy & Security.")
                Button("Open Settings") { NSWorkspace.shared.open(Self.localNetworkSettings) }
            }
        case .failed(let reason):
            LinkMessageView(
                symbol: "exclamationmark.triangle", tint: .orange, title: "Can’t look for your iPhone",
                detail: "Check that Wi-Fi is on. Trying again.\n\(reason)")
        case .stopped, .searching, .connecting:
            if hidesCode { waiting } else { pairingCode }
        }
    }

    private var waiting: some View {
        VStack(spacing: 16) {
            LinkMessageView(
                symbol: "iphone.slash", tint: .secondary, title: "Looking for your iPhone",
                detail: "Open LocalMirror on your iPhone and keep Wi-Fi on for both devices.")
            Button("Show Pairing Code") { hidesCode = false }
        }
    }

    private var pairingCode: some View {
        VStack(spacing: 12) {
            Text("Pair your iPhone").font(.title2.bold())
            Text("With LocalMirror installed on your iPhone, point its Camera at this code.")
                .foregroundStyle(.secondary)
            if let image = Self.qrCode(for: pairing.url) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 220, height: 220)
                    .padding(12)
                    .background(.white, in: .rect(cornerRadius: 12))
                    .accessibilityLabel("Pairing code \(pairing.displayCode)")
                    .contextMenu { Button("Copy Pairing Link", action: copyLink) }
            }
            Text(pairing.displayCode).font(.title3.monospaced())
            Text("Wi-Fi must be on for both. They don’t need to join a network.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func copyLink() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(pairing.url.absoluteString, forType: .string)
    }

    private static let localNetworkSettings = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!

    private static func qrCode(for url: URL) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
            let image = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }
}
