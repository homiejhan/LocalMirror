import Foundation
import Network

/// The device at the other end of a working connection.
struct LinkPeer: Equatable, Sendable {
    var name: String
    var route: LinkRoute
    /// Round-trip time of the latest heartbeat, in seconds.
    var latency: TimeInterval?
}

/// What either app shows about its connection.
enum LinkStatus: Equatable, Sendable {
    case stopped
    case searching
    case connecting
    case connected(LinkPeer)
    case needsLocalNetworkPermission
    case failed(String)
}

struct LinkTiming: Sendable {
    var heartbeat: TimeInterval = 1
    /// Direct Wi-Fi can pause for a moment, so one missed heartbeat isn't a disconnect.
    var silenceLimit: TimeInterval = 5
    var connectLimit: TimeInterval = 10
    var retryDelay: TimeInterval = 1
}

/// One connection between the two devices, from handshake to close. Used by both sides.
@MainActor
final class LinkSession {
    enum CloseReason: Equatable {
        case peerLeft
        case peerWentSilent
        /// The other device was found but no encrypted connection came up in time. A wrong key ends
        /// here too: the system tells only the accepting side that the key was wrong.
        case neverConnected
        case versionMismatch
        case invalidData
        case closedHere
        case network(String)
    }

    var onPeerUpdate: ((LinkPeer) -> Void)?
    var onClose: ((CloseReason) -> Void)?

    private let connection: NWConnection
    private let localName: String
    private let timing: LinkTiming
    private var decoder = LinkMessageDecoder()
    private var peer: LinkPeer?
    private var isReady = false
    private var isClosed = false
    private var lastHeard = LinkSession.clock()
    private var heartbeat: DispatchSourceTimer?

    init(connection: NWConnection, localName: String, timing: LinkTiming) {
        self.connection = connection
        self.localName = localName
        self.timing = timing
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.connectionChanged(to: state) }
        }
        connection.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated { self?.updatePeer { $0.route = LinkRoute(path: path) } }
        }
        lastHeard = Self.clock()
        connection.start(queue: .main)
        startHeartbeat()
    }

    func close(_ reason: CloseReason = .closedHere) {
        guard !isClosed else { return }
        isClosed = true
        heartbeat?.cancel()
        connection.stateUpdateHandler = nil
        connection.pathUpdateHandler = nil
        connection.cancel()
        onClose?(reason)
    }

    // MARK: - Connection events

    private func connectionChanged(to state: NWConnection.State) {
        switch state {
        case .ready:
            isReady = true
            send(.hello(protocolVersion: LinkMessage.protocolVersion, deviceName: localName))
            receive()
        case .failed(let error):
            close(.network("\(error)"))
        case .cancelled:
            close()
        default:
            // `.waiting` can clear up by itself. The connect limit bounds how long that may take.
            break
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) {
            [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                self?.received(data, isComplete: isComplete, error: error)
            }
        }
    }

    private func received(_ data: Data?, isComplete: Bool, error: NWError?) {
        guard !isClosed else { return }
        if let data {
            lastHeard = Self.clock()
            decoder.append(data)
            do {
                while !isClosed, let message = try decoder.next() { handle(message) }
            } catch {
                close(.invalidData)
            }
        }
        if let error {
            close(.network("\(error)"))
        } else if isComplete {
            close(.peerLeft)
        } else if !isClosed {
            receive()
        }
    }

    private func handle(_ message: LinkMessage) {
        switch message {
        case .hello(let version, let name):
            guard version == LinkMessage.protocolVersion else { return close(.versionMismatch) }
            let newPeer = LinkPeer(name: name, route: LinkRoute(path: connection.currentPath))
            peer = newPeer
            onPeerUpdate?(newPeer)
            send(.ping(Self.clock()))
        case .ping(let clock):
            send(.pong(clock))
        case .pong(let sentAt):
            let now = Self.clock()
            guard now >= sentAt else { return }
            updatePeer { $0.latency = TimeInterval(now - sentAt) / 1_000_000_000 }
        }
    }

    private func updatePeer(_ change: (inout LinkPeer) -> Void) {
        guard var updated = peer else { return }
        change(&updated)
        guard updated != peer else { return }
        peer = updated
        onPeerUpdate?(updated)
    }

    private func send(_ message: LinkMessage) {
        // A failed send also surfaces as a state change, which closes the session.
        connection.send(content: message.encoded, completion: .idempotent)
    }

    // MARK: - Heartbeat

    /// A device that is switched off or carried away doesn't say goodbye, so silence has to count.
    private func startHeartbeat() {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + timing.heartbeat, repeating: timing.heartbeat)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.beat() }
        }
        timer.resume()
        heartbeat = timer
    }

    private func beat() {
        let silence = TimeInterval(Self.clock() - lastHeard) / 1_000_000_000
        if peer == nil {
            if silence > timing.connectLimit { close(.neverConnected) }
        } else if silence > timing.silenceLimit {
            close(.peerWentSilent)
        } else if isReady {
            send(.ping(Self.clock()))
        }
    }

    private static func clock() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
}
