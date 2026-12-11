import Darwin
import Foundation
import LibXray
import NetworkExtension

enum TunnelError: Error {
    case noSocketFd
    case noStartModel
    case noGroupContainer
    case noXrayJson
    case startXrayTimeout
    case startXrayFailed(String)
    case noRoutingData
}

final class PacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
    /// https://github.com/WireGuard/wireguard-apple/blob/master/Sources/WireGuardKit/WireGuardAdapter.swift
    /// Tunnel device file descriptor.
    private var tunnelFileDescriptor: Int32? {
        var ctlInfo = ctl_info()
        withUnsafeMutablePointer(to: &ctlInfo.ctl_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: $0.pointee)) {
                _ = strcpy($0, "com.apple.net.utun_control")
            }
        }
        for fd: Int32 in 0 ... 1024 {
            var addr = sockaddr_ctl()
            var ret: Int32 = -1
            var len = socklen_t(MemoryLayout.size(ofValue: addr))
            withUnsafeMutablePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    ret = getpeername(fd, $0, &len)
                }
            }
            if ret != 0 || addr.sc_family != AF_SYSTEM {
                continue
            }
            if ctlInfo.ctl_id == 0 {
                ret = ioctl(fd, CTLIOCGINFO, &ctlInfo)
                if ret != 0 {
                    continue
                }
            }
            if addr.sc_id == ctlInfo.ctl_id {
                return fd
            }
        }
        return nil
    }

    private static let stateQueue = DispatchQueue(label: "net.yuandev.onexray.tunnel.state")
    private let lifecycle = XrayRuntimeLifecycle()
    private var startContinuation: (generation: UInt64, continuation: CheckedContinuation<Void, Error>)?
    private var pendingStartSignal = false
    #if os(iOS)
    // Read and written on stateQueue. Only an admitted request can fail on stop.
    private var widgetTunnelAttempt: AppleWidgetControlAttempt?
    // Read and written on stateQueue. Bound to the start that created it.
    private var pathMonitor: (generation: UInt64, monitor: PathChangeMonitor)?
    #endif

    override func startTunnel(
        options: [String: NSObject]? = nil,
        completionHandler: @escaping @Sendable (Error?) -> Void
    ) {
        #if os(iOS)
        let widgetAttempt = AppleWidgetPublisher.beginTunnelStart(options: options)
        #endif
        let request: StartVpnRequest
        do { request = try loadTunnelRequest(options: options) }
        catch {
            #if os(iOS)
            if isWidgetRequestFailure(error) {
                AppleWidgetPublisher.publishFailure(.vpnService, for: widgetAttempt)
            }
            #endif
            completionHandler(error)
            return
        }
        #if os(iOS)
        let generation = Self.stateQueue.sync {
            widgetTunnelAttempt = widgetAttempt
            // A start that failed before Core ran leaves no stop to cancel its monitor.
            pathMonitor?.monitor.cancel()
            pathMonitor = nil
            return lifecycle.beginStart()
        }
        AppleWidgetPublisher.publish(.connecting)
        #else
        let generation = lifecycle.beginStart()
        #endif
        let startedByApp = options != nil
        do {
            if Constants.useSystemExtension {
                try prepareSystemExtensionRuntime()
            }
        } catch {
            #if os(iOS)
            publishWidgetStartFailure(error, for: widgetAttempt, generation: generation)
            #endif
            completionHandler(error)
            return
        }
        Task {
            do {
                if Constants.useSystemExtension {
                    try await startTunnelSE(request: request, startedByApp: startedByApp, generation: generation)
                } else {
                    try await startTunnelLegacy(request: request, generation: generation)
                }
                try lifecycle.check(generation)
                #if os(iOS)
                AppleWidgetPublisher.finishTunnelStart(for: widgetAttempt)
                #endif
                completionHandler(nil)
            } catch {
                #if os(iOS)
                publishWidgetStartFailure(error, for: widgetAttempt, generation: generation)
                #endif
                completionHandler(error)
            }
        }
    }

    #if os(iOS)
    private func isWidgetRequestFailure(_ error: Error) -> Bool {
        guard !(error is CancellationError) else { return false }
        guard case .noStartModel? = error as? TunnelError else { return true }
        // An absent configuration or a snapshot waiting for the APNs settings
        // commit requires App preparation. An unusable existing snapshot fails.
        guard let group = extensionGroupContainerURL(),
              FileManager.default.fileExists(atPath: group.appending(path: StartModelFile).path) else {
            return false
        }
        return (try? ApnsPresetStartGate.isPending(in: group)) == false
    }

    private func publishWidgetStartFailure(
        _ error: Error, for attempt: AppleWidgetControlAttempt, generation: UInt64
    ) {
        guard lifecycle.isCurrent(generation), !(error is CancellationError) else { return }
        switch error as? TunnelError {
        case .noXrayJson?, .startXrayFailed?:
            AppleWidgetPublisher.publishFailure(.xray, for: attempt)
        default:
            AppleWidgetPublisher.publishFailure(.vpnService, for: attempt)
        }
        AppleWidgetPublisher.publish(.unknown)
    }
    #endif

    private func startTunnelLegacy(request: StartVpnRequest, generation: UInt64) async throws {
        try lifecycle.check(generation)
        let settings = try buildSettings(request: request)
        try await setTunnelNetworkSettings(settings)
        try lifecycle.check(generation)
        if let coreInvokeText = request.coreInvokeText {
            #if os(iOS)
            try await startXrayWithPathMonitor(coreInvokeText, generation: generation)
            #else
            try await startXray(coreInvokeText, generation: generation)
            #endif
        }
        YGLog("startTunnel finished")
    }

    /// Validate once before admitting a start or changing network/runtime state.
    /// Legacy starts retain the validated value instead of re-reading the file.
    private func loadTunnelRequest(options: [String: NSObject]?) throws -> StartVpnRequest {
        let request: StartVpnRequest
        if Constants.useSystemExtension {
            guard let providerConfig = (self.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration,
                  let requestData = providerConfig["request"] as? Data,
                  let decoded = try? JsonTool.decode(StartVpnRequest.self, from: requestData) else {
                throw TunnelError.noStartModel
            }
            request = decoded
        } else {
            let preparedToken = options?[ApnsPresetStartGate.preparedTokenOption] as? String
            guard let saved = StartVpnRequest.loadStartModel(preparedToken: preparedToken) else {
                throw TunnelError.noStartModel
            }
            request = saved
        }
        try request.requireTunnel()
        if Constants.useSystemExtension, request.coreInvokeText?.isEmpty != false {
            throw TunnelError.noStartModel
        }
        return request
    }

    // Set up before the asynchronous start task so provider messages can use
    // the shared runtime directories immediately.
    private func prepareSystemExtensionRuntime() throws {
        guard let extGroupURL = extensionGroupContainerURL() else {
            YGLog("startTunnel noGroupContainer")
            throw TunnelError.noGroupContainer
        }
        let fm = FileManager.default
        let runDirectory = extGroupURL.appending(path: "run")
        if try !runtimeDirectoryExists(runDirectory) {
            try fm.createDirectory(at: runDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        // A failed transfer may leave only this shared temporary directory.
        let staging = extGroupURL.appending(path: "dat.staging")
        if try runtimeDirectoryExists(staging) { try fm.removeItem(at: staging) }
        Self.stateQueue.sync {
            self.pendingStartSignal = false
        }
    }

    private func startTunnelSE(request: StartVpnRequest, startedByApp: Bool, generation: UInt64) async throws {
        try lifecycle.check(generation)
        // App-driven starts synchronize the shared root first. On Demand reuses
        // the last complete root published by an App-driven start.
        if startedByApp {
            YGLog("startTunnel awaiting start_xray signal")
            try await waitStartSignal(timeout: 30, generation: generation)
        } else {
            YGLog("startTunnel on-demand, skipping XPC sync")
        }
        try lifecycle.check(generation)
        guard let dat = datDir(), try DatFileTransfer.directoryExists(dat) else {
            throw TunnelError.noRoutingData
        }

        let settings = try buildSettings(request: request)
        try await setTunnelNetworkSettings(settings)
        try lifecycle.check(generation)

        if let coreInvokeText = request.coreInvokeText {
            try await startXray(coreInvokeText, generation: generation)
        }
    }

    private func buildSettings(request: StartVpnRequest) throws -> NEPacketTunnelNetworkSettings {
        guard let tun = request.tun else {
            throw TunnelDnsConfigurationError.missingServers
        }
        let ipv4 = NEIPv4Settings(addresses: ["198.18.0.1"], subnetMasks: ["255.254.0.0"])
        ipv4.includedRoutes = [NEIPv4Route.default()]

        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: ProxyHost)
        settings.ipv4Settings = ipv4
        settings.mtu = TunMtu

        let enableIPv6 = tun.enableIPv6 == true
        if enableIPv6 {
            let ipv6 = NEIPv6Settings(addresses: ["fc00::1"], networkPrefixLengths: [64])
            ipv6.includedRoutes = [NEIPv6Route.default()]
            settings.ipv6Settings = ipv6
        }

        let dnsConfig = try TunnelDnsConfiguration.resolve(
            ipv4: tun.tunDnsIPv4,
            ipv6: tun.tunDnsIPv6,
            enableIPv6: enableIPv6,
            enableDot: tun.enableDot == true,
            dnsServerName: tun.dnsServerName
        )
        let dnsSettings: NEDNSSettings
        if let dotServerName = dnsConfig.dotServerName {
            let dotSettings = NEDNSOverTLSSettings(servers: dnsConfig.servers)
            dotSettings.serverName = dotServerName
            dnsSettings = dotSettings
        } else {
            dnsSettings = NEDNSSettings(servers: dnsConfig.servers)
        }
        // Prefer tunnel DNS for default domains in split-tunnel mode; routing
        // to the DNS server IPs still obeys excluded/LAN routes and Xray rules.
        dnsSettings.matchDomains = dnsConfig.matchDomains
        dnsSettings.matchDomainsNoSearch = dnsConfig.matchDomainsNoSearch
        settings.dnsSettings = dnsSettings

        if tun.includeAllNetworks != true {
            var excludedRoutes = tun.excludedRoutes ?? []
            #if os(iOS)
            // Keep the default routes; these exceptions affect iOS's VPN badge.
            // They are runtime-only and never alter the user's exclusion list.
            if tun.hideVpnIcon == true {
                if !excludedRoutes.contains("0.0.0.0/31") {
                    excludedRoutes.append("0.0.0.0/31")
                }
                if enableIPv6, !excludedRoutes.contains("::/127") {
                    excludedRoutes.append("::/127")
                }
            }
            #endif
            try applyExcludedRoutes(excludedRoutes, to: settings)
        }
        return settings
    }

    private func applyExcludedRoutes(_ cidrs: [String], to settings: NEPacketTunnelNetworkSettings) throws {
        var ipv4Routes: [NEIPv4Route] = []
        var ipv6Routes: [NEIPv6Route] = []
        for cidr in cidrs {
            let parts = cidr.split(separator: "/", omittingEmptySubsequences: false)
            let invalid = NSError(
                domain: "OneXray.Tunnel", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid excluded route: \(cidr)"]
            )
            guard parts.count == 2, let prefix = Int(parts[1]), prefix >= 0 else {
                throw invalid
            }
            let address = String(parts[0])
            var ipv4 = in_addr()
            var ipv6 = in6_addr()
            if inet_pton(AF_INET, address, &ipv4) == 1 {
                guard prefix <= 32 else { throw invalid }
                let mask = (0..<4).map { index in
                    let bits = min(8, max(0, prefix - index * 8))
                    return String((0xff << (8 - bits)) & 0xff)
                }.joined(separator: ".")
                ipv4Routes.append(NEIPv4Route(destinationAddress: address, subnetMask: mask))
            } else if inet_pton(AF_INET6, address, &ipv6) == 1 {
                guard prefix <= 128 else { throw invalid }
                if settings.ipv6Settings != nil {
                    ipv6Routes.append(NEIPv6Route(destinationAddress: address, networkPrefixLength: NSNumber(value: prefix)))
                }
            } else {
                throw invalid
            }
        }
        settings.ipv4Settings?.excludedRoutes = ipv4Routes
        settings.ipv6Settings?.excludedRoutes = ipv6Routes
    }

    private func waitStartSignal(timeout: TimeInterval, generation: UInt64) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            Self.stateQueue.async {
                guard self.lifecycle.isCurrent(generation) else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if self.pendingStartSignal {
                    self.pendingStartSignal = false
                    continuation.resume(returning: ())
                    return
                }
                self.startContinuation?.continuation.resume(throwing: CancellationError())
                self.startContinuation = (generation, continuation)
                let deadline = DispatchTime.now() + timeout
                Self.stateQueue.asyncAfter(deadline: deadline) {
                    if let c = self.startContinuation, c.generation == generation {
                        self.startContinuation = nil
                        c.continuation.resume(throwing: TunnelError.startXrayTimeout)
                    }
                }
            }
        }
    }

    private func fulfillStartSignal() {
        Self.stateQueue.async {
            if let c = self.startContinuation {
                self.startContinuation = nil
                if self.lifecycle.isCurrent(c.generation) {
                    c.continuation.resume(returning: ())
                } else {
                    c.continuation.resume(throwing: CancellationError())
                    self.pendingStartSignal = true
                }
            } else {
                self.pendingStartSignal = true
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason) async {
        #if os(iOS)
        AppleWidgetPublisher.publish(.disconnecting)
        let widgetAttempt = Self.stateQueue.sync {
            let attempt = widgetTunnelAttempt
            widgetTunnelAttempt = nil
            return attempt
        }
        #endif
        let generation = await withCheckedContinuation { continuation in
            let token = lifecycle.stop(operation: { self.stopXray() }) { token in
                continuation.resume(returning: token)
            }
            Self.stateQueue.async {
                #if os(iOS)
                if let current = self.pathMonitor, !self.lifecycle.isCurrent(current.generation) {
                    current.monitor.cancel()
                    self.pathMonitor = nil
                }
                #endif
                if self.lifecycle.isCurrent(token) { self.pendingStartSignal = false }
                if let pending = self.startContinuation, !self.lifecycle.isCurrent(pending.generation) {
                    self.startContinuation = nil
                    pending.continuation.resume(throwing: CancellationError())
                }
            }
        }
        guard lifecycle.isCurrent(generation) else { return }
        #if os(iOS)
        if let widgetAttempt {
            switch reason {
            case .providerFailed, .configurationFailed, .connectionFailed:
                AppleWidgetPublisher.finishTunnelStop(for: widgetAttempt, failed: true)
            case .userInitiated:
                AppleWidgetPublisher.finishTunnelStop(for: widgetAttempt, failed: false)
            default:
                break
            }
        }
        // Core stopped, but NetworkExtension has not confirmed its final status.
        AppleWidgetPublisher.publish(.unknown)
        #endif
    }

    override func handleAppMessage(_ messageData: Data) async -> Data? {
        if Constants.useSystemExtension {
            return handleAppMessageSE(messageData)
        }
        return messageData
    }

    private func handleAppMessageSE(_ data: Data) -> Data? {
        let request: TunnelRequest
        do {
            request = try TunnelMessageCoder.decode(TunnelRequest.self, from: data)
        } catch {
            YGLog("handleAppMessage decode error: \(error)")
            return try? TunnelMessageCoder.encode(TunnelResponse.error("decode"))
        }

        let response: TunnelResponse
        do {
            guard let dat = datDir(), let staging = stagingDir() else {
                throw TunnelError.noGroupContainer
            }
            switch request {
            case .listDat:
                response = .datManifest(try DatFileTransfer.manifest(in: dat))
            case .clearDat:
                try DatFileTransfer.clearStaging(staging)
                response = .ok
            case let .putDat(name, content, mtimeMs):
                try DatFileTransfer.put(name: name, content: content, mtimeMs: mtimeMs, in: staging)
                response = .ok
            case let .commitDatFiles(expected):
                try DatFileTransfer.commit(staging: staging, to: dat, expected: expected)
                response = .ok
            case .startXray:
                fulfillStartSignal()
                response = .ok
            }
        } catch {
            YGLog("dat transfer error: \(error)")
            response = .error(String(describing: error))
        }
        return try? TunnelMessageCoder.encode(response)
    }

    private func logFile(access: Bool) throws -> URL? {
        guard Constants.useSystemExtension, let container = extensionGroupContainerURL() else {
            throw RuntimeStateError.unsupported
        }
        let directory = container.appending(path: "run")
        guard try runtimeDirectoryExists(directory) else { return nil }
        return directory.appending(path: access ? "access.log" : "error.log")
    }

    private func runtimeDirectoryExists(_ directory: URL) throws -> Bool {
        do {
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw RuntimeStateError.invalid
            }
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return false
        }
    }

    // MARK: - dat staging operations

    private func datDir() -> URL? {
        extensionGroupContainerURL()?.appending(path: "dat")
    }

    private func stagingDir() -> URL? {
        extensionGroupContainerURL()?.appending(path: "dat.staging")
    }

    // MARK: - Xray lifecycle

    private func startXray(_ requestJson: String, generation: UInt64) async throws {
        try lifecycle.check(generation)
        guard let fd = self.tunnelFileDescriptor else {
            YGLog("PacketTunnelProvider TunnelError.noSocketFd")
            throw TunnelError.noSocketFd
        }
        let request = try patchRuntimeEnv(
            fd: fd,
            request: LibXrayInvokeRequest.fromText(requestJson)
        )
        let requestText = try request.toText()

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lifecycle.start(generation: generation, operation: {
                let stateText = self.invokeXray(try LibXrayInvokeRequest(method: .getXrayState).toText())
                let stateResult = LibXrayInvokeResponse.fromText(stateText)
                guard stateResult.isSuccess, let stateText,
                      let data = try JsonTool.decodeObject(from: Data(stateText.utf8))["data"] as? [String: Any],
                      let running = data["running"] as? Bool else {
                    throw TunnelError.startXrayFailed(stateResult.error)
                }
                try self.lifecycle.check(generation)
                guard !running else { throw TunnelError.startXrayFailed("Xray is already running") }
                guard let container = extensionGroupContainerURL() else { throw TunnelError.noGroupContainer }
                try clearXrayRuntimeLogs(in: container.appending(path: "run"))

                let result = LibXrayInvokeResponse.fromText(self.invokeXray(requestText))
                if !result.isSuccess {
                    YGLog("PacketTunnelProvider startXray \(result.error)")
                    throw TunnelError.startXrayFailed(result.error)
                }
            }) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: ()) }
            }
        }
    }

    #if os(iOS)
    /// The monitor starts before Core dials, so a switch during the start is not
    /// taken as the baseline. Resets are armed once Core runs.
    private func startXrayWithPathMonitor(_ coreInvokeText: String, generation: UInt64) async throws {
        let monitor = PathChangeMonitor()
        Self.stateQueue.sync {
            guard lifecycle.isCurrent(generation) else { return }
            pathMonitor?.monitor.cancel()
            pathMonitor = (generation, monitor)
            monitor.start()
        }
        do {
            try await startXray(coreInvokeText, generation: generation)
            // A stop or a newer start right after Core started skips arming.
            try lifecycle.check(generation)
            monitor.arm { [weak self] keepLocalAddrs in
                self?.resetConnectionsAfterPathChange(keepLocalAddrs, generation: generation)
            }
        } catch {
            // A failed start is not followed by stopTunnel.
            Self.stateQueue.sync {
                if pathMonitor?.monitor === monitor { pathMonitor = nil }
            }
            monitor.cancel()
            throw error
        }
    }

    /// Sockets on the previous interface get no error on iOS, so Core would keep
    /// sending into them until its own timeouts. Closing them makes the transports
    /// dial again on the current path. Core, its DNS cache and the tunnel's app flows
    /// on other connections keep running. A failure leaves today's behaviour.
    private func resetConnectionsAfterPathChange(_ keepLocalAddrs: [String]?, generation: UInt64) {
        lifecycle.start(generation: generation, operation: {
            let request = try ResetConnectionsInvokeRequest(keepLocalAddrs: keepLocalAddrs).toText()
            // Called outside the log message so the reset never depends on logging.
            // The response holds only the closed, kept and canceled counts, or an error.
            let response = self.invokeXray(request)
            YGLog("PacketTunnelProvider path reset \(response ?? "no response")")
        }) { error in
            guard let error, !(error is CancellationError) else { return }
            YGLog("PacketTunnelProvider path reset \(error)")
        }
    }
    #endif

    private func invokeXray(_ requestText: String) -> String? {
        requestText.withCString { p -> String? in
            let p0 = UnsafeMutablePointer(mutating: p)
            guard let response = CGoInvoke(p0) else { return nil }
            defer { CGoFree(response) }
            return String(cString: response)
        }
    }

    private func patchRuntimeEnv(
        fd: Int32,
        request: LibXrayInvokeRequest
    ) throws -> LibXrayInvokeRequest {
        guard let xrayJson = request.payload?.xrayJson, !xrayJson.isEmpty else {
            YGLog("PacketTunnelProvider TunnelError.noXrayJson")
            throw TunnelError.noXrayJson
        }
        var root = try JsonTool.decodeObject(from: Data(xrayJson.utf8))
        var env = try xrayRuntimeEnvWithTunFd(root["env"], fd: fd)
        #if os(iOS)
        // Lets resetConnections close the connections left on a previous network.
        env["libxray.conntrack"] = "true"
        #endif
        if Constants.useSystemExtension {
            guard let dat = datDir() else {
                YGLog("PacketTunnelProvider TunnelError.noGroupContainer")
                throw TunnelError.noGroupContainer
            }
            let datPath = dat.path(percentEncoded: false)
            env["xray.location.asset"] = datPath
            env["xray.location.cert"] = datPath
            if var log = root["log"] as? [String: Any] {
                for (key, access) in [("access", true), ("error", false)] {
                    guard let path = log[key] as? String, !path.isEmpty, path != "none" else { continue }
                    guard let file = try logFile(access: access) else {
                        throw TunnelError.noGroupContainer
                    }
                    log[key] = file.path(percentEncoded: false)
                }
                root["log"] = log
            }
        }
        root["env"] = env
        let data = try JsonTool.encodeObject(root)
        guard let updatedJson = String(data: data, encoding: .utf8) else {
            throw TunnelError.noXrayJson
        }
        var updatedRequest = request
        var payload = request.payload ?? RunXrayRequest(xrayJson: nil)
        payload.xrayJson = updatedJson
        updatedRequest.payload = payload
        return updatedRequest
    }

    private func stopXray() {
        do {
            let request = try LibXrayInvokeRequest(method: .stopXray).toText()
            let res = request.withCString { p in
                let p0 = UnsafeMutablePointer(mutating: p)
                return CGoInvoke(p0)
            }
            let result = LibXrayInvokeResponse.fromResponse(res)
            if !result.isSuccess {
                let error = result.error
                YGLog("PacketTunnelProvider stopXray \(error)")
                killProcess()
            }
        } catch {
            YGLog("PacketTunnelProvider stopXray \(error.localizedDescription)")
            killProcess()
        }
    }
}


private func killProcess() {
    DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
        exit(0)
    }
}
