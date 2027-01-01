@preconcurrency import AVFoundation

/// Plays the iPhone's sound as it arrives.
final class SoundPlayer: @unchecked Sendable {
    /// The formats AirPlay uses, by its own numbers. A mirrored iPhone sends `aacELD`.
    enum Codec: UInt8 {
        case alac = 2
        case aacLC = 4
        case aacELD = 8
    }

    private static let sampleRate = 44_100.0
    /// Sound waiting to be played. Enough to ride out uneven Wi-Fi, short enough to match the picture.
    private static let headStart = 0.08
    private static let longestWait = 0.3

    private let queue = DispatchQueue(label: "LocalMirror.sound", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var decoder: SoundDecoder?
    private var waitingFrames: AVAudioFramePosition = 0
    private var restarts: NSObjectProtocol?

    init() {
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: SoundDecoder.output)
        // Plugging in headphones stops the engine.
        restarts = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in self?.stop() }
    }

    deinit { restarts.map(NotificationCenter.default.removeObserver) }

    func play(_ packet: Data, format: UInt8) {
        queue.async { [self] in
            guard let codec = Codec(rawValue: format) else { return }
            if decoder?.codec != codec { decoder = SoundDecoder(codec) }
            guard let sound = decoder?.decode(packet), startEngine() else { return }
            if waitingFrames == 0, let silence = SoundDecoder.silence(lasting: Self.headStart) {
                schedule(silence)
            }
            // The two clocks drift apart slowly. Dropping a packet now and then keeps the delay short.
            guard Double(waitingFrames) < Self.longestWait * Self.sampleRate else { return }
            schedule(sound)
        }
    }

    /// Takes AirPlay's volume: decibels from -30 to 0, or -144 for silence.
    func setVolume(_ decibels: Float) {
        queue.async { [self] in node.volume = Self.loudness(decibels) }
    }

    static func loudness(_ decibels: Float) -> Float {
        decibels <= -30 ? 0 : pow(10, min(decibels, 0) / 20)
    }

    func stop() {
        queue.async { [self] in
            node.stop()
            engine.stop()
            decoder = nil
            waitingFrames = 0
        }
    }

    private func startEngine() -> Bool {
        if !engine.isRunning {
            waitingFrames = 0
            guard (try? engine.start()) != nil else { return false }
        }
        if !node.isPlaying { node.play() }
        return true
    }

    private func schedule(_ sound: AVAudioPCMBuffer) {
        let frames = AVAudioFramePosition(sound.frameLength)
        waitingFrames += frames
        node.scheduleBuffer(sound, completionCallbackType: .dataConsumed) { [weak self] _ in
            guard let self else { return }
            queue.async { self.waitingFrames = max(0, self.waitingFrames - frames) }
        }
    }
}

/// Decodes one kind of AirPlay sound, a packet at a time.
final class SoundDecoder {
    static let output = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!

    let codec: SoundPlayer.Codec
    private let input: AVAudioFormat
    private let converter: AVAudioConverter

    init?(_ codec: SoundPlayer.Codec) {
        var description = AudioStreamBasicDescription()
        description.mSampleRate = Self.output.sampleRate
        description.mChannelsPerFrame = Self.output.channelCount
        switch codec {
        case .alac: (description.mFormatID, description.mFramesPerPacket) = (kAudioFormatAppleLossless, 352)
        case .aacLC: (description.mFormatID, description.mFramesPerPacket) = (kAudioFormatMPEG4AAC, 1024)
        case .aacELD: (description.mFormatID, description.mFramesPerPacket) = (kAudioFormatMPEG4AAC_ELD, 480)
        }
        guard let input = AVAudioFormat(streamDescription: &description),
            let converter = AVAudioConverter(from: input, to: Self.output)
        else { return nil }
        // Apple Lossless can't be decoded without its settings. AirPlay always uses these.
        if codec == .alac { converter.magicCookie = Self.alacSettings }
        converter.primeMethod = .none
        self.codec = codec
        self.input = input
        self.converter = converter
    }

    func decode(_ packet: Data) -> AVAudioPCMBuffer? {
        guard !packet.isEmpty,
            let sound = AVAudioPCMBuffer(
                pcmFormat: Self.output, frameCapacity: input.streamDescription.pointee.mFramesPerPacket)
        else { return nil }
        let compressed = AVAudioCompressedBuffer(
            format: input, packetCapacity: 1, maximumPacketSize: packet.count)
        packet.withUnsafeBytes { compressed.data.copyMemory(from: $0.baseAddress!, byteCount: packet.count) }
        compressed.byteLength = UInt32(packet.count)
        compressed.packetCount = 1
        compressed.packetDescriptions?.pointee = AudioStreamPacketDescription(
            mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))

        var isSent = false
        var error: NSError?
        converter.convert(to: sound, error: &error) { _, status in
            status.pointee = isSent ? .noDataNow : .haveData
            defer { isSent = true }
            return isSent ? nil : compressed
        }
        return error == nil && sound.frameLength > 0 ? sound : nil
    }

    static func silence(lasting seconds: Double) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(seconds * output.sampleRate)
        guard let silence = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: frames),
            let channels = silence.floatChannelData
        else { return nil }
        silence.frameLength = frames
        for channel in 0..<Int(output.channelCount) {
            channels[channel].update(repeating: 0, count: Int(frames))
        }
        return silence
    }

    /// 352 frames per packet, 16 bits, two channels, 44.1 kHz.
    private static let alacSettings = Data([
        0x00, 0x00, 0x00, 0x24, 0x61, 0x6C, 0x61, 0x63, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x60,
        0x00, 0x10, 0x28, 0x0A, 0x0E, 0x02, 0x00, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0xAC, 0x44,
    ])
}
