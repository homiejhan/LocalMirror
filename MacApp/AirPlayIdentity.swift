import Foundation

/// What makes this Mac the same AirPlay screen every time, and which iPhones may use it without a code.
struct AirPlayIdentity: Codable, Equatable {
    /// Looks like a network address, which AirPlay expects, but is random. The Mac's own stays private.
    let deviceID: String
    /// Public keys of iPhones that have entered the code once.
    private(set) var knownPhones: Set<String> = []

    static func generate() -> AirPlayIdentity {
        var bytes = (0..<6).map { _ in UInt8.random(in: .min ... .max) }
        // Marks the address as made up: locally administered, and not multicast.
        bytes[0] = (bytes[0] | 0x02) & 0xFE
        return AirPlayIdentity(deviceID: bytes.map { String(format: "%02X", $0) }.joined(separator: ":"))
    }

    var addressBytes: [CChar] {
        deviceID.split(separator: ":").compactMap { UInt8($0, radix: 16) }.map(CChar.init(bitPattern:))
    }

    mutating func remember(_ phoneKey: String) { knownPhones.insert(phoneKey) }
}

/// Keeps the identity and its private key in files only this user can read.
struct AirPlayIdentityStore: Sendable {
    let folder: URL

    static let standard = AirPlayIdentityStore(
        folder: .applicationSupportDirectory.appending(path: "LocalMirror"))

    private var identityFile: URL { folder.appending(path: "airplay.json") }
    private var keyFile: URL { folder.appending(path: "airplay-key.pem") }

    func load() throws -> AirPlayIdentity {
        if let data = try? Data(contentsOf: identityFile),
            let saved = try? JSONDecoder().decode(AirPlayIdentity.self, from: data)
        {
            return saved
        }
        let new = AirPlayIdentity.generate()
        try save(new)
        return new
    }

    func save(_ identity: AirPlayIdentity) throws {
        try write(JSONEncoder().encode(identity), to: identityFile)
    }

    /// The AirPlay library writes its key here. An empty private file first keeps the key private too.
    func prepareKeyFile() throws -> String {
        let path = keyFile.path(percentEncoded: false)
        if !FileManager.default.fileExists(atPath: path) { try write(Data(), to: keyFile) }
        return path
    }

    private func write(_ data: Data, to file: URL) throws {
        let files = FileManager.default
        try files.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard
            files.createFile(
                atPath: file.path(percentEncoded: false), contents: data,
                attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
    }
}
