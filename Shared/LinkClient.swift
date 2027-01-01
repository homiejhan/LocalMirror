import Foundation
import Network

/// The iPhone's side: looks for the paired Mac, connects, and reconnects whenever the link drops.
@MainActor
final class LinkClient: ObservableObject {
    @Published private(set) var status: LinkStatus = .stopped
    /// Why the last connection ended, for explaining a link that won't come up.
    @Published private(set) var lastCloseReason: LinkSession.CloseReason?

    private let deviceName: String
    private let timing: LinkTiming
    private var pairing: Pairing?
    private var browser: NWBrowser?
    private var session: LinkSession?
    private var retry: Task<Void, Never>?

    init(deviceName: String, timing: LinkTiming = LinkTiming()) {
        self.deviceName = deviceName
        self.timing = timing
    }

    func start(with newPairing: Pairing) {
        if pairing == newPairing, status != .stopped { return }
        stop()
        pairing = newPairing
        search()
    }

    func stop() {
        retry?.cancel()
        stopBrowsing()
        let ending = session
        session = nil
        pairing = nil
        ending?.close()
        lastCloseReason = nil
        status = .stopped
    }

    // MARK: - Finding the Mac

    private func search() {
        guard pairing != nil else { return }
        status = .searching
        let browser = NWBrowser(
            for: .bonjour(type: LinkTransport.serviceType, domain: nil),
            using: LinkTransport.browsingParameters())
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            MainActor.assumeIsolated {
                guard let self, let browser, browser === self.browser else { return }
                self.browserChanged(to: state)
            }
        }
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            MainActor.assumeIsolated {
                guard let self, let browser, browser === self.browser else { return }
                self.found(results.map(\.endpoint))
            }
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    private func browserChanged(to state: NWBrowser.State) {
        switch state {
        case .ready:
            status = .searching
        case .waiting(let error):
            status = error.isLocalNetworkDenied ? .needsLocalNetworkPermission : .searching
        case .failed(let error):
            stopBrowsing()
            status = error.isLocalNetworkDenied ? .needsLocalNetworkPermission : .failed("\(error)")
            searchAgainSoon()
        default:
            break
        }
    }

    private func found(_ endpoints: [NWEndpoint]) {
        guard let pairing else { return }
        let match = endpoints.first {
            if case .service(let name, _, _, _) = $0 { return name == pairing.id }
            return false
        }
        guard let match else { return }
        // Searching keeps the radio busy, which would slow the connection itself.
        stopBrowsing()
        connect(to: match, using: pairing)
    }

    private func stopBrowsing() {
        browser?.cancel()
        browser = nil
    }

    private func searchAgainSoon() {
        retry?.cancel()
        retry = Task { [weak self, delay = timing.retryDelay] in
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { self?.search() }
        }
    }

    // MARK: - Connecting

    private func connect(to endpoint: NWEndpoint, using pairing: Pairing) {
        status = .connecting
        let connection = NWConnection(to: endpoint, using: LinkTransport.parameters(for: pairing))
        let session = LinkSession(connection: connection, localName: deviceName, timing: timing)
        session.onPeerUpdate = { [weak self] peer in
            self?.lastCloseReason = nil
            self?.status = .connected(peer)
        }
        session.onClose = { [weak self, unowned session] reason in
            guard let self, session === self.session else { return }
            self.session = nil
            self.lastCloseReason = reason
            self.status = .searching
            self.searchAgainSoon()
        }
        self.session = session
        session.start()
    }
}
