import CryptoKit
import Foundation

/// The secret one Mac and one iPhone share after pairing.
///
/// The Mac creates it and shows it as a QR code, so it passes between the devices by camera and
/// never over the air. Every connection is then encrypted and authenticated with `key`.
struct Pairing: Codable, Equatable, Sendable {
    static let urlScheme = "localmirror"
    private static let formatVersion = "1"
    private static let keyLength = 32
    private static let idLength = 8

    /// Random public name the Mac advertises. It deliberately says nothing about the owner.
    let id: String
    let key: Data

    static func generate() -> Pairing {
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(idLength)
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        return Pairing(id: String(id), key: key)
    }

    /// The id as shown to people, for example "3F9A-12C0".
    var displayCode: String { "\(id.prefix(4))-\(id.suffix(4))" }

    var url: URL {
        var parts = URLComponents()
        parts.scheme = Self.urlScheme
        parts.host = "pair"
        parts.queryItems = [
            URLQueryItem(name: "v", value: Self.formatVersion),
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "key", value: key.map { String(format: "%02x", $0) }.joined()),
        ]
        return parts.url!
    }
}

extension Pairing {
    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme == Self.urlScheme, parts.host == "pair"
        else { return nil }

        func value(_ name: String) -> String? {
            parts.queryItems?.first { $0.name == name }?.value
        }
        guard value("v") == Self.formatVersion,
            let id = value("id"), id.count == Self.idLength, id.allSatisfy(\.isHexDigit),
            let hex = value("key"), let key = Data(hex: hex), key.count == Self.keyLength
        else { return nil }
        self.init(id: id, key: key)
    }
}

extension Data {
    fileprivate init?(hex: String) {
        let digits = hex.compactMap(\.hexDigitValue)
        guard digits.count == hex.count, digits.count.isMultiple(of: 2) else { return nil }
        self.init(
            stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] << 4 | digits[$0 + 1]) })
    }
}

/// Remembers the pairing between launches in a file only this user can read.
struct PairingStore {
    let fileURL: URL

    static let standard = PairingStore(
        fileURL: URL.applicationSupportDirectory.appending(path: "LocalMirror/pairing.json"))

    func load() -> Pairing? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(Pairing.self, from: data)
    }

    func save(_ pairing: Pairing) throws {
        let data = try JSONEncoder().encode(pairing)
        let files = FileManager.default
        try files.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let path = fileURL.path(percentEncoded: false)
        guard files.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
    }

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
