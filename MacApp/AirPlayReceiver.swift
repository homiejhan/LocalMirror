@preconcurrency import CAirPlay
import Foundation
import os

/// Offers this Mac as an AirPlay screen, and hands over what an iPhone sends to it.
///
/// It only receives. The iPhone decides when mirroring starts and stops, and nothing here can control it.
/// The connection goes from device to device over Wi-Fi, through a shared network or directly.
final class AirPlayReceiver: @unchecked Sendable {
    enum Event: Sendable, Equatable {
        /// The iPhone is asking for this code.
        case needsCode(String)
        case connected(phone: String)
        /// The iPhone's screen went dark, so it stopped sending pictures.
        case screenOff
        case ended
    }

    /// All of these are called on the receiver's own threads, in order for each kind.
    struct Output: Sendable {
        let event: @Sendable (Event) -> Void
        let video: @Sendable (Data, VideoDecoder.Codec) -> Void
        let sound: @Sendable (Data, UInt8) -> Void
        let volume: @Sendable (Float) -> Void
    }

    enum StartError: LocalizedError {
        case noReceiver, noPort
        case notAnnounced(code: Int32)
        var errorDescription: String? {
            switch self {
            case .noReceiver: "The AirPlay receiver didn’t start."
            case .noPort: "No network port was free."
            case .notAnnounced(let code):
                "macOS didn’t announce LocalMirror to nearby devices (error \(code))."
            }
        }
    }

    /// The longest side of the largest iPhone screen, so any iPhone can send all its pixels either way up.
    private static let longestScreenSide: Int32 = 2868
    private static let framesPerSecond: Int32 = 60
    /// An iPhone checks in every two seconds. After this long without one, the connection is gone.
    private static let longestSilence: TimeInterval = 15

    private let name: String
    private let store: AirPlayIdentityStore
    private let output: Output
    private let log = Logger(subsystem: "com.homiejhan.LocalMirror.mac", category: "AirPlay")

    /// Starting, stopping and restarting happen here, never on the library's threads: it waits for those.
    private let queue = DispatchQueue(label: "LocalMirror.airplay")
    private var server: OpaquePointer?
    private var announcement: UnsafeMutablePointer<dnssd_t>?
    private var announcementReplies: [DispatchSourceRead] = []
    private var watchdog: DispatchSourceTimer?

    private struct State {
        var identity: AirPlayIdentity
        var isMirroring = false
        var lastSign = Date.now
    }
    private let state: OSAllocatedUnfairLock<State>

    init(name: String, store: AirPlayIdentityStore = .standard, output: Output) throws {
        self.name = name
        self.store = store
        self.output = output
        state = .init(initialState: State(identity: try store.load()))
    }

    // MARK: - Starting and stopping

    /// Returns the port it listens on.
    @discardableResult
    func start() throws -> UInt16 {
        try queue.sync {
            do {
                return try startServer()
            } catch {
                log.error("The receiver didn't start: \(error.localizedDescription, privacy: .public)")
                stopServer()
                throw error
            }
        }
    }

    func stop() { queue.sync { stopServer() } }

    private func startServer() throws -> UInt16 {
        let identity = state.withLock(\.identity)
        var callbacks = makeCallbacks()
        guard let server = raop_init(&callbacks) else { throw StartError.noReceiver }
        self.server = server
        raop_set_log_callback(server, { me, level, message in receiver(me)?.note(level, message) }, context)
        raop_set_log_level(server, LOGGER_INFO)
        let allowsOnePhone: Int32 = 0
        guard raop_init2(server, allowsOnePhone, identity.deviceID, try store.prepareKeyFile()) == 0 else {
            throw StartError.noReceiver
        }
        for (setting, value) in [
            ("width", Self.longestScreenSide), ("height", Self.longestScreenSide),
            ("refreshRate", Self.framesPerSecond), ("maxFPS", Self.framesPerSecond),
            // Zero means a new random code each time.
            ("pin", 0),
        ] {
            raop_set_plist(server, setting, value)
        }

        let announcement = try makeAnnouncement(identity)
        raop_set_dnssd(server, announcement)
        var port: UInt16 = 0
        guard raop_start_httpd(server, &port) > 0, port != 0 else { throw StartError.noPort }
        raop_set_port(server, port)
        for register in [dnssd_register_raop, dnssd_register_airplay] {
            let code = register(announcement, port)
            guard code == 0 else { throw StartError.notAnnounced(code: code) }
        }
        readAnnouncementReplies(announcement)
        startWatchdog()
        return port
    }

    private func stopServer() {
        watchdog?.cancel()
        watchdog = nil
        for replies in announcementReplies { replies.cancel() }
        announcementReplies = []
        if let announcement {
            dnssd_unregister_raop(announcement)
            dnssd_unregister_airplay(announcement)
        }
        if let server { raop_destroy(server) }
        if let announcement { dnssd_destroy(announcement) }
        server = nil
        announcement = nil
    }

    private func makeAnnouncement(_ identity: AirPlayIdentity) throws -> UnsafeMutablePointer<dnssd_t> {
        let asksForCode: UInt8 = 1
        let address = identity.addressBytes
        var error: Int32 = 0
        guard
            let announcement = dnssd_init(
                name, Int32(name.utf8.count), address, Int32(address.count), asksForCode, &error), error == 0
        else { throw StartError.notAnnounced(code: error) }
        self.announcement = announcement
        // Lets an iPhone find the Mac without a shared Wi-Fi network, the way AirDrop does.
        dnssd_set_peer_to_peer(announcement, 1)
        for (feature, isOn) in [
            // Videos an app would hand over as an internet link. Mirroring shows them as pictures instead.
            (0, false), (4, false),
            // Pairing with a code.
            (27, true),
            // Pictures larger than 1080p, as HEVC.
            (42, true),
        ] {
            dnssd_set_airplay_features(announcement, Int32(feature), isOn ? 1 : 0)
        }
        return announcement
    }

    private func readAnnouncementReplies(_ announcement: UnsafeMutablePointer<dnssd_t>) {
        for service in [DNSSD_SERVICE_RAOP, DNSSD_SERVICE_AIRPLAY] {
            let socket = dnssd_get_service_fd(announcement, service)
            guard socket >= 0 else { continue }
            let replies = DispatchSource.makeReadSource(fileDescriptor: socket, queue: queue)
            replies.setEventHandler { [weak self, weak replies] in
                guard let announcement = self?.announcement else { return }
                if dnssd_process_service(announcement, service) != 0 { replies?.cancel() }
            }
            replies.resume()
            announcementReplies.append(replies)
        }
    }

    // MARK: - Losing the iPhone

    private func startWatchdog() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let isLost = state.withLock { state in
                state.isMirroring && Date.now.timeIntervalSince(state.lastSign) > Self.longestSilence
            }
            if isLost { dropConnection() }
        }
        timer.resume()
        watchdog = timer
    }

    /// Ends a dead connection, so the iPhone can connect again.
    private func dropConnection() {
        guard let server else { return }
        raop_stop_httpd(server)
        var port = raop_get_port(server)
        if raop_start_httpd(server, &port) <= 0 { log.error("The receiver didn't restart") }
        raop_set_port(server, port)
        end()
    }

    private func end() {
        state.withLock { $0.isMirroring = false }
        output.event(.ended)
    }

    // MARK: - Calls from the library

    private var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    private func note(_ level: Int32, _ message: UnsafePointer<CChar>?) {
        guard let message else { return }
        let text = String(cString: message)
        // Private, because the library also logs codes and keys.
        if level <= LOGGER_WARNING {
            log.error("\(text, privacy: .private)")
        } else {
            log.info("\(text, privacy: .private)")
        }
    }

    private func phoneAsked(name: String) {
        state.withLock {
            $0.isMirroring = true
            $0.lastSign = .now
        }
        output.event(.connected(phone: name))
    }

    private func remember(_ phoneKey: String) {
        let identity = state.withLock { state in
            state.identity.remember(phoneKey)
            return state.identity
        }
        do { try store.save(identity) } catch { log.error("Couldn't remember the iPhone: \(error)") }
    }

    private func makeCallbacks() -> raop_callbacks_t {
        var calls = raop_callbacks_t()
        calls.cls = context

        calls.display_pin = { me, code in
            guard let code else { return }
            receiver(me)?.output.event(.needsCode(String(cString: code)))
        }
        calls.register_client = { me, _, key, _ in
            guard let key else { return }
            receiver(me)?.remember(String(cString: key))
        }
        calls.check_register = { me, key in
            guard let me = receiver(me), let key else { return false }
            let phoneKey = String(cString: key)
            return me.state.withLock { $0.identity.knownPhones.contains(phoneKey) }
        }
        calls.report_client_request = { me, _, _, name, isAdmitted in
            isAdmitted?.pointee = true
            receiver(me)?.phoneAsked(name: name.map { String(cString: $0) } ?? "iPhone")
        }

        calls.video_process = { me, _, frame in
            guard let me = receiver(me), let frame = frame?.pointee, let bytes = frame.data,
                frame.data_len > 0,
                // The library writes a 1 here when it couldn't decrypt the frame.
                bytes.pointee == 0
            else { return }
            me.output.video(Data(bytes: bytes, count: Int(frame.data_len)), frame.is_h265 ? .hevc : .h264)
        }
        calls.audio_process = { me, _, packet in
            guard let packet = packet?.pointee, let bytes = packet.data, packet.data_len > 0 else { return }
            receiver(me)?.output.sound(Data(bytes: bytes, count: Int(packet.data_len)), packet.ct)
        }
        calls.audio_set_volume = { me, decibels in receiver(me)?.output.volume(decibels) }
        // The volume to start at, in decibels below full.
        calls.audio_set_client_volume = { _ in 0 }

        calls.conn_feedback = { me in receiver(me)?.state.withLock { $0.lastSign = .now } }
        calls.video_pause = { me in receiver(me)?.output.event(.screenOff) }
        calls.video_reset = { me, _ in receiver(me)?.end() }
        calls.conn_reset = { me, _ in
            guard let me = receiver(me) else { return }
            me.queue.async { me.dropConnection() }
        }

        // The library calls these without checking that they exist.
        calls.video_resume = { _ in }
        calls.video_flush = { _ in }
        calls.audio_flush = { _ in }
        calls.conn_init = { _ in }
        calls.conn_destroy = { _ in }
        calls.audio_get_format = { _, _, _, _, _, _ in }
        calls.video_set_codec_and_size = { _, _, _, _, _, _, _, _ in 0 }
        return calls
    }
}

private func receiver(_ context: UnsafeMutableRawPointer?) -> AirPlayReceiver? {
    context.map { Unmanaged<AirPlayReceiver>.fromOpaque($0).takeUnretainedValue() }
}
