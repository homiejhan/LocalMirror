import Foundation
import Network

/// The Mac's side: advertises itself nearby and accepts the paired iPhone.
@MainActor
final class LinkHost: ObservableObject {
    @Published private(set) var status: LinkStatus = .stopped

    private static let maxPending = 4

    private let deviceName: String
    private let timing: LinkTiming
    private var pairing: Pairing
    private var listener: NWListener?
    private var current: LinkSession?
    /// Connections that haven't completed the handshake yet.
    private var pending: [LinkSession] = []
    private var retry: Task<Void, Never>?

    init(pairing: Pairing, deviceName: String, timing: LinkTiming = LinkTiming()) {
        self.pairing = pairing
        self.deviceName = deviceName
        self.timing = timing
    }

    func start() {
        guard listener == nil else { return }
        do {
            let parameters = LinkTransport.parameters(for: pairing)
            parameters.acceptLocalOnly = true
            let service = NWListener.Service(name: pairing.id, type: LinkTransport.serviceType)
            let listener = try NWListener(service: service, using: parameters)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                MainActor.assumeIsolated {
                    guard let self, let listener, listener === self.listener else { return }
                    self.listenerChanged(to: state)
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            self.listener = listener
            if current == nil { status = .searching }
            listener.start(queue: .main)
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func stop() {
        retry?.cancel()
        stopListening()
        let sessions = pending + [current].compactMap { $0 }
        pending = []
        current = nil
        for session in sessions { session.close() }
        status = .stopped
    }

    /// Switches to a new pairing. The previously paired iPhone can no longer connect.
    func replacePairing(with newPairing: Pairing) {
        stop()
        pairing = newPairing
        start()
    }

    // MARK: - Listening

    private func listenerChanged(to state: NWListener.State) {
        switch state {
        case .ready:
            if current == nil { status = .searching }
        case .waiting(let error):
            if current == nil { status = Self.status(for: error) }
        case .failed(let error):
            stopListening()
            if current == nil { status = Self.status(for: error) }
            retry = Task { [weak self, delay = timing.retryDelay] in
                try? await Task.sleep(for: .seconds(delay))
                if !Task.isCancelled { self?.start() }
            }
        default:
            break
        }
    }

    private func stopListening() {
        listener?.cancel()
        listener = nil
    }

    private static func status(for error: NWError) -> LinkStatus {
        error.isLocalNetworkDenied ? .needsLocalNetworkPermission : .failed("\(error)")
    }

    // MARK: - Sessions

    private func accept(_ connection: NWConnection) {
        guard pending.count < Self.maxPending else { return connection.cancel() }
        let session = LinkSession(connection: connection, localName: deviceName, timing: timing)
        session.onPeerUpdate = { [weak self, unowned session] peer in
            self?.peerUpdated(peer, in: session)
        }
        session.onClose = { [weak self, unowned session] _ in
            self?.sessionClosed(session)
        }
        pending.append(session)
        session.start()
    }

    private func peerUpdated(_ peer: LinkPeer, in session: LinkSession) {
        if session !== current {
            // The iPhone can notice a drop and return before the Mac does. The newest one wins.
            let previous = current
            pending.removeAll { $0 === session }
            current = session
            previous?.close()
        }
        status = .connected(peer)
    }

    private func sessionClosed(_ session: LinkSession) {
        pending.removeAll { $0 === session }
        guard session === current else { return }
        current = nil
        status = .searching
    }
}
