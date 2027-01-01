import SwiftUI

/// The main window: the iPhone's screen, or what to do to see it.
struct MirrorView: View {
    @ObservedObject var mirror: PhoneMirror

    var body: some View {
        ZStack {
            if case .mirroring(let phone) = mirror.status {
                FrameView(layer: mirror.display.layer, videoSize: mirror.videoSize)
                    .accessibilityLabel("Screen of \(phone)")
            } else {
                MirrorMessage(status: mirror.status)
                    .padding(24)
            }
        }
        .frame(minWidth: 240, maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
        .navigationTitle(title)
        .onAppear { mirror.start() }
    }

    private var title: String {
        if case .mirroring(let phone) = mirror.status { return phone }
        return "LocalMirror"
    }
}

struct MirrorMessage: View {
    let status: MirrorStatus

    var body: some View {
        switch status {
        case .waitingForPhone, .mirroring:
            LinkMessageView(
                symbol: "rectangle.on.rectangle", tint: .accentColor, title: "Ready for your iPhone",
                detail:
                    "On the iPhone, open Control Center, tap Screen Mirroring and choose \(PhoneMirror.name). "
                    + "Wi-Fi must be on for both devices.")
        case .needsCode(let code):
            VStack(spacing: 16) {
                LinkMessageView(
                    symbol: "lock.iphone", tint: .accentColor, title: "Enter this code on your iPhone",
                    detail: "It only asks the first time.")
                Text(code)
                    .font(.system(size: 48, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .kerning(8)
                    .accessibilityLabel(code.map(String.init).joined(separator: " "))
            }
        case .starting(let phone):
            VStack(spacing: 16) {
                LinkMessageView(
                    symbol: "iphone", tint: .accentColor, title: "Starting \(phone)",
                    detail: "If nothing appears, unlock the iPhone.")
                ProgressView().controlSize(.small)
            }
        case .screenOff(let phone):
            LinkMessageView(
                symbol: "moon", tint: .secondary, title: "\(phone) is asleep",
                detail: "Its screen shows here again when you wake it.")
        case .failed(let reason):
            LinkMessageView(
                symbol: "exclamationmark.triangle", tint: .orange, title: "Can’t receive your iPhone",
                detail: "\(reason) Quit LocalMirror and open it again.")
        }
    }
}

/// Hosts the video layer and keeps the window in the iPhone's shape.
struct FrameView: NSViewRepresentable {
    let layer: CALayer
    let videoSize: CGSize?

    func makeNSView(context: Context) -> WindowFittingView {
        let view = WindowFittingView()
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: WindowFittingView, context: Context) {
        view.videoSize = videoSize
    }

    static func dismantleNSView(_ view: WindowFittingView, coordinator: ()) {
        view.releaseWindow()
    }
}

final class WindowFittingView: NSView {
    var videoSize: CGSize? {
        didSet { if videoSize != oldValue { fitWindow() } }
    }
    private var hasFitted = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        fitWindow()
    }

    private func fitWindow() {
        guard let window, let videoSize, let screen = window.screen ?? .main else { return }
        let content = window.contentLayoutRect.size
        let frame = MirrorLayout.windowFrame(
            for: videoSize, replacing: window.frame, titleBar: window.frame.height - content.height,
            // Turning the iPhone keeps the size the person chose. The first picture picks one.
            longSide: hasFitted ? max(content.width, content.height) : nil, in: screen.visibleFrame)
        window.contentAspectRatio = videoSize
        window.setFrame(frame, display: true, animate: hasFitted)
        hasFitted = true
    }

    /// Lets the window take any shape again once there is no picture.
    func releaseWindow() {
        window?.contentResizeIncrements = NSSize(width: 1, height: 1)
    }
}

enum MirrorLayout {
    private static let firstLongSide: CGFloat = 0.85

    /// A window frame that has the picture's shape, stays centred where it was and fits the screen.
    static func windowFrame(
        for video: CGSize, replacing old: CGRect, titleBar: CGFloat, longSide: CGFloat?, in visible: CGRect
    ) -> CGRect {
        let room = CGSize(width: visible.width, height: visible.height - titleBar)
        let target = longSide ?? room.height * firstLongSide
        let scale = min(
            target / max(video.width, video.height), room.width / video.width, room.height / video.height)
        let size = CGSize(
            width: (video.width * scale).rounded(), height: (video.height * scale).rounded() + titleBar)
        let x = min(max(old.midX - size.width / 2, visible.minX), visible.maxX - size.width)
        let y = min(max(old.midY - size.height / 2, visible.minY), visible.maxY - size.height)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}
