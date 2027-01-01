import Foundation

// Usage: link-tests <group>    Groups are independent, so `make test` runs them side by side.

setvbuf(stdout, nil, _IOLBF, 0)

var failures = 0

@MainActor func check(_ passed: Bool, _ what: String) {
    print("\(passed ? "ok  " : "FAIL") \(what)")
    if !passed { failures += 1 }
}

/// Waits for a condition, checking often, and returns how long it took (nil when it timed out).
@MainActor func wait(upTo limit: TimeInterval, for condition: () -> Bool) async -> TimeInterval? {
    let start = Date()
    while Date().timeIntervalSince(start) < limit {
        if condition() { return Date().timeIntervalSince(start) }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition() ? limit : nil
}

extension LinkStatus {
    var peer: LinkPeer? {
        if case .connected(let peer) = self { return peer }
        return nil
    }
}

// MARK: - Pairing

@MainActor func testPairing() throws {
    let pairing = Pairing.generate()
    check(Pairing(url: pairing.url) == pairing, "a pairing survives the trip through its link")
    check(pairing.key.count == 32, "the key is 256 bits")
    check(Pairing.generate().key != pairing.key, "each pairing gets its own key")

    let link = pairing.url.absoluteString
    let bad = [
        "other scheme": link.replacingOccurrences(of: "localmirror:", with: "https:"),
        "newer format": link.replacingOccurrences(of: "v=1", with: "v=2"),
        "short key": String(link.dropLast(2)),
        "odd-length key": String(link.dropLast(1)),
        "non-hex key": link.dropLast(2) + "zz",
        "short id": link.replacingOccurrences(of: pairing.id, with: "AB"),
        "no parameters": "localmirror://pair",
    ]
    for (name, text) in bad.sorted(by: { $0.key < $1.key }) {
        check(URL(string: text).flatMap(Pairing.init(url:)) == nil, "rejects a link with: \(name)")
    }

    let folder = FileManager.default.temporaryDirectory.appending(path: "link-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = PairingStore(fileURL: folder.appending(path: "pairing.json"))
    check(store.load() == nil, "an empty store has no pairing")
    try store.save(.generate())
    try store.save(pairing)
    check(store.load() == pairing, "the store returns the latest pairing")
    let path = store.fileURL.path(percentEncoded: false)
    let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
    check(mode == 0o600, "only this user can read the saved key")
    store.clear()
    check(store.load() == nil, "clearing forgets the pairing")
}

// MARK: - Messages

@MainActor func testMessages() throws {
    let messages: [LinkMessage] = [
        .hello(protocolVersion: 1, deviceName: "Zoë’s iPhone 📱"),
        .ping(0), .pong(.max), .hello(protocolVersion: 1, deviceName: ""),
    ]
    let stream = messages.reduce(Data()) { $0 + $1.encoded }

    for chunk in [1, 3, 7, stream.count] {
        var decoder = LinkMessageDecoder()
        var decoded: [LinkMessage] = []
        for start in stride(from: 0, to: stream.count, by: chunk) {
            decoder.append(stream[start..<min(start + chunk, stream.count)])
            while let message = try decoder.next() { decoded.append(message) }
        }
        check(decoded == messages, "messages survive arriving \(chunk) byte(s) at a time")
    }

    var decoder = LinkMessageDecoder()
    decoder.append(Data([200, 0, 0, 0, 2, 9, 9]) + LinkMessage.ping(7).encoded)
    check(try decoder.next() == .ping(7), "skips message types it doesn't know")

    func fails(_ bytes: [UInt8]) -> Bool {
        var decoder = LinkMessageDecoder()
        decoder.append(Data(bytes))
        do { _ = try decoder.next() } catch { return true }
        return false
    }
    check(fails([2, 0xFF, 0xFF, 0xFF, 0xFF]), "refuses a huge length instead of buffering it")
    check(fails([2, 0, 0, 0, 1, 5]), "refuses a ping of the wrong size")
    check(fails([1, 0, 0, 0, 0]), "refuses a hello without a version")
    check(fails([1, 0, 0, 0, 2, 1, 0xFF]), "refuses a name that isn't text")
}

// MARK: - Live connections (real Bonjour, TLS and sockets on this Mac)

@MainActor func testConnection() async {
    let pairing = Pairing.generate()
    let host = LinkHost(pairing: pairing, deviceName: "Test Mac")
    let phone = LinkClient(deviceName: "Test iPhone")
    host.start()
    phone.start(with: pairing)

    let connected = await wait(upTo: 8) { host.status.peer != nil && phone.status.peer != nil }
    check(
        connected != nil, "finds and connects (\(connected.map { String(format: "%.2f s", $0) } ?? "never"))")
    check(host.status.peer?.name == "Test iPhone", "the Mac learns the iPhone's name")
    check(phone.status.peer?.name == "Test Mac", "the iPhone learns the Mac's name")
    let measured = await wait(upTo: 3) {
        host.status.peer?.latency != nil && phone.status.peer?.latency != nil
    }
    check(measured != nil, "both sides measure latency")

    host.stop()
    let noticed = await wait(upTo: 3) { phone.status.peer == nil }
    check(noticed != nil, "the iPhone notices when the Mac quits")

    host.start()
    let returned = await wait(upTo: 12) { host.status.peer != nil && phone.status.peer != nil }
    check(returned != nil, "reconnects by itself when the Mac is back")

    host.replacePairing(with: .generate())
    let refused = await wait(upTo: 3) { phone.status.peer == nil }
    check(refused != nil, "a new pairing code disconnects the old iPhone")
    try? await Task.sleep(for: .seconds(3))
    check(host.status == .searching, "the old iPhone can't come back after a new code")
    phone.stop()
    host.stop()
    check(phone.status == .stopped && host.status == .stopped, "both sides stop cleanly")
}

@MainActor func testWrongKey() async {
    let pairing = Pairing.generate()
    // An impostor can see the advertised name, so give it that, with a key it had to guess.
    let impostor = Pairing(id: pairing.id, key: Pairing.generate().key)
    let host = LinkHost(pairing: pairing, deviceName: "Test Mac")
    let phone = LinkClient(deviceName: "Impostor", timing: LinkTiming(connectLimit: 4))
    var everConnected = false
    let watch = host.$status.sink { if $0.peer != nil { everConnected = true } }
    host.start()
    phone.start(with: impostor)

    let refused = await wait(upTo: 9) { phone.lastCloseReason == .neverConnected }
    check(refused != nil, "a wrong key ends as a failed connection")
    phone.stop()

    let real = LinkClient(deviceName: "Test iPhone")
    check(!everConnected, "a wrong key never connects")
    real.start(with: pairing)
    let connected = await wait(upTo: 8) { host.status.peer?.name == "Test iPhone" }
    check(connected != nil, "the real iPhone still connects after an impostor tried")
    withExtendedLifetime(watch) { real.stop() }
    host.stop()
}

/// Freezes a separate process, which looks to the Mac like an iPhone that went out of range.
@MainActor func testVanishingPhone() async throws {
    let pairing = Pairing.generate()
    let host = LinkHost(pairing: pairing, deviceName: "Test Mac")
    host.start()

    let phone = Process()
    phone.executableURL = URL(filePath: CommandLine.arguments[0])
        .deletingLastPathComponent().appending(path: "fake-phone")
    phone.arguments = [pairing.url.absoluteString]
    phone.standardOutput = FileHandle.nullDevice
    try phone.run()
    defer {
        kill(phone.processIdentifier, SIGCONT)
        phone.terminate()
    }

    let connected = await wait(upTo: 8) { host.status.peer?.name == "Fake iPhone" }
    check(connected != nil, "a separate process connects")

    kill(phone.processIdentifier, SIGSTOP)
    let noticed = await wait(upTo: 9) { host.status.peer == nil }
    check(
        noticed.map { $0 > 3 && $0 < 8 } ?? false,
        "a vanished iPhone is noticed after about 5 s (\(noticed.map { String(format: "%.1f s", $0) } ?? "never"))"
    )

    kill(phone.processIdentifier, SIGCONT)
    let returned = await wait(upTo: 12) { host.status.peer != nil }
    check(returned != nil, "it reconnects once it is back in range")
    host.stop()
}

// MARK: - Runner

Task { @MainActor in
    let group = CommandLine.arguments.dropFirst().first ?? ""
    do {
        switch group {
        case "pairing": try testPairing()
        case "messages": try testMessages()
        case "connection": await testConnection()
        case "wrong-key": await testWrongKey()
        case "vanishing": try await testVanishingPhone()
        default: check(false, "unknown test group '\(group)'")
        }
    } catch {
        check(false, "\(group) threw \(error)")
    }
    exit(failures == 0 ? 0 : 1)
}
RunLoop.main.run()
