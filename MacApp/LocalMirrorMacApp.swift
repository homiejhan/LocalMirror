import SwiftUI

@main
struct LocalMirrorMacApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var mirror = PhoneMirror()
    private let willQuit = NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)

    var body: some Scene {
        Window("LocalMirror", id: "mirror") {
            MirrorView(mirror: mirror)
                .onReceive(willQuit) { _ in mirror.stop() }
        }
        .defaultSize(width: 360, height: 480)

        // Listed in the Window menu. It needs the LocalMirror app on the iPhone.
        Window("Wireless Pairing", id: "wireless") {
            WirelessView()
        }
        .windowResizability(.contentSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Otherwise the iPhone would keep mirroring with no window to show for it.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
