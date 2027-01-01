import Foundation

// Stands in for the iPhone app, using the same LinkClient. Prints each status change.
// Usage: fake-phone [pairing-url]   (defaults to the pairing saved by the Mac app on this Mac)

setvbuf(stdout, nil, _IOLBF, 0)

let saved = CommandLine.arguments.dropFirst().first.flatMap(URL.init(string:)).flatMap(Pairing.init(url:))
guard let pairing = saved ?? PairingStore.standard.load() else {
    print("No pairing. Open the Mac app first, or pass a pairing link.")
    exit(1)
}

MainActor.assumeIsolated {
    let client = LinkClient(deviceName: "Fake iPhone")
    let subscription = client.$status.sink { status in
        switch status {
        case .connected(let peer):
            let latency = peer.latency.map { String(format: "%.1f ms", $0 * 1000) } ?? "-"
            print("connected to \(peer.name) | \(peer.route.rawValue) | \(latency)")
        default:
            print("\(status)")
        }
    }
    client.start(with: pairing)
    withExtendedLifetime((client, subscription)) { RunLoop.main.run() }
}
