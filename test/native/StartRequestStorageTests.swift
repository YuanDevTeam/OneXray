import Foundation
import XCTest

final class StartRequestStorageTests: XCTestCase {
    private func withContainer(_ action: (URL) throws -> Void) throws {
        let container = URL(fileURLWithPath: "../references/onexray-tests/native/fixtures", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: container) }
        try action(container)
    }

    func testMissingAndExplicitTunnelModesRetainTheOriginalInputPath() throws {
        for mode: String? in [nil, "tun"] {
            let kind = try StartRequestKind(captureMode: mode)
            XCTAssertEqual(kind, .tunnel)
            XCTAssertEqual(kind.relativePath, "run/start.json")
            XCTAssertNoThrow(try kind.requireTunnel())
        }
    }

    func testProxyIsRejectedByTunnelAdmission() throws {
        let kind = try StartRequestKind(captureMode: "proxy")
        XCTAssertEqual(kind.relativePath, "run/proxy-start.json")
        XCTAssertThrowsError(try kind.requireTunnel()) { error in
            guard case StartRequestKindError.notTunnel = error else {
                return XCTFail("Unexpected rejection: \(error)")
            }
        }
    }

    func testProxyPublicationNeverChangesTheSavedTunnelBytes() throws {
        try withContainer { container in
            let savedTunnel = Data("{\n  \"coreInvokeText\": \"last TUN input\"\n}\n".utf8)
            try StartRequestKind.tunnel.writeSnapshot(savedTunnel, in: container)
            for index in 1...2 {
                let proxy = Data("{\"captureMode\":\"proxy\",\"session\":\(index)}".utf8)
                try StartRequestKind.proxy.writeSnapshot(proxy, in: container)
                XCTAssertEqual(try Data(contentsOf: container.appendingPathComponent(StartModelFile)), savedTunnel)
                XCTAssertEqual(try Data(contentsOf: container.appendingPathComponent(ProxyStartModelFile)), proxy)
            }
        }
    }

    func testTunnelPublicationDoesNotChangeTheProxySnapshot() throws {
        try withContainer { container in
            let proxy = Data("{\"captureMode\":\"proxy\"}".utf8)
            let tunnel = Data("{\"captureMode\":\"tun\"}".utf8)
            try StartRequestKind.proxy.writeSnapshot(proxy, in: container)
            try StartRequestKind.tunnel.writeSnapshot(tunnel, in: container)
            XCTAssertEqual(try Data(contentsOf: container.appendingPathComponent(ProxyStartModelFile)), proxy)
            XCTAssertEqual(try Data(contentsOf: container.appendingPathComponent(StartModelFile)), tunnel)
        }
    }

    func testUnknownModeCannotPublishOrChangeEitherSnapshot() throws {
        try withContainer { container in
            let saved = Data("unchanged".utf8)
            try StartRequestKind.tunnel.writeSnapshot(saved, in: container)
            try StartRequestKind.proxy.writeSnapshot(saved, in: container)
            for mode in ["", "TUN", "Proxy", "unknown"] {
                XCTAssertThrowsError(try StartRequestKind(captureMode: mode).writeSnapshot(Data(), in: container)) { error in
                    guard case StartRequestKindError.unsupportedMode = error else {
                        return XCTFail("Unexpected rejection: \(error)")
                    }
                }
            }
            for path in [StartModelFile, ProxyStartModelFile] {
                XCTAssertEqual(try Data(contentsOf: container.appendingPathComponent(path)), saved)
            }
        }
    }

    func testExistingMisplacedCacheIsNotMigratedOrRewritten() throws {
        try withContainer { container in
            let oldCache = Data("{\"captureMode\":\"proxy\",\"session\":\"old\"}".utf8)
            let savedFile = container.appendingPathComponent(StartModelFile)
            try FileManager.default.createDirectory(at: savedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try oldCache.write(to: savedFile)
            try StartRequestKind.proxy.writeSnapshot(Data("new proxy snapshot".utf8), in: container)
            XCTAssertEqual(try Data(contentsOf: savedFile), oldCache)
        }
    }

    func testPendingApnsPresetOnlyAllowsExplicitlyPreparedSnapshot() throws {
        try withContainer { container in
            try StartRequestKind.tunnel.writeSnapshot(Data(), in: container)
            let marker = container.appendingPathComponent("run/apns-preset-pending")

            XCTAssertTrue(try ApnsPresetStartGate.permitsSnapshot(
                in: container, snapshotToken: nil, preparedToken: nil
            ))

            try Data([1]).write(to: marker, options: .atomic)
            XCTAssertFalse(try ApnsPresetStartGate.permitsSnapshot(
                in: container, snapshotToken: nil, preparedToken: nil
            ))
            XCTAssertFalse(try ApnsPresetStartGate.permitsSnapshot(
                in: container, snapshotToken: "candidate", preparedToken: nil
            ))
            XCTAssertFalse(try ApnsPresetStartGate.permitsSnapshot(
                in: container, snapshotToken: "candidate", preparedToken: "older request"
            ))
            XCTAssertFalse(try ApnsPresetStartGate.permitsSnapshot(
                in: container, snapshotToken: "", preparedToken: ""
            ))
            XCTAssertTrue(try ApnsPresetStartGate.permitsSnapshot(
                in: container, snapshotToken: "candidate", preparedToken: "candidate"
            ))

            try FileManager.default.removeItem(at: marker)
            XCTAssertTrue(try ApnsPresetStartGate.permitsSnapshot(
                in: container, snapshotToken: "candidate", preparedToken: nil
            ))
        }
    }

    func testTunnelDnsSetsEmptyMatchDomainAndIgnoresInactiveIPv6() throws {
        let ipv4Only = try TunnelDnsConfiguration.resolve(
            ipv4: "8.8.8.8",
            ipv6: "not-a-valid-inactive-draft",
            enableIPv6: false,
            enableDot: false,
            dnsServerName: ""
        )
        XCTAssertEqual(ipv4Only.servers, ["8.8.8.8"])
        XCTAssertNil(ipv4Only.dotServerName)
        XCTAssertEqual(ipv4Only.matchDomains, [""])
        XCTAssertTrue(ipv4Only.matchDomainsNoSearch)

        let dualStackDot = try TunnelDnsConfiguration.resolve(
            ipv4: "8.8.8.8",
            ipv6: "2001:4860:4860::8888",
            enableIPv6: true,
            enableDot: true,
            dnsServerName: "dns.google"
        )
        XCTAssertEqual(dualStackDot.servers, ["8.8.8.8", "2001:4860:4860::8888"])
        XCTAssertEqual(dualStackDot.dotServerName, "dns.google")
        XCTAssertEqual(dualStackDot.matchDomains, [""])
        XCTAssertTrue(dualStackDot.matchDomainsNoSearch)
    }

    func testTunnelDnsRejectsMissingActiveServersOrInvalidFamilyOrDotName() {
        XCTAssertThrowsError(try TunnelDnsConfiguration.resolve(
            ipv4: nil,
            ipv6: "2001:4860:4860::8888",
            enableIPv6: false,
            enableDot: false,
            dnsServerName: nil
        )) { error in
            XCTAssertEqual(error as? TunnelDnsConfigurationError, .missingServers)
        }

        XCTAssertThrowsError(try TunnelDnsConfiguration.resolve(
            ipv4: "",
            ipv6: "",
            enableIPv6: true,
            enableDot: false,
            dnsServerName: nil
        )) { error in
            XCTAssertEqual(error as? TunnelDnsConfigurationError, .missingServers)
        }

        XCTAssertThrowsError(try TunnelDnsConfiguration.resolve(
            ipv4: "2001:4860:4860::8888",
            ipv6: nil,
            enableIPv6: false,
            enableDot: false,
            dnsServerName: nil
        )) { error in
            XCTAssertEqual(
                error as? TunnelDnsConfigurationError,
                .invalidIPv4Address("2001:4860:4860::8888")
            )
        }

        XCTAssertThrowsError(try TunnelDnsConfiguration.resolve(
            ipv4: "8.8.8.8",
            ipv6: "8.8.4.4",
            enableIPv6: true,
            enableDot: false,
            dnsServerName: nil
        )) { error in
            XCTAssertEqual(
                error as? TunnelDnsConfigurationError,
                .invalidIPv6Address("8.8.4.4")
            )
        }

        for invalidName: String? in [nil, "", "   ", "dns google"] {
            XCTAssertThrowsError(try TunnelDnsConfiguration.resolve(
                ipv4: "8.8.8.8",
                ipv6: nil,
                enableIPv6: false,
                enableDot: true,
                dnsServerName: invalidName
            )) { error in
                XCTAssertEqual(error as? TunnelDnsConfigurationError, .missingDotServerName)
            }
        }
    }
}
