@preconcurrency import AVFoundation

/// Draws video frames as they arrive and reports the size of the picture.
///
/// It doesn't care where frames come from.
final class FrameDisplay: @unchecked Sendable {
    /// Called on `queue` for the first frame and whenever the size changes. Set it before any frame.
    var onSizeChange: (@Sendable (CGSize) -> Void)?

    let layer = AVSampleBufferDisplayLayer()
    /// Everything about frames happens here, in order.
    let queue = DispatchQueue(label: "LocalMirror.frames", qos: .userInteractive)

    private let renderer: AVSampleBufferVideoRenderer
    private var size: CGSize?

    init() {
        layer.videoGravity = .resizeAspect
        renderer = layer.sampleBufferRenderer
    }

    /// Call on `queue`.
    func show(_ frame: CMSampleBuffer) {
        guard let format = frame.formatDescription, frame.imageBuffer != nil else { return }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        let newSize = CGSize(width: Int(dimensions.width), height: Int(dimensions.height))
        if newSize != size {
            size = newSize
            onSizeChange?(newSize)
        }
        if renderer.status == .failed { renderer.flush() }
        // Live video has no schedule to keep: draw each frame as soon as it is here.
        if !frame.sampleAttachments.isEmpty { frame.sampleAttachments[0][.displayImmediately] = true }
        renderer.enqueue(frame)
    }

    /// Removes the picture, so the next iPhone doesn't start with the last one's screen.
    func clear() {
        queue.async { [self] in
            size = nil
            renderer.flush(removingDisplayedImage: true, completionHandler: nil)
        }
    }
}
