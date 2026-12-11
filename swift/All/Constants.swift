import Darwin
import Foundation

public let ProxyHost = "127.0.0.1"
public let TunMtu: NSNumber = 1500

public let StartModelFile = "run/start.json"
public let ProxyStartModelFile = "run/proxy-start.json"

enum ApnsPresetStartGate {
    static let preparedTokenOption = "onexray-apns-prepared-token"
    private static let markerPath = "run/apns-preset-pending"

    static func isPending(in container: URL) throws -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(
                atPath: container.appendingPathComponent(markerPath).path
            )
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return false
        }
    }

    static func permitsSnapshot(
        in container: URL, snapshotToken: String?, preparedToken: String?
    ) throws -> Bool {
        guard try isPending(in: container) else { return true }
        // A prepared App start may try its candidate before the settings commit.
        // Widget and system-initiated starts have no token and wait for the commit.
        guard let preparedToken, !preparedToken.isEmpty else { return false }
        return preparedToken == snapshotToken
    }
}

enum StartRequestKind {
    case tunnel
    case proxy

    init(captureMode: String?) throws {
        switch captureMode {
        case nil, "tun": self = .tunnel
        case "proxy": self = .proxy
        default: throw StartRequestKindError.unsupportedMode
        }
    }

    var relativePath: String {
        switch self {
        case .tunnel: return StartModelFile
        case .proxy: return ProxyStartModelFile
        }
    }

    func requireTunnel() throws {
        guard self == .tunnel else { throw StartRequestKindError.notTunnel }
    }

    func writeSnapshot(_ data: Data, in container: URL) throws {
        let file = container.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }
}

enum StartRequestKindError: LocalizedError {
    case unsupportedMode
    case notTunnel

    var errorDescription: String? {
        switch self {
        case .unsupportedMode: return "Unsupported connection capture mode."
        case .notTunnel: return "A local proxy configuration cannot start a VPN tunnel."
        }
    }
}

enum TunnelDnsConfigurationError: LocalizedError, Equatable {
    case missingServers
    case invalidIPv4Address(String)
    case invalidIPv6Address(String)
    case missingDotServerName

    var errorDescription: String? {
        switch self {
        case .missingServers:
            return "Tunnel DNS configuration requires at least one active DNS server."
        case .invalidIPv4Address(let value):
            return "Invalid tunnel IPv4 DNS server address: \(value)"
        case .invalidIPv6Address(let value):
            return "Invalid tunnel IPv6 DNS server address: \(value)"
        case .missingDotServerName:
            return "DNS over TLS requires a non-empty server name."
        }
    }
}

struct TunnelDnsConfiguration: Equatable {
    let servers: [String]
    let dotServerName: String?
    let matchDomains: [String]
    let matchDomainsNoSearch: Bool

    /// Validates active tunnel DNS servers and DoT server name before building
    /// `NEDNSSettings`. Sets `matchDomains = [""]` so Apple's system resolver
    /// prioritizes the tunnel DNS servers for default domains even when
    /// `excludedRoutes` or iOS `hideVpnIcon` make the tunnel split-tunnel.
    /// This controls system resolver priority, not IP routing to the DNS server
    /// addresses themselves (excluded/LAN routes still apply) or app-level DoH.
    static func resolve(
        ipv4: String?,
        ipv6: String?,
        enableIPv6: Bool,
        enableDot: Bool,
        dnsServerName: String?
    ) throws -> TunnelDnsConfiguration {
        var servers: [String] = []
        if let ipv4, !ipv4.isEmpty {
            guard isValidAddress(ipv4, family: AF_INET) else {
                throw TunnelDnsConfigurationError.invalidIPv4Address(ipv4)
            }
            servers.append(ipv4)
        }
        if enableIPv6, let ipv6, !ipv6.isEmpty {
            guard isValidAddress(ipv6, family: AF_INET6) else {
                throw TunnelDnsConfigurationError.invalidIPv6Address(ipv6)
            }
            servers.append(ipv6)
        }
        guard !servers.isEmpty else {
            throw TunnelDnsConfigurationError.missingServers
        }
        let resolvedDotServerName: String?
        if enableDot {
            guard let name = dnsServerName,
                  !name.isEmpty,
                  name.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
                throw TunnelDnsConfigurationError.missingDotServerName
            }
            resolvedDotServerName = name
        } else {
            resolvedDotServerName = nil
        }
        return TunnelDnsConfiguration(
            servers: servers,
            dotServerName: resolvedDotServerName,
            matchDomains: [""],
            matchDomainsNoSearch: true
        )
    }

    private static func isValidAddress(_ value: String, family: Int32) -> Bool {
        guard value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return false
        }
        if family == AF_INET {
            var addr = in_addr()
            return inet_pton(AF_INET, value, &addr) == 1
        } else {
            var addr = in6_addr()
            return inet_pton(AF_INET6, value, &addr) == 1
        }
    }
}

public enum Constants {
    #if SYSTEM_EXTENSION
    public static let useSystemExtension = true
    #else
    public static let useSystemExtension = false
    #endif
}

private let teamAppGroupId = "2CKAULFA9J.net.yuandev.onexray"
private let groupAppGroupId = "group.net.yuandev.onexray"
private let seGroupAppGroupId = "group.net.yuandev.onexray.se"

public func appGroupId() -> String {
    #if os(iOS)
        return groupAppGroupId
    #elseif os(macOS)
        if Constants.useSystemExtension {
            return seGroupAppGroupId
        } else {
            return teamAppGroupId
        }
    #endif
}

private let tunId = "net.yuandev.onexray.tun"
private let seTunId = "net.yuandev.onexray.se.tun"

public func packetTunnelId() -> String {
    #if os(iOS)
        return tunId
    #elseif os(macOS)
        if Constants.useSystemExtension {
            return seTunId
        } else {
            return tunId
        }
    #endif
}

private let serverAddress = "OneXray"
private let seServerAddress = "OneXraySE"

public func vpnServerAddress() -> String {
    #if os(iOS)
        return serverAddress
    #elseif os(macOS)
        if Constants.useSystemExtension {
            return seServerAddress
        } else {
            return serverAddress
        }
    #endif
}

public func extensionGroupContainerURL() -> URL? {
    #if os(macOS)
    if Constants.useSystemExtension {
        return URL(fileURLWithPath: "/private/var/root/Library/Group Containers/\(appGroupId())")
    }
    #endif
    return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId())
}
