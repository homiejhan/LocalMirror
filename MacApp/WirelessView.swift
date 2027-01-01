import SwiftUI

@MainActor
final class MacModel: ObservableObject {
    @Published private(set) var pairing: Pairing
    @Published private(set) var saveError: String?
    let host: LinkHost

    private let store: PairingStore

    init(store: PairingStore = .standard) {
        self.store = store
        let saved = store.load()
        let pairing = saved ?? .generate()
        self.pairing = pairing
        host = LinkHost(pairing: pairing, deviceName: Host.current().localizedName ?? "Mac")
        if saved == nil { save(pairing) }
        host.start()
    }

    /// Makes a new code. Any iPhone paired with the old one has to scan again.
    func makeNewCode() {
        pairing = .generate()
        save(pairing)
        host.replacePairing(with: pairing)
    }

    private func save(_ pairing: Pairing) {
        do {
            try store.save(pairing)
            saveError = nil
        } catch {
            saveError = "Couldn’t save the pairing, so you’ll have to scan again next time."
        }
    }
}

/// The wireless window. The Mac is findable over Wi-Fi only once this has been opened.
struct WirelessView: View {
    @StateObject private var model = MacModel()

    var body: some View { WirelessLinkView(model: model, host: model.host) }
}

private struct WirelessLinkView: View {
    @ObservedObject var model: MacModel
    @ObservedObject var host: LinkHost
    /// The code is a key, so it stays hidden once an iPhone has used it.
    @AppStorage("hidesPairingCode") private var hidesCode = false

    var body: some View {
        MacLinkView(
            status: host.status, pairing: model.pairing, note: model.saveError, hidesCode: $hidesCode,
            makeNewCode: {
                model.makeNewCode()
                hidesCode = false
            }
        )
        .onChange(of: host.status) { _, status in
            if case .connected = status { hidesCode = true }
        }
    }
}
