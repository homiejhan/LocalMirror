import SwiftUI

#if os(iOS)
    import UIKit
#endif

@main
struct LocalMirrorPhoneApp: App {
    @StateObject private var model = PhoneModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            PhoneRootView(model: model, client: model.client)
                .onOpenURL { model.propose($0) }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active: model.resume()
            case .background: model.pause()
            default: break
            }
        }
    }
}

@MainActor
final class PhoneModel: ObservableObject {
    @Published private(set) var pairing: Pairing?
    /// A scanned code waiting for the person to confirm it.
    @Published var proposed: Pairing?
    @Published var problem: String?
    let client: LinkClient

    private let store: PairingStore

    init(store: PairingStore = .standard) {
        self.store = store
        pairing = store.load()
        client = LinkClient(deviceName: Self.deviceName)
    }

    func resume() {
        keepScreenOn(pairing != nil)
        if let pairing { client.start(with: pairing) }
    }

    /// iOS freezes the app's connections in the background, so end them properly instead.
    func pause() {
        client.stop()
    }

    /// Any app or web page can open a pairing link, so one never takes effect without a confirmation.
    func propose(_ url: URL) {
        proposed = Pairing(url: url)
        if proposed == nil { problem = "That isn’t a pairing code from LocalMirror on a Mac." }
    }

    func accept(_ pairing: Pairing) {
        do {
            try store.save(pairing)
        } catch {
            problem = "Couldn’t save the pairing, so you’ll have to scan again next time."
        }
        self.pairing = pairing
        resume()
    }

    func forget() {
        store.clear()
        pairing = nil
        client.stop()
        keepScreenOn(false)
    }

    private static var deviceName: String {
        #if os(iOS)
            UIDevice.current.name
        #else
            "iPhone"
        #endif
    }

    private func keepScreenOn(_ on: Bool) {
        #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = on
        #endif
    }
}

private struct PhoneRootView: View {
    @ObservedObject var model: PhoneModel
    @ObservedObject var client: LinkClient

    var body: some View {
        PhoneLinkView(
            isPaired: model.pairing != nil, status: client.status, lastCloseReason: client.lastCloseReason,
            paste: model.propose, forget: model.forget
        )
        .alert("Pair with this Mac?", isPresented: isPresent($model.proposed), presenting: model.proposed) {
            pairing in
            Button("Pair") { model.accept(pairing) }
            Button("Cancel", role: .cancel) {}
        } message: { pairing in
            Text("Check that your Mac shows the code \(pairing.displayCode).")
        }
        .alert("LocalMirror", isPresented: isPresent($model.problem), presenting: model.problem) { _ in
            Button("OK") {}
        } message: {
            Text($0)
        }
    }

    private func isPresent<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}
