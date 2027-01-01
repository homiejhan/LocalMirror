import Foundation

/// What the two apps say to each other.
///
/// On the wire: one type byte, a 4-byte big-endian payload length, then the payload.
enum LinkMessage: Equatable, Sendable {
    /// First message in each direction.
    case hello(protocolVersion: UInt8, deviceName: String)
    /// The sender's clock. The other side returns it unchanged, which gives the round-trip time.
    case ping(UInt64)
    case pong(UInt64)

    static let protocolVersion: UInt8 = 1

    fileprivate enum Kind: UInt8 {
        case hello = 1
        case ping = 2
        case pong = 3
    }

    var encoded: Data {
        switch self {
        case .hello(let version, let name):
            return Self.frame(.hello, Data([version]) + Data(name.utf8))
        case .ping(let clock):
            return Self.frame(.ping, clock.bigEndianData)
        case .pong(let clock):
            return Self.frame(.pong, clock.bigEndianData)
        }
    }

    private static func frame(_ kind: Kind, _ payload: Data) -> Data {
        Data([kind.rawValue]) + UInt32(payload.count).bigEndianData + payload
    }

    fileprivate init(kind: Kind, payload: Data) throws {
        switch kind {
        case .hello:
            guard let version = payload.first,
                let name = String(data: payload.dropFirst(), encoding: .utf8)
            else { throw LinkMessageDecoder.Failure.malformed }
            self = .hello(protocolVersion: version, deviceName: name)
        case .ping:
            self = .ping(try Self.clock(payload))
        case .pong:
            self = .pong(try Self.clock(payload))
        }
    }

    private static func clock(_ payload: Data) throws -> UInt64 {
        guard payload.count == 8 else { throw LinkMessageDecoder.Failure.malformed }
        return payload.reduce(0) { $0 << 8 | UInt64($1) }
    }
}

/// Turns the incoming byte stream back into messages, however the network happened to split it.
struct LinkMessageDecoder {
    enum Failure: Error {
        case malformed
        case tooLarge
    }

    static let maxPayload = 4 * 1024 * 1024
    private static let headerLength = 5

    private var buffer = Data()

    mutating func append(_ data: Data) {
        buffer.append(data)
    }

    /// The next complete message, or nil until more bytes arrive.
    mutating func next() throws -> LinkMessage? {
        while buffer.count >= Self.headerLength {
            let header = buffer.prefix(Self.headerLength)
            let length = Int(header.dropFirst().reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            guard length <= Self.maxPayload else { throw Failure.tooLarge }
            guard buffer.count >= Self.headerLength + length else { return nil }

            let payload = Data(buffer.dropFirst(Self.headerLength).prefix(length))
            let kind = LinkMessage.Kind(rawValue: header.first!)
            buffer = Data(buffer.dropFirst(Self.headerLength + length))
            // A newer app may send kinds this one doesn't know. Skip them.
            if let kind { return try LinkMessage(kind: kind, payload: payload) }
        }
        return nil
    }
}

extension FixedWidthInteger {
    fileprivate var bigEndianData: Data {
        withUnsafeBytes(of: bigEndian) { Data($0) }
    }
}
