import Foundation
import VideoToolbox

/// Turns the compressed video an iPhone sends over AirPlay into pictures. Use it from one queue.
final class VideoDecoder {
    enum Codec { case h264, hevc }

    private static let startCode: [UInt8] = [0, 0, 0, 1]

    private let show: @Sendable (CMSampleBuffer) -> Void
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?

    init(show: @escaping @Sendable (CMSampleBuffer) -> Void) {
        self.show = show
    }

    deinit { reset() }

    /// Takes one frame: units that each follow a start code, led by the picture's format when it changes.
    func decode(_ frame: Data, codec: Codec) {
        var formatUnits: [Data] = []
        var picture = Data(capacity: frame.count)
        for unit in Self.units(in: frame) {
            guard let first = unit.first else { continue }
            if Self.describesFormat(first, codec) {
                formatUnits.append(unit)
            } else {
                withUnsafeBytes(of: UInt32(unit.count).bigEndian) { picture.append(contentsOf: $0) }
                picture.append(unit)
            }
        }
        if !formatUnits.isEmpty { use(Self.makeFormat(formatUnits, codec)) }
        guard !picture.isEmpty, let format, let sample = Self.makeSample(picture, format) else { return }
        guard let session = session ?? makeSession(for: format) else { return }
        let status = decode(sample, with: session)
        if status == kVTInvalidSessionErr {
            // The Mac can take the decoder away, for example during sleep.
            reset(keepingFormat: true)
            if let fresh = makeSession(for: format) { _ = decode(sample, with: fresh) }
        }
    }

    func reset() { reset(keepingFormat: false) }

    private func reset(keepingFormat: Bool) {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        if !keepingFormat { format = nil }
    }

    // MARK: - Decoding

    private func use(_ new: CMVideoFormatDescription?) {
        guard let new else { return }
        if let session, !VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: new) {
            reset()
        }
        format = new
    }

    private func makeSession(for format: CMVideoFormatDescription) -> VTDecompressionSession? {
        let pictures =
            [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ] as CFDictionary
        var session: VTDecompressionSession?
        VTDecompressionSessionCreate(
            allocator: nil, formatDescription: format, decoderSpecification: nil,
            imageBufferAttributes: pictures, outputCallback: nil, decompressionSessionOut: &session)
        if let session {
            VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        }
        self.session = session
        return session
    }

    /// Finishes before it returns, so pictures stay in order.
    private func decode(_ sample: CMSampleBuffer, with session: VTDecompressionSession) -> OSStatus {
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            [show] status, _, image, _, _ in
            guard status == noErr, let image, let picture = Self.makePicture(image) else { return }
            show(picture)
        }
    }

    // MARK: - Reading the stream

    /// The AirPlay library puts a four-byte start code in front of every unit, and no unit can contain one.
    static func units(in frame: Data) -> [Data] {
        var starts: [Data.Index] = []
        var searchFrom = frame.startIndex
        while let code = frame.range(of: Data(startCode), in: searchFrom..<frame.endIndex) {
            starts.append(code.lowerBound)
            searchFrom = code.upperBound
        }
        return starts.enumerated().map { position, start in
            let end = position + 1 < starts.count ? starts[position + 1] : frame.endIndex
            return frame[(start + startCode.count)..<end]
        }
    }

    private static func describesFormat(_ firstByte: UInt8, _ codec: Codec) -> Bool {
        switch codec {
        case .h264: (7...8).contains(firstByte & 0x1F)
        case .hevc: (32...34).contains((firstByte >> 1) & 0x3F)
        }
    }

    private static func makeFormat(_ units: [Data], _ codec: Codec) -> CMVideoFormatDescription? {
        let sizes = units.map(\.count)
        let joined = [UInt8](units.joined())
        return joined.withUnsafeBufferPointer { bytes -> CMVideoFormatDescription? in
            guard let base = bytes.baseAddress else { return nil }
            var offset = 0
            let pointers = sizes.map { size -> UnsafePointer<UInt8> in
                defer { offset += size }
                return base + offset
            }
            let lengthBytes = Int32(MemoryLayout<UInt32>.size)
            var format: CMVideoFormatDescription?
            switch codec {
            case .h264:
                CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: units.count, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: lengthBytes, formatDescriptionOut: &format)
            case .hevc:
                CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: nil, parameterSetCount: units.count, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: lengthBytes, extensions: nil,
                    formatDescriptionOut: &format)
            }
            return format
        }
    }

    private static func makeSample(_ picture: Data, _ format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: picture.count, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: picture.count,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block else { return nil }
        let copied = picture.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(
                with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: picture.count
            )
        }
        guard copied == noErr else { return nil }
        var size = picture.count
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
            sampleSizeArray: &size, sampleBufferOut: &sample)
        return sample
    }

    private static func makePicture(_ image: CVImageBuffer) -> CMSampleBuffer? {
        guard let format = try? CMVideoFormatDescription(imageBuffer: image) else { return nil }
        let now = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)
        return try? CMSampleBuffer(imageBuffer: image, formatDescription: format, sampleTiming: now)
    }
}
