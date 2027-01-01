import AppKit
import os

enum MirrorStatus: Equatable {
    case waitingForPhone
    case needsCode(String)
    /// The iPhone is connected, but no picture has arrived yet.
    case starting(phone: String)
    case mirroring(phone: String)
    case screenOff(phone: String)
    case failed(String)
}

/// Shows the screen of an iPhone that mirrors to this Mac, with its sound.
///
/// The Mac acts as an AirPlay screen, so the iPhone needs no app and shows its own clock and battery as
/// always. The cable can't do that: over a cable, macOS makes the iPhone show 9:41 and a full battery.
@MainActor
final class PhoneMirror: ObservableObject {
    static let name = "LocalMirror"

    @Published private(set) var status: MirrorStatus = .waitingForPhone
    /// Changes when the iPhone is turned on its side.
    @Published private(set) var videoSize: CGSize?

    let display = FrameDisplay()

    private static let codeLifetime: Duration = .seconds(90)

    /// Leaves out codes and names, which are private.
    private let log = Logger(subsystem: "com.homiejhan.LocalMirror.mac", category: "Mirror")
    private let store: AirPlayIdentityStore
    private let sound = SoundPlayer()
    private var receiver: AirPlayReceiver?
    private var phone: String?
    /// Keeps the Mac's display on, since nobody touches the Mac while watching the iPhone.
    private var staysAwake: NSObjectProtocol?

    init(store: AirPlayIdentityStore = .standard) {
        self.store = store
        display.onSizeChange = { [weak self] size in
            self?.onMain { $0.pictureChanged(to: size) }
        }
    }

    func start() {
        guard receiver == nil else { return }
        do {
            let receiver = try AirPlayReceiver(name: Self.name, store: store, output: makeOutput())
            try receiver.start()
            self.receiver = receiver
            status = .waitingForPhone
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    /// Ends mirroring properly, so the iPhone notices at once.
    func stop() {
        receiver?.stop()
        receiver = nil
        ended()
    }

    private func makeOutput() -> AirPlayReceiver.Output {
        let display = display
        let sound = sound
        // Only used on the display's queue.
        nonisolated(unsafe) let decoder = VideoDecoder { display.show($0) }
        return AirPlayReceiver.Output(
            event: { [weak self] event in self?.onMain { $0.handle(event) } },
            video: { frame, codec in display.queue.async { decoder.decode(frame, codec: codec) } },
            sound: { packet, format in sound.play(packet, format: format) },
            volume: { sound.setVolume($0) })
    }

    /// The receiver and the display call from threads of their own. This keeps the calls in order.
    nonisolated private func onMain(_ action: @escaping @MainActor @Sendable (PhoneMirror) -> Void) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
    }

    // MARK: - What the iPhone does

    func handle(_ event: AirPlayReceiver.Event) {
        switch event {
        case .needsCode(let code):
            log.notice("Showing a code")
            status = .needsCode(code)
            forget(code)
        case .connected(let phone):
            log.notice("An iPhone connected")
            self.phone = phone
            // Reconnecting for sound or a new size shouldn't hide the picture.
            if videoSize == nil { status = .starting(phone: phone) }
        case .screenOff:
            log.notice("The iPhone's screen went off")
            guard let phone else { return }
            clearPicture()
            status = .screenOff(phone: phone)
        case .ended:
            log.notice("Mirroring ended")
            ended()
        }
    }

    /// The iPhone doesn't say when someone cancels, so an old code goes away by itself.
    private func forget(_ code: String) {
        Task { [weak self] in
            try? await Task.sleep(for: Self.codeLifetime)
            if let self, status == .needsCode(code) { status = .waitingForPhone }
        }
    }

    private func pictureChanged(to size: CGSize) {
        // A last frame can still arrive just after mirroring ends.
        guard let phone else { return }
        log.notice("Picture is \(Int(size.width)) by \(Int(size.height))")
        videoSize = size
        status = .mirroring(phone: phone)
        if staysAwake == nil {
            staysAwake = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Showing an iPhone's screen")
        }
    }

    private func ended() {
        phone = nil
        clearPicture()
        sound.stop()
        if case .failed = status { return }
        status = .waitingForPhone
    }

    private func clearPicture() {
        videoSize = nil
        display.clear()
        if let staysAwake { ProcessInfo.processInfo.endActivity(staysAwake) }
        staysAwake = nil
    }
}
