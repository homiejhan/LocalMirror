import AVFoundation
import Network
import SwiftUI
import VideoToolbox

// Checks the mirror window, and the AirPlay receiver with made-up video, sound and a pretend iPhone.

setvbuf(stdout, nil, _IOLBF, 0)

var failures = 0

@MainActor func check(_ passed: Bool, _ what: String) {
    print("\(passed ? "ok  " : "FAIL") \(what)")
    if !passed { failures += 1 }
}

@MainActor func run(for seconds: TimeInterval) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

func makeFrame(_ width: Int, _ height: Int) -> CMSampleBuffer {
    var pixels: CVPixelBuffer?
    let options = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, options, &pixels)
    let format = try! CMVideoFormatDescription(imageBuffer: pixels!)
    let timing = CMSampleTimingInfo(
        duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
        decodeTimeStamp: .invalid)
    return try! CMSampleBuffer(imageBuffer: pixels!, formatDescription: format, sampleTiming: timing)
}

/// Collects what the display reports, from its own queue.
final class SizeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var sizes: [CGSize] = []
    func add(_ size: CGSize) { lock.withLock { sizes.append(size) } }
    var all: [CGSize] { lock.withLock { sizes } }
}

let upright = CGSize(width: 1206, height: 2622)
let sideways = CGSize(width: 2622, height: 1206)

@MainActor func testFrames() {
    let display = FrameDisplay()
    let log = SizeLog()
    display.onSizeChange = { log.add($0) }
    func show(_ size: CGSize) {
        display.queue.sync { display.show(makeFrame(Int(size.width), Int(size.height))) }
    }
    show(upright)
    show(upright)
    check(log.all == [upright], "reports the picture size once, not on every frame")
    show(sideways)
    check(log.all == [upright, sideways], "reports the new size when the iPhone turns")
    display.clear()
    show(sideways)
    check(log.all.count == 3, "reports the size again for the next iPhone")
}

/// Compresses frames the way an iPhone does, in the form the AirPlay library passes them on.
func compress(_ size: CGSize, _ codec: VideoDecoder.Codec, frames: Int) -> [Data] {
    var session: VTCompressionSession?
    VTCompressionSessionCreate(
        allocator: nil, width: Int32(size.width), height: Int32(size.height),
        codecType: codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
        encoderSpecification: nil,
        imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
        compressionSessionOut: &session)
    guard let session else { return [] }
    VTSessionSetProperty(
        session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
    let results = FrameLog()
    for index in 0..<frames {
        VTCompressionSessionEncodeFrame(
            session, imageBuffer: makeFrame(Int(size.width), Int(size.height)).imageBuffer!,
            presentationTimeStamp: CMTime(value: CMTimeValue(index), timescale: 60), duration: .invalid,
            frameProperties: nil, infoFlagsOut: nil
        ) { _, _, sample in
            if let sample { results.add(streamForm(of: sample, codec, withFormat: index == 0)) }
        }
    }
    VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
    return results.all
}

func streamForm(of sample: CMSampleBuffer, _ codec: VideoDecoder.Codec, withFormat: Bool) -> Data {
    let startCode = Data([0, 0, 0, 1])
    var stream = Data()
    if withFormat, let format = sample.formatDescription {
        for index in 0..<(codec == .hevc ? 3 : 2) {
            var unit: UnsafePointer<UInt8>?
            var size = 0
            if codec == .hevc {
                CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: &unit,
                    parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
            } else {
                CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: &unit,
                    parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
            }
            if let unit { stream += startCode + Data(bytes: unit, count: size) }
        }
    }
    var rest = (try? sample.dataBuffer?.dataBytes()) ?? Data()
    while rest.count > 4 {
        let size = rest.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        stream += startCode + rest.dropFirst(4).prefix(size)
        rest = Data(rest.dropFirst(4 + size))
    }
    return stream
}

final class FrameLog: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [Data] = []
    func add(_ frame: Data) { lock.withLock { frames.append(frame) } }
    var all: [Data] { lock.withLock { frames } }
}

@MainActor func testVideo() {
    for codec in [VideoDecoder.Codec.h264, .hevc] {
        let log = SizeLog()
        let decoder = VideoDecoder { frame in
            if let image = frame.imageBuffer {
                log.add(CGSize(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image)))
            }
        }
        let tall = compress(upright, codec, frames: 5)
        let wide = compress(sideways, codec, frames: 5)
        decoder.decode(tall[1], codec: codec)
        check(log.all.isEmpty, "\(codec): waits for the picture's format before decoding")
        for frame in tall { decoder.decode(frame, codec: codec) }
        check(
            log.all == Array(repeating: upright, count: 5), "\(codec): decodes every upright frame, full size"
        )
        for frame in wide { decoder.decode(frame, codec: codec) }
        check(
            log.all.suffix(5) == Array(repeating: sideways, count: 5) && log.all.count == 10,
            "\(codec): follows the iPhone when it turns")
        for junk in [
            Data(), Data([0, 0, 0, 1]), Data([1, 2, 3]), Data([0, 0, 0, 1, 0x67, 0xFF]), wide[1].prefix(40),
        ] {
            decoder.decode(junk, codec: codec)
        }
        let before = log.all.count
        for frame in tall { decoder.decode(frame, codec: codec) }
        check(log.all.count >= before + 5, "\(codec): recovers after damaged data")
    }
}

@MainActor func testSound() {
    // An iPhone's sound format, made here with Apple's own encoder.
    var description = AudioStreamBasicDescription()
    description.mSampleRate = 44_100
    description.mChannelsPerFrame = 2
    description.mFormatID = kAudioFormatMPEG4AAC_ELD
    description.mFramesPerPacket = 480
    guard let phoneFormat = AVAudioFormat(streamDescription: &description),
        let encoder = AVAudioConverter(from: SoundDecoder.output, to: phoneFormat),
        let decoder = SoundDecoder(.aacELD)
    else { return check(false, "sound can be set up") }
    var phase = 0.0
    var loudest: Float = 0
    var decoded = 0
    for _ in 0..<40 {
        let packet = AVAudioCompressedBuffer(
            format: phoneFormat, packetCapacity: 1, maximumPacketSize: encoder.maximumOutputPacketSize)
        encoder.convert(to: packet, error: nil) { frames, status in
            let tone = AVAudioPCMBuffer(pcmFormat: SoundDecoder.output, frameCapacity: frames)!
            tone.frameLength = frames
            for frame in 0..<Int(frames) {
                phase += 2 * .pi * 440 / 44_100
                for channel in 0..<2 { tone.floatChannelData![channel][frame] = Float(sin(phase)) * 0.5 }
            }
            status.pointee = .haveData
            return tone
        }
        guard packet.packetCount == 1 else { continue }
        let data = Data(bytes: packet.data, count: Int(packet.byteLength))
        guard let sound = decoder.decode(data) else { continue }
        decoded += Int(sound.frameLength)
        for frame in 0..<Int(sound.frameLength) { loudest = max(loudest, sound.floatChannelData![0][frame]) }
    }
    check(decoded >= 30 * 480, "decodes an iPhone's sound (\(decoded) frames)")
    check(abs(loudest - 0.5) < 0.1, "the sound keeps its loudness (\(loudest))")
    check(decoder.decode(Data()) == nil, "an empty packet makes no sound")
    check(
        SoundDecoder(.alac) != nil && SoundDecoder(.aacLC) != nil, "the other AirPlay formats are supported")
    check(
        SoundPlayer.loudness(0) == 1 && SoundPlayer.loudness(-30) == 0 && SoundPlayer.loudness(-144) == 0
            && abs(SoundPlayer.loudness(-20) - 0.1) < 0.001, "the iPhone's volume buttons map to loudness")
}

@MainActor func testIdentity(in folder: URL) throws {
    let store = AirPlayIdentityStore(folder: folder)
    var identity = try store.load()
    check(try store.load() == identity, "the Mac keeps the same identity between launches")
    check(
        identity.addressBytes.count == 6 && identity.addressBytes[0] & 0x03 == 0x02,
        "the identity is made up, not the Mac's own address (\(identity.deviceID.count) characters)")
    identity.remember("a phone")
    try store.save(identity)
    check(try store.load().knownPhones == ["a phone"], "remembers iPhones that entered the code")
    let key = try store.prepareKeyFile()
    for file in [key, folder.appending(path: "airplay.json").path(percentEncoded: false)] {
        let mode = try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int
        check(mode == 0o600, "only this user can read \((file as NSString).lastPathComponent)")
    }
}

/// Sends one request the way an iPhone does and returns the answer.
func ask(_ port: UInt16, _ request: String, body: Data = Data()) -> Data {
    let connection = NWConnection(host: "::1", port: .init(rawValue: port)!, using: .tcp)
    let answer = FrameLog()
    let done = DispatchSemaphore(value: 0)
    connection.start(queue: .global())
    let head =
        "\(request) RTSP/1.0\r\nCSeq: 1\r\nUser-Agent: AirPlay/900\r\nContent-Length: \(body.count)\r\n\r\n"
    connection.send(content: Data(head.utf8) + body, completion: .idempotent)
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
        if let data { answer.add(data) }
        done.signal()
    }
    _ = done.wait(timeout: .now() + 3)
    connection.cancel()
    return answer.all.first ?? Data()
}

final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [AirPlayReceiver.Event] = []
    func add(_ event: AirPlayReceiver.Event) { lock.withLock { events.append(event) } }
    var all: [AirPlayReceiver.Event] { lock.withLock { events } }
}

@MainActor func testReceiver(in folder: URL) throws {
    let log = EventLog()
    let name = "LocalMirror test \(getpid())"
    let receiver = try AirPlayReceiver(
        name: name, store: AirPlayIdentityStore(folder: folder),
        output: .init(event: { log.add($0) }, video: { _, _ in }, sound: { _, _ in }, volume: { _ in }))
    let port = try receiver.start()

    let found = DispatchSemaphore(value: 0)
    let nearby = NWParameters()
    nearby.includePeerToPeer = true
    let browser = NWBrowser(for: .bonjour(type: "_airplay._tcp", domain: "local."), using: nearby)
    browser.browseResultsChangedHandler = { results, _ in
        for result in results {
            if case .service(name, _, _, _) = result.endpoint { found.signal() }
        }
    }
    browser.start(queue: .global())
    check(found.wait(timeout: .now() + 5) == .success, "nearby devices can find the receiver")
    browser.cancel()

    let info = ask(port, "GET /info")
    let isOK = info.starts(with: Data("RTSP/1.0 200".utf8))
    let start = info.range(of: Data("bplist00".utf8))?.lowerBound
    let details = start.flatMap {
        try? PropertyListSerialization.propertyList(from: Data(info[$0...]), format: nil) as? [String: Any]
    }
    let screen = (details?["displays"] as? [[String: Any]])?.first
    check(isOK && details?["name"] as? String == name, "the receiver introduces itself")
    check(
        screen?["heightPixels"] as? Int == 2868 && screen?["widthPixels"] as? Int == 2868,
        "it asks for the iPhone's full sharpness")

    _ = ask(port, "POST /pair-pin-start")
    run(for: 0.2)
    let codes = log.all.compactMap { event -> String? in
        if case .needsCode(let code) = event { return code }
        return nil
    }
    check(
        codes.count == 1 && codes[0].count == 4 && Int(codes[0]) != nil, "a new iPhone gets a four-digit code"
    )

    // Step one of connecting, with the keys of an iPhone that never entered the code.
    let stranger = Data([1, 0, 0, 0]) + Data((0..<64).map { UInt8($0) })
    let refused = ask(port, "POST /pair-verify", body: stranger)
    let body = refused.range(of: Data("\r\n\r\n".utf8)).map { refused[$0.upperBound...] } ?? Data()
    check(!refused.isEmpty && body.isEmpty, "an iPhone that skipped the code gets no keys")
    check(!log.all.contains { if case .connected = $0 { true } else { false } }, "and it isn't connected")

    receiver.stop()
    check(ask(port, "GET /info").isEmpty, "stopping closes the receiver")
    try receiver.start()
    receiver.stop()
    check(true, "it can start and stop again")
}

@MainActor func testStatus(in folder: URL) {
    let mirror = PhoneMirror(store: AirPlayIdentityStore(folder: folder))
    func show(_ size: CGSize) {
        mirror.display.queue.sync { mirror.display.show(makeFrame(Int(size.width), Int(size.height))) }
        run(for: 0.1)
    }
    mirror.handle(.needsCode("1234"))
    check(mirror.status == .needsCode("1234"), "the window shows the code")
    mirror.handle(.connected(phone: "Phone"))
    check(mirror.status == .starting(phone: "Phone"), "then says it is starting")
    show(upright)
    check(
        mirror.status == .mirroring(phone: "Phone") && mirror.videoSize == upright, "then shows the picture")
    mirror.handle(.connected(phone: "Phone"))
    check(mirror.status == .mirroring(phone: "Phone"), "a second request doesn't hide the picture")
    mirror.handle(.screenOff)
    check(mirror.status == .screenOff(phone: "Phone"), "says when the iPhone's screen is off")
    run(for: 0.1)
    show(upright)
    check(mirror.status == .mirroring(phone: "Phone"), "the picture returns when it wakes")
    mirror.handle(.ended)
    check(mirror.status == .waitingForPhone && mirror.videoSize == nil, "waits again when mirroring stops")
    show(upright)
    check(mirror.status == .waitingForPhone, "a late frame doesn't bring the old picture back")
}

@MainActor func testLayout() {
    let screen = CGRect(x: 0, y: 60, width: 1470, height: 860)
    let old = CGRect(x: 555, y: 200, width: 360, height: 508)
    func frame(_ video: CGSize, longSide: CGFloat? = nil, from old: CGRect = old) -> CGRect {
        MirrorLayout.windowFrame(for: video, replacing: old, titleBar: 28, longSide: longSide, in: screen)
    }
    func hasShape(_ frame: CGRect, of video: CGSize) -> Bool {
        abs(frame.width / (frame.height - 28) - video.width / video.height) < 0.01
    }
    let tall = frame(upright)
    check(
        hasShape(tall, of: upright) && screen.contains(tall), "the window takes the iPhone's shape and fits")
    check(abs(tall.midX - old.midX) <= 1, "the window stays centred where it was")
    let wide = frame(sideways, longSide: tall.height - 28, from: tall)
    check(hasShape(wide, of: sideways) && screen.contains(wide), "the window turns with the iPhone")
    check(abs(wide.width - (tall.height - 28)) <= 1, "turning keeps the picture the same size")
    let corner = frame(sideways, from: CGRect(x: 1400, y: 60, width: 300, height: 300))
    check(screen.contains(corner), "a window in a corner is kept on screen")
    let huge = frame(sideways, longSide: 5000)
    check(screen.contains(huge) && hasShape(huge, of: sideways), "an oversized window is shrunk to fit")
}

@MainActor func testWindow() {
    let display = FrameDisplay()
    let window = NSWindow(
        contentRect: CGRect(x: 300, y: 300, width: 360, height: 480), styleMask: [.titled, .resizable],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    func shape() -> CGFloat {
        window.contentLayoutRect.width / window.contentLayoutRect.height
    }
    func show(_ size: CGSize) {
        window.contentView = NSHostingView(
            rootView: FrameView(layer: display.layer, videoSize: size)
                .frame(minWidth: 240, maxWidth: .infinity, minHeight: 240, maxHeight: .infinity))
        window.orderBack(nil)
        run(for: 0.5)
    }
    show(upright)
    check(abs(shape() - 1206.0 / 2622.0) < 0.01, "a real window becomes iPhone-shaped (\(window.frame.size))")
    show(sideways)
    check(abs(shape() - 2622.0 / 1206.0) < 0.02, "a real window turns sideways (\(window.frame.size))")
    window.close()
}

_ = NSApplication.shared
NSApplication.shared.setActivationPolicy(.accessory)
let folder = URL.temporaryDirectory.appending(path: "LocalMirrorTests-\(getpid())")
testFrames()
testVideo()
testSound()
do {
    try testIdentity(in: folder.appending(path: "identity"))
    try testReceiver(in: folder.appending(path: "receiver"))
} catch {
    check(false, "the receiver works: \(error)")
}
testStatus(in: folder.appending(path: "status"))
testLayout()
testWindow()
try? FileManager.default.removeItem(at: folder)
exit(failures == 0 ? 0 : 1)
