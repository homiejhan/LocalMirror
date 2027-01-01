import Foundation
import Network
import dnssd

/// Network settings both sides must agree on.
enum LinkTransport {
    static let serviceType = "_localmirror._tcp"

    /// Settings for the connection itself: device to device, encrypted, never over the internet.
    static func parameters(for pairing: Pairing) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true

        let parameters = NWParameters(tls: tlsOptions(for: pairing), tcp: tcp)
        restrictToNearby(parameters)
        return parameters
    }

    /// Settings for finding the Mac.
    static func browsingParameters() -> NWParameters {
        let parameters = NWParameters()
        restrictToNearby(parameters)
        return parameters
    }

    private static func restrictToNearby(_ parameters: NWParameters) {
        // Lets the devices talk radio to radio, without a router or a shared network.
        parameters.includePeerToPeer = true
        parameters.prohibitedInterfaceTypes = [.cellular]
    }

    /// TLS keyed by the pairing secret, so a device that never scanned the code can't connect.
    private static func tlsOptions(for pairing: Pairing) -> NWProtocolTLS.Options {
        let tls = NWProtocolTLS.Options()
        let security = tls.securityProtocolOptions
        sec_protocol_options_add_pre_shared_key(
            security, dispatchData(pairing.key), dispatchData(Data(pairing.id.utf8)))
        // Network framework supports pre-shared keys only with TLS 1.2 PSK suites.
        sec_protocol_options_append_tls_ciphersuite(
            security, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(security, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(security, .TLSv12)
        return tls
    }

    private static func dispatchData(_ data: Data) -> __DispatchData {
        data.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
    }
}

/// How the bytes are travelling right now.
enum LinkRoute: String, Sendable {
    case directWiFi = "Direct Wi-Fi"
    case wifiNetwork = "Same Wi-Fi network"
    case cable = "Cable"
    case sameDevice = "Same device"
    case unknown = "Local connection"

    init(path: NWPath?) {
        guard let interface = path?.availableInterfaces.first else {
            self = .unknown
            return
        }
        switch interface.type {
        case .wifi:
            // Apple's peer-to-peer radio links have their own interface names.
            let isDirect = ["awdl", "llw", "nan"].contains { interface.name.hasPrefix($0) }
            self = isDirect ? .directWiFi : .wifiNetwork
        case .wiredEthernet: self = .cable
        case .loopback: self = .sameDevice
        default: self = .unknown
        }
    }
}

extension NWError {
    /// True when the person hasn't allowed this app to use the local network.
    var isLocalNetworkDenied: Bool {
        if case .dns(let code) = self { return code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) }
        return false
    }
}
