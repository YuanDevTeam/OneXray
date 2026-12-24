import Combine
import Foundation
import NetworkExtension

typealias VPNStatusCallback = @MainActor () async throws -> Void

enum VPNError: LocalizedError {
    case sessionNotReady
    case noGroupContainer
    case routingDataSyncFailed
    case statusTimeout

    var errorDescription: String? {
        switch self {
        case .sessionNotReady: return "The VPN session is not ready."
        case .noGroupContainer: return "The App Group data directory is unavailable."
        case .routingDataSyncFailed: return "Unable to transfer routing data to the VPN extension."
        case .statusTimeout: return "Timed out waiting for the system VPN to finish the operation."
        }
    }
}

@MainActor
class VPNManager {
    static let shared = VPNManager()

    var vpn: NETunnelProviderManager?
    private(set) var lastCommandError: String?
    private var awaitingStart = false
    private var observedConnecting = false
    private var disconnectErrorFetch: Task<String?, Never>?
    private var cancellable: Cancellable?
    private var statusObserver: VPNStatusCallback?
    private var stopTask: Task<NativeVpnCommandResult, Never>?
    private let removal = AppleVpnRemoval()
    #if os(iOS)
    private let startAdmission = AppleVpnStartAdmission(
        startBlockedURL: FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId())?
            .appendingPathComponent("vpn-start.blocked")
    )
    private var activeStartGeneration: UInt64?
    #endif
    #if os(macOS)
    private let systemExtensionActivation = SystemExtensionActivation()
    #endif
    private struct StatusWait {
        let session: NETunnelProviderSession
        let accepted: [NEVPNStatus]
        let continuation: CheckedContinuation<Void, Error>
        let timeout: Task<Void, Never>
        var observedTransition: Bool
    }
    private var statusWaits: [UUID: StatusWait] = [:]

    init() {
        YGLog("VPNManager init")
        #if !targetEnvironment(simulator)
        cancellable = NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)
            .sink(receiveValue: { noti in
                if let session = noti.object as? NETunnelProviderSession {
                    if session == self.vpn?.connection,
                       session.status == .connecting || session.status == .reasserting {
                        self.observedConnecting = true
                    }
                    if session == self.vpn?.connection || self.statusWaits.values.contains(where: { $0.session == session }) {
                        self.checkStatusWaits()
                        self.runStatusObserver()
                    }
                }
            })
        #endif
    }

    // Register before issuing a command; notifications, not a timer loop,
    // confirm its completion. The timer only bounds a missing system reply.
    private func waitForStatus(
        session: NETunnelProviderSession,
        accepted: [NEVPNStatus],
        timeout: UInt64,
        action: (() throws -> Void)? = nil
    ) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                let timer = Task { @MainActor in
                    do { try await Task.sleep(nanoseconds: timeout * 1_000_000_000) }
                    catch { return }
                    self.finishStatusWait(id, result: .failure(VPNError.statusTimeout))
                }
                statusWaits[id] = StatusWait(
                    session: session, accepted: accepted, continuation: continuation, timeout: timer,
                    observedTransition: action == nil || [.connecting, .connected, .reasserting, .disconnecting].contains(session.status)
                )
                do {
                    try action?()
                    checkStatusWaits(initial: action != nil)
                } catch {
                    finishStatusWait(id, result: .failure(error))
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.finishStatusWait(id, result: .failure(CancellationError()))
            }
        }
    }

    private func checkStatusWaits(initial: Bool = false) {
        for (id, wait) in statusWaits {
            let status = wait.session.status
            if wait.accepted.contains(status) {
                finishStatusWait(id, result: .success(()))
            } else if [.connecting, .connected, .reasserting, .disconnecting].contains(status) {
                statusWaits[id]?.observedTransition = true
            } else if !initial && wait.observedTransition &&
                        (status == .disconnected || status == .invalid) {
                finishStatusWait(id, result: .failure(VPNError.sessionNotReady))
            }
        }
    }

    private func finishStatusWait(_ id: UUID, result: Result<Void, Error>) {
        guard let wait = statusWaits.removeValue(forKey: id) else { return }
        wait.timeout.cancel()
        wait.continuation.resume(with: result)
    }

    private func runStatusObserver() {
        if let observer = statusObserver {
            Task {
                do {
                    try await observer()
                } catch {
                    YGLog("VPN status is unavailable")
                }
            }
        }
    }

    func registerStatusObserver(_ observer: @escaping VPNStatusCallback) {
        statusObserver = observer
    }

    func unregisterStatusObserver() {
        statusObserver = nil
    }

    private func findVpn() async throws -> NETunnelProviderManager? {
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        for vpn in managers {
            if let conf = vpn.protocolConfiguration as? NETunnelProviderProtocol {
                if conf.providerBundleIdentifier == packetTunnelId() {
                    return vpn
                }
            }
        }
        return nil
    }

    #if os(macOS)
    /// Switching to a local proxy only retires this App's existing tunnel.
    /// It never requests VPN permission, installs a profile or activates SE.
    func prepareForLocalProxy() async throws {
        try requireProfileMutationAllowed()
        let mutation = try removal.beginMutation()
        defer { removal.finishMutation(mutation) }
        guard let manager = try await findVpn() else { return }
        try requireProfileMutationAllowed()
        awaitingStart = false
        disconnectErrorFetch = nil
        vpn = manager
        try await stopProfile(manager)
        runStatusObserver()
    }
    #endif

    private func requireProfileMutationAllowed() throws {
        try removal.requireMutationAllowed()
        #if os(iOS)
        try requireStartAllowed()
        #endif
    }

    func removeAppleVpn() async throws -> AppleVpnRemovalResult {
        let outcome = try await removal.remove(
            providerIdentifier: packetTunnelId(),
            invalidateStarts: {
                #if os(iOS)
                let tokens = self.startAdmission.invalidate()
                AppleWidgetActionInbox.shared.recordNativeStop(invalidatedPreparations: tokens)
                #endif
            },
            prepare: {
                if let pending = self.stopTask {
                    // Drain the previous command, then independently confirm
                    // every owned profile through stopProfile below.
                    _ = await pending.value
                }
                #if targetEnvironment(simulator)
                try await SimulatorProxy.stop()
                #endif
            },
            load: {
                #if targetEnvironment(simulator)
                return [NETunnelProviderManager]()
                #else
                return try await NETunnelProviderManager.loadAllFromPreferences()
                #endif
            },
            identifier: { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier },
            stop: { try await self.stopProfile($0) },
            remove: { try await $0.removeFromPreferences() },
            profilesRemoved: {
                self.vpn = nil
                self.awaitingStart = false
                self.observedConnecting = false
                self.disconnectErrorFetch = nil
                self.lastCommandError = nil
                #if os(iOS)
                self.activeStartGeneration = nil
                AppleWidgetPublisher.clearControlFailure()
                AppleWidgetPublisher.publish(.disconnected)
                #endif
                self.runStatusObserver()
            },
            deactivate: {
                #if os(macOS)
                if Constants.useSystemExtension {
                    guard let result = try await SystemExtensionManager.deactivateIfPresent() else {
                        throw AppleVpnRemovalError.extensionApprovalRequired
                    }
                    switch result {
                    case .completed: return .removed
                    case .willCompleteAfterReboot: return .restartRequired
                    @unknown default: throw AppleVpnRemovalError.unexpectedExtensionResult
                    }
                }
                #endif
                return .removed
            }
        )
        switch outcome {
        case .removed: return .removed
        case .restartRequired: return .restartRequired
        }
    }

    private func newVpn() -> NETunnelProviderManager {
        let serverAddress = vpnServerAddress()

        let vpn = NETunnelProviderManager()
        let conf = NETunnelProviderProtocol()
        conf.providerBundleIdentifier = packetTunnelId()
        conf.serverAddress = serverAddress

        conf.username = serverAddress

        vpn.protocolConfiguration = conf
        vpn.localizedDescription = serverAddress
        return vpn
    }

    func queryPlatformPermission() async -> PlatformPermissionResult {
        let queryGeneration = removal.generation
        let canCacheProfile = !removal.isRemoving
        #if targetEnvironment(simulator)
        // The simulator cannot query NetworkExtension VPN preferences.
        return PlatformPermissionResult(
            kind: .appleVpn,
            state: .notRequired,
            message: nil
        )
        #else
        #if os(macOS)
        if Constants.useSystemExtension {
            let state = await querySystemExtensionIfNeeded()
            if state != .installed {
                return platformPermissionResult(from: state)
            }
        }
        #endif
        do {
            let current = try await findVpn()
            if canCacheProfile && !removal.isRemoving && removal.generation == queryGeneration {
                vpn = current
            }
            return PlatformPermissionResult(
                kind: .appleVpn,
                state: current == nil ? .notDetermined : .granted,
                message: nil
            )
        } catch {
            YGLog(error.localizedDescription)
            return PlatformPermissionResult(
                kind: .appleVpn,
                state: .failed,
                message: error.localizedDescription
            )
        }
        #endif
    }

    func requestPlatformPermission() async -> PlatformPermissionResult {
        let mutation: UUID
        do {
            try requireProfileMutationAllowed()
            mutation = try removal.beginMutation()
        } catch {
            return PlatformPermissionResult(kind: .appleVpn, state: .failed, message: error.localizedDescription)
        }
        defer { removal.finishMutation(mutation) }
        #if targetEnvironment(simulator)
        return await queryPlatformPermission()
        #else
        #if os(macOS)
        if Constants.useSystemExtension {
            var state = await querySystemExtensionIfNeeded()
            if state != .installed {
                state = await requestSystemExtensionIfNeeded()
            }
            if state != .installed {
                return platformPermissionResult(from: state, requested: true)
            }
        }
        #endif
        do {
            try requireProfileMutationAllowed()
            if let existing = try await findVpn() {
                try requireProfileMutationAllowed()
                vpn = existing
            } else {
                try requireProfileMutationAllowed()
                let manager = newVpn()
                // Prepare authorization only; the initial profile has no On Demand rules.
                try await saveVpn(vpn: manager, tun: TunJson())
                try requireProfileMutationAllowed()
                vpn = manager
            }
            return PlatformPermissionResult(
                kind: .appleVpn,
                state: .granted,
                message: nil
            )
        } catch {
            YGLog(error.localizedDescription)
            return PlatformPermissionResult(
                kind: .appleVpn,
                state: .failed,
                message: error.localizedDescription
            )
        }
        #endif
    }

    #if os(macOS)
    private func platformPermissionResult(
        from state: SystemExtensionState,
        requested: Bool = false
    ) -> PlatformPermissionResult {
        switch state {
        case .installed:
            return PlatformPermissionResult(
                kind: .macosSystemExtension,
                state: .granted,
                message: nil
            )
        case .waitForApproval:
            return PlatformPermissionResult(
                kind: .macosSystemExtension,
                state: .awaitingUserApproval,
                message: nil
            )
        case .notInstalled:
            return PlatformPermissionResult(
                kind: .macosSystemExtension,
                state: requested ? .failed : .notDetermined,
                message: requested ? "System Extension activation did not complete." : nil
            )
        }
    }

    private func querySystemExtensionIfNeeded() async -> SystemExtensionState {
        await SystemExtensionManager.isInstalled()
    }

    private func requestSystemExtensionIfNeeded() async -> SystemExtensionState {
        #if DEBUG
        let force = true
        #else
        let force = false
        #endif
        return await systemExtensionActivation.request(
            forceReplace: force,
            query: { await SystemExtensionManager.isInstalled() },
            activate: { await self.runSystemExtensionSetup(forceReplace: force) }
        )
    }

    private func runSystemExtensionSetup(forceReplace: Bool) async -> SystemExtensionState {
        do {
            if let result = try await SystemExtensionManager.activate(forceReplace: forceReplace) {
                if result == .completed {
                    return .installed
                } else {
                    return .notInstalled
                }
            }
            return .waitForApproval
        } catch {
            YGLog("setup system extension error: \(error.localizedDescription)")
            return .notInstalled
        }
    }
    #endif

    private func readStatus() async throws -> NEVPNStatus? {
        #if targetEnvironment(simulator)
        return try await SimulatorProxy.isRunning() ? .connected : .disconnected
        #else
        let status = vpn?.connection.status
        if status == .connected {
            awaitingStart = false
            disconnectErrorFetch = nil
            lastCommandError = nil
        } else if status == .connecting || status == .reasserting {
            observedConnecting = true
        } else if status == .disconnected, let connection = vpn?.connection {
            let fetchTask: Task<String?, Never>?
            if let existing = disconnectErrorFetch {
                fetchTask = existing
            } else if awaitingStart, observedConnecting {
                awaitingStart = false
                let created = Task<String?, Never> {
                    await withCheckedContinuation { continuation in
                        connection.fetchLastDisconnectError { error in
                            let message = error?.localizedDescription
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            continuation.resume(returning: message?.isEmpty == false ? message : nil)
                        }
                    }
                }
                disconnectErrorFetch = created
                fetchTask = created
            } else {
                fetchTask = nil
            }
            if let fetchTask {
                #if os(iOS)
                let generation = startAdmission.generation
                #endif
                let disconnectError = await fetchTask.value
                #if os(iOS)
                guard startAdmission.isCurrent(generation) else { return vpn?.connection.status }
                #endif
                if disconnectErrorFetch == fetchTask {
                    disconnectErrorFetch = nil
                    if vpn?.connection === connection, connection.status == .disconnected {
                        lastCommandError = disconnectError
                    }
                }
                return connection.status
            }
        }
        return status
        #endif
    }

    func readVpnStatus() async throws -> VpnStatus {
        guard let status = try await readStatus() else {
            #if os(iOS)
            AppleWidgetPublisher.publish(.disconnected)
            #endif
            return .disconnected
        }
        YGLog("readRunningVpn \(status.rawValue)")
        let result: VpnStatus
        switch status {
        case .disconnecting: result = .disconnecting
        case .connecting, .reasserting: result = .connecting
        case .connected: result = .connected
        default: result = .disconnected
        }
        #if os(iOS)
        // Only the system's observed status may publish a connected snapshot.
        let widgetStatus: AppleWidgetStatus = switch result {
        case .disconnecting: .disconnecting
        case .disconnected: .disconnected
        case .connecting: .connecting
        case .connected: .connected
        }
        AppleWidgetPublisher.publish(widgetStatus)
        #endif
        return result
    }

    func connectedAtMilliseconds() -> Int64? {
        #if targetEnvironment(simulator)
        return nil
        #else
        guard let connection = vpn?.connection,
              connection.status == .connected || connection.status == .reasserting,
              let date = connection.connectedDate else { return nil }
        return Int64(date.timeIntervalSince1970 * 1000)
        #endif
    }

    func sessionInfo(for status: VpnStatus) -> (sessionId: String?, connectedAtMilliseconds: Int64?) {
        guard status == .connected, let connectedAt = connectedAtMilliseconds() else {
            return (nil, nil)
        }
        return (String(connectedAt), connectedAt)
    }

    #if os(iOS)
    func requireStartAllowed() throws {
        try removal.requireMutationAllowed()
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId()) != nil else {
            throw VPNError.noGroupContainer
        }
        try startAdmission.requireStartAllowed()
    }

    func setStartBlocked(_ blocked: Bool) throws {
        try startAdmission.setStartBlocked(blocked)
        if blocked {
            let tokens = startAdmission.invalidate()
            AppleWidgetActionInbox.shared.recordNativeStop(invalidatedPreparations: tokens)
        }
    }

    func beginDartPreparation() throws -> String {
        try requireStartAllowed()
        guard stopTask == nil else { throw CancellationError() }
        return try startAdmission.beginDartPreparation()
    }

    func finishDartPreparation(token: String) {
        startAdmission.finishDartPreparation(token: token)
    }

    func startPreparedVpn(token: String, requestJson: String) async throws -> NativeVpnCommandResult {
        guard startAdmission.consumeDartPreparation(token: token) else { throw CancellationError() }
        let request: StartVpnRequest
        let preparedApnsToken: String?
        let generation: UInt64
        do {
            try requireStartAllowed()
            guard stopTask == nil else { throw CancellationError() }
            var preparedRequest = try JsonTool.decode(StartVpnRequest.self, from: requestJson)
            try preparedRequest.requireTunnel()
            guard preparedRequest.coreInvokeText?.isEmpty == false else {
                return NativeVpnCommandResult(state: .failed, message: "Missing Xray run configuration.")
            }
            guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId()) else {
                throw VPNError.noGroupContainer
            }
            preparedApnsToken = try ApnsPresetStartGate.isPending(in: group) ? UUID().uuidString : nil
            if let preparedApnsToken { preparedRequest.snapshotToken = preparedApnsToken }
            request = preparedRequest
            let snapshot = preparedApnsToken == nil ? Data(requestJson.utf8) : try JsonTool.encode(request)
            try StartRequestKind.tunnel.writeSnapshot(snapshot, in: group)
            // No await separates token consumption, publication, and native admission.
            generation = startAdmission.begin()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return NativeVpnCommandResult(state: .failed, message: error.localizedDescription)
        }
        let result = await startVpn(request: request, generation: generation, preparedApnsToken: preparedApnsToken)
        try startAdmission.check(generation)
        return result
    }

    var widgetCommandGeneration: UInt64 { startAdmission.invalidationGeneration }

    func readWidgetVpnStatus() async throws -> AppleWidgetStatus {
        if removal.isRemoving { return .disconnecting }
        let generation = startAdmission.invalidationGeneration
        do {
            #if !targetEnvironment(simulator)
            let current = try await findVpn()
            try startAdmission.checkInvalidation(generation)
            if removal.isRemoving { return .disconnecting }
            vpn = current
            #endif
            if stopTask != nil { return .disconnecting }
            if startAdmission.hasCurrentDartPreparation { return .connecting }
            if let active = activeStartGeneration, startAdmission.isCurrent(active) { return .connecting }
            let status = try await readStatus()
            try startAdmission.checkInvalidation(generation)
            let result: AppleWidgetStatus
            switch status ?? .invalid {
            case .connected: result = .connected
            case .connecting, .reasserting: result = .connecting
            case .disconnecting: result = .disconnecting
            case .disconnected, .invalid: result = .disconnected
            @unknown default: result = .unknown
            }
            AppleWidgetPublisher.publish(result)
            return result
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try startAdmission.checkInvalidation(generation)
            AppleWidgetPublisher.publish(.unknown)
            throw error
        }
    }

    func startSavedVpnForWidget() async throws -> AppleWidgetCommandOutcome {
        try requireStartAllowed()
        if stopTask != nil { return .inProgress }
        if startAdmission.hasCurrentDartPreparation { return .inProgress }
        if let generation = activeStartGeneration, startAdmission.isCurrent(generation) { return .inProgress }
        #if !targetEnvironment(simulator)
        if vpn?.connection.status == .connected { return .completed }
        if let status = vpn?.connection.status, [.connecting, .reasserting, .disconnecting].contains(status) {
            return .inProgress
        }
        guard vpn != nil else { return .needsForeground }
        #endif
        guard let request = StartVpnRequest.startModel, request.coreInvokeText?.isEmpty == false else {
            return .needsForeground
        }
        let generation = startAdmission.begin()
        let result = await startVpn(request: request, generation: generation)
        guard startAdmission.isCurrent(generation) else { return .inProgress }
        return try widgetOutcome(result, wanted: .connected)
    }

    func stopVpnForWidget() async throws -> AppleWidgetCommandOutcome {
        try widgetOutcome(await stopVpn(), wanted: .disconnected)
    }

    private func widgetOutcome(_ result: NativeVpnCommandResult, wanted: VpnStatus) throws -> AppleWidgetCommandOutcome {
        switch result.state {
        case .waitingForPlatformPermission: return .needsForeground
        case .failed: throw AppleWidgetVpnActionError(message: result.message ?? "VPN action failed.")
        case .success:
            if result.status == wanted { return .completed }
            if result.status == .connecting || result.status == .disconnecting { return .inProgress }
            throw AppleWidgetVpnActionError(message: result.message ?? lastCommandError ?? "VPN action failed.")
        }
    }
    #endif

    private func checkStartAdmission(_ generation: UInt64?) throws {
        try removal.requireMutationAllowed()
        #if os(iOS)
        if let generation { try startAdmission.check(generation) }
        #endif
    }

    private func startIsCurrent(_ generation: UInt64?) -> Bool {
        if removal.isRemoving { return false }
        #if os(iOS)
        if let generation { return startAdmission.isCurrent(generation) }
        #endif
        return true
    }

    private func finishStartPreparation(_ generation: UInt64?) {
        #if os(iOS)
        if let generation { startAdmission.finishPreparation(generation) }
        #endif
    }

    private var cancelledStartResult: NativeVpnCommandResult {
        NativeVpnCommandResult(state: .failed, message: "The VPN start was cancelled.")
    }

    private func commandResult(
        _ state: NativeVpnCommandState, startGeneration: UInt64?
    ) async -> NativeVpnCommandResult {
        await commandResult(state, validateStart: { self.startIsCurrent(startGeneration) })
    }

    private func commandResult(_ state: NativeVpnCommandState) async -> NativeVpnCommandResult {
        // Stops remain authoritative when removal is waiting for them to drain.
        await commandResult(state, validateStart: { true })
    }

    private func commandResult(
        _ state: NativeVpnCommandState, validateStart: () -> Bool
    ) async -> NativeVpnCommandResult {
        guard validateStart() else { return cancelledStartResult }
        let permission = await queryPlatformPermission()
        guard validateStart() else { return cancelledStartResult }
        switch state {
        case .success:
            do {
                let status = try await readVpnStatus()
                guard validateStart() else { return cancelledStartResult }
                let session = sessionInfo(for: status)
                return NativeVpnCommandResult(
                    state: .success,
                    status: status,
                    permission: permission,
                    message: nil,
                    sessionId: session.sessionId,
                    connectedAtMilliseconds: session.connectedAtMilliseconds
                )
            } catch {
                return NativeVpnCommandResult(
                    state: .failed,
                    permission: permission,
                    message: error.localizedDescription
                )
            }
        case .waitingForPlatformPermission:
            return NativeVpnCommandResult(
                state: .waitingForPlatformPermission,
                permission: permission,
                message: nil
            )
        case .failed:
            if permission.state == .awaitingUserApproval || permission.state == .notDetermined {
                return NativeVpnCommandResult(
                    state: .waitingForPlatformPermission,
                    permission: permission,
                    message: nil
                )
            }
            return NativeVpnCommandResult(
                state: .failed,
                permission: permission,
                message: lastCommandError ?? permission.message
            )
        }
    }

    func startVpn() async -> NativeVpnCommandResult {
        #if os(iOS)
        do { try requireStartAllowed() }
        catch { return NativeVpnCommandResult(state: .failed, message: error.localizedDescription) }
        if stopTask != nil { return NativeVpnCommandResult(state: .failed, message: "The VPN is still stopping.") }
        if let active = activeStartGeneration, startAdmission.isCurrent(active) {
            return NativeVpnCommandResult(state: .success, status: .connecting)
        }
        #if !targetEnvironment(simulator)
        if vpn?.connection.status == .connected {
            let session = sessionInfo(for: .connected)
            return NativeVpnCommandResult(
                state: .success,
                status: .connected,
                sessionId: session.sessionId,
                connectedAtMilliseconds: session.connectedAtMilliseconds
            )
        }
        if let status = vpn?.connection.status, [.connecting, .reasserting].contains(status) {
            return NativeVpnCommandResult(state: .success, status: .connecting)
        }
        #endif
        let generation: UInt64? = startAdmission.begin()
        #else
        let generation: UInt64? = nil
        #endif
        return await startVpn(request: StartVpnRequest.startModel, generation: generation)
    }

    private func startVpn(
        request: StartVpnRequest?, generation: UInt64?, preparedApnsToken: String? = nil
    ) async -> NativeVpnCommandResult {
        #if os(iOS)
        activeStartGeneration = generation
        #endif
        defer {
            finishStartPreparation(generation)
            #if os(iOS)
            if activeStartGeneration == generation { activeStartGeneration = nil }
            #endif
        }
        do { try request?.requireTunnel() }
        catch { return NativeVpnCommandResult(state: .failed, message: error.localizedDescription) }
        let mutation: UUID
        do {
            try requireProfileMutationAllowed()
            mutation = try removal.beginMutation()
        } catch {
            return NativeVpnCommandResult(state: .failed, message: error.localizedDescription)
        }
        defer { removal.finishMutation(mutation) }
        lastCommandError = nil
        awaitingStart = true
        observedConnecting = false
        disconnectErrorFetch = nil
        guard let request, request.coreInvokeText?.isEmpty == false else {
            awaitingStart = false
            lastCommandError = "Missing Xray run configuration."
            return await commandResult(.failed, startGeneration: generation)
        }
        #if targetEnvironment(simulator)
        guard let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId()) else {
            lastCommandError = VPNError.noGroupContainer.localizedDescription
            runStatusObserver()
            return await commandResult(.failed, startGeneration: generation)
        }
        let state: NativeVpnCommandState
        do {
            try await SimulatorProxy.start(request, at: groupURL.appending(path: StartModelFile))
            try checkStartAdmission(generation)
            state = .success
        } catch {
            guard startIsCurrent(generation) else { return cancelledStartResult }
            YGLog("Simulator proxy start failed: \(error)")
            lastCommandError = error.localizedDescription
            state = .failed
        }
        runStatusObserver()
        return await commandResult(state, startGeneration: generation)
        #else
        #if os(iOS)
        var controlAttempt: AppleWidgetControlAttempt?
        #endif
        do {
            let permission = await queryPlatformPermission()
            try checkStartAdmission(generation)
            switch permission.state {
            case .granted, .notRequired:
                #if os(iOS)
                controlAttempt = AppleWidgetPublisher.beginControlStart()
                #endif
                break
            case .awaitingUserApproval:
                awaitingStart = false
                return await commandResult(.waitingForPlatformPermission, startGeneration: generation)
            default:
                awaitingStart = false
                return await commandResult(.failed, startGeneration: generation)
            }
            if let vpn = vpn {
                if let tun = request.tun {
                    try await saveVpn(vpn: vpn, tun: tun, request: request)
                } else {
                    try await saveVpn(vpn: vpn, tun: TunJson(), request: request)
                }
                try checkStartAdmission(generation)
                if let session = vpn.connection as? NETunnelProviderSession {
                    if Constants.useSystemExtension {
                        try await waitForStatus(
                            session: session, accepted: [.connecting, .connected, .reasserting], timeout: 10
                        ) {
                            try self.checkStartAdmission(generation)
                            try session.startTunnel(options: ["source": "app" as NSString])
                        }
                        try checkStartAdmission(generation)
                        try await syncDatAndStart(session: session)
                        try checkStartAdmission(generation)
                        finishStartPreparation(generation)
                        try await waitForStatus(session: session, accepted: [.connected], timeout: 30)
                    } else {
                        try await waitForStatus(session: session, accepted: [.connected], timeout: 30) {
                            try self.checkStartAdmission(generation)
                            var options: [String: NSObject] = [:]
                            if let preparedApnsToken {
                                options[ApnsPresetStartGate.preparedTokenOption] = preparedApnsToken as NSString
                            }
                            #if os(iOS)
                            if let controlAttempt {
                                options[AppleWidgetPublisher.controlAttemptOption] = controlAttempt.uuidString as NSString
                            }
                            #endif
                            try session.startTunnel(options: options.isEmpty ? nil : options)
                            self.finishStartPreparation(generation)
                        }
                    }
                    try checkStartAdmission(generation)
                    return await commandResult(.success, startGeneration: generation)
                }
            }
            throw VPNError.sessionNotReady
        } catch {
            guard startIsCurrent(generation) else { return cancelledStartResult }
            YGLog(error.localizedDescription)
            _ = try? await readStatus()
            guard startIsCurrent(generation) else { return cancelledStartResult }
            if lastCommandError == nil { lastCommandError = error.localizedDescription }
            let result = await commandResult(.failed, startGeneration: generation)
            #if os(iOS)
            if let controlAttempt, result.state == .failed, startIsCurrent(generation) {
                switch error {
                case is CancellationError, VPNError.statusTimeout:
                    break
                default:
                    AppleWidgetPublisher.publishFailure(.vpnService, for: controlAttempt)
                }
            }
            #endif
            return result
        }
        #endif
    }

    func stopVpn() async -> NativeVpnCommandResult {
        if removal.isRemoving {
            return NativeVpnCommandResult(state: .failed, message: AppleVpnRemovalError.inProgress.localizedDescription)
        }
        #if os(iOS)
        let tokens = startAdmission.invalidate()
        AppleWidgetActionInbox.shared.recordNativeStop(invalidatedPreparations: tokens)
        AppleWidgetPublisher.clearControlFailure()
        #endif
        if let stopTask { return await stopTask.value }
        let task = Task { @MainActor in await self.stopVpnCommand() }
        stopTask = task
        let result = await task.value
        stopTask = nil
        return result
    }

    private func stopVpnCommand() async -> NativeVpnCommandResult {
        #if os(iOS)
        await startAdmission.waitForPreparation()
        #endif
        lastCommandError = nil
        awaitingStart = false
        disconnectErrorFetch = nil
        #if targetEnvironment(simulator)
        let state: NativeVpnCommandState
        do {
            try await SimulatorProxy.stop()
            state = .success
        } catch {
            YGLog("Simulator proxy stop failed: \(error)")
            lastCommandError = error.localizedDescription
            state = .failed
        }
        runStatusObserver()
        return await commandResult(state)
        #else
        do {
            vpn = try await findVpn()
        } catch {
            lastCommandError = error.localizedDescription
            return await commandResult(.failed)
        }
        guard let vpn = vpn else {
            #if os(iOS)
            AppleWidgetPublisher.publish(.disconnected)
            #endif
            runStatusObserver()
            return NativeVpnCommandResult(state: .success, status: .disconnected)
        }
        do {
            try await stopProfile(vpn)
            runStatusObserver()
            return await commandResult(.success)
        } catch {
            lastCommandError = error.localizedDescription
            return await commandResult(.failed)
        }
        #endif
    }

    private func stopProfile(_ manager: NETunnelProviderManager) async throws {
        if manager.isOnDemandEnabled || manager.onDemandRules != nil {
            manager.isOnDemandEnabled = false
            manager.onDemandRules = nil
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
        }
        guard let session = manager.connection as? NETunnelProviderSession else {
            throw VPNError.sessionNotReady
        }
        if session.status == .disconnecting {
            try await waitForStatus(session: session, accepted: [.disconnected, .invalid], timeout: 15)
        } else if session.status != .disconnected && session.status != .invalid {
            try await waitForStatus(session: session, accepted: [.disconnected, .invalid], timeout: 15) {
                session.stopTunnel()
            }
        }
    }

    private func saveVpn(vpn: NETunnelProviderManager, tun: TunJson, request: StartVpnRequest? = nil) async throws {
        try request?.requireTunnel()
        try requireProfileMutationAllowed()
        vpn.isEnabled = true
        if let conf = vpn.protocolConfiguration as? NETunnelProviderProtocol {
            applyAppleNetworkRouting(conf, tun: tun)
            if let request {
                var providerConfig = conf.providerConfiguration ?? [:]
                let encodedRequest: Data
                if Constants.useSystemExtension {
                    let rewritten = rewriteRequestForExtension(request)
                    encodedRequest = try JsonTool.encode(rewritten)
                } else {
                    encodedRequest = try JsonTool.encode(request)
                }
                providerConfig["request"] = encodedRequest
                conf.providerConfiguration = providerConfig
            }
        }
        if let onDemandEnabled = tun.onDemandEnabled, onDemandEnabled {
            if let rules = tun.onDemandRules, !rules.isEmpty {
                let onDemandRules = convertRules(rules)
                if onDemandRules.isEmpty {
                    vpn.isOnDemandEnabled = false
                    vpn.onDemandRules = nil
                } else {
                    vpn.isOnDemandEnabled = true
                    vpn.onDemandRules = onDemandRules
                }
            } else {
                vpn.isOnDemandEnabled = true
                vpn.onDemandRules = [NEOnDemandRuleConnect()]
            }
        } else {
            vpn.isOnDemandEnabled = false
            vpn.onDemandRules = nil
        }
        vpn.protocolConfiguration?.disconnectOnSleep = false
        try await vpn.saveToPreferences()
        try await vpn.loadFromPreferences()
    }

    private func applyAppleNetworkRouting(_ conf: NETunnelProviderProtocol, tun: TunJson) {
        conf.includeAllNetworks = tun.includeAllNetworks ?? false
        conf.excludeLocalNetworks = tun.excludeLocalNetworks ?? true
        if #available(macOS 13.3, iOS 16.4, *) {
            conf.excludeCellularServices = tun.excludeCellularServices ?? true
            conf.excludeAPNs = tun.excludeAPNs ?? true
        }
        if #available(macOS 14.4, iOS 17.4, *) {
            conf.excludeDeviceCommunication = tun.excludeDeviceCommunication ?? true
        }
    }

    private func convertRules(_ rules: [OnDemandRule]) -> [NEOnDemandRule] {
        var onDemandRules: [NEOnDemandRule] = []
        for rule in rules {
            if let onDemandRule = convertRule(rule) {
                onDemandRules.append(onDemandRule)
            }
        }
        return onDemandRules
    }

    private func convertRule(_ rule: OnDemandRule) -> NEOnDemandRule? {
        guard let mode = rule.mode else { return nil }
        let onDemandRule: NEOnDemandRule
        switch mode {
        case .connect:
            onDemandRule = NEOnDemandRuleConnect()
        case .disconnect:
            onDemandRule = NEOnDemandRuleDisconnect()
        case .ignore:
            onDemandRule = NEOnDemandRuleIgnore()
        }
        return fillOnDemandRule(onDemandRule, rule) ? onDemandRule : nil
    }

    private func fillOnDemandRule(_ onDemandRule: NEOnDemandRule, _ rule: OnDemandRule) -> Bool {
        guard let interfaceType = rule.interfaceType,
              let interfaceTypeMatch = convertInterfaceType(interfaceType) else {
            return false
        }
        onDemandRule.interfaceTypeMatch = interfaceTypeMatch
        if interfaceTypeMatch == .wiFi {
            if let ssid = rule.ssid, !ssid.isEmpty {
                onDemandRule.ssidMatch = ssid
            }
        }
        return true
    }

    private func convertInterfaceType(_ interfaceType: OnDemandRuleInterfaceType) -> NEOnDemandRuleInterfaceType? {
        switch interfaceType {
        case .any:
            return .any
        case .wifi:
            return .wiFi
        #if os(macOS)
        case .ethernet:
            return .ethernet
        case .cellular:
            return nil
        #else
        case .cellular:
            return .cellular
        case .ethernet:
            return nil
        #endif
        }
    }

    // MARK: - System Extension path rewriting + XPC dat sync

    private func pathMapping() -> (user: String, ext: String)? {
        guard let userGroup = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId()),
              let extGroup = extensionGroupContainerURL()
        else {
            return nil
        }
        var u = userGroup.path(percentEncoded: false)
        var e = extGroup.path(percentEncoded: false)
        while u.hasSuffix("/") {
            u.removeLast()
        }
        while e.hasSuffix("/") {
            e.removeLast()
        }
        if u == e { return nil }
        return (u, e)
    }

    private func rewriteRequestForExtension(_ request: StartVpnRequest) -> StartVpnRequest {
        guard let mapping = pathMapping() else { return request }
        var newRequest = request
        if let text = request.coreInvokeText,
           var invoke = try? LibXrayInvokeRequest.fromText(text),
           var payload = invoke.payload,
           let xrayJson = payload.xrayJson {
            payload.xrayJson = xrayJson.replacingOccurrences(
                of: mapping.user,
                with: mapping.ext
            )
            invoke.payload = payload
            if let rewritten = try? invoke.toText() {
                newRequest.coreInvokeText = rewritten
            }
        }
        return newRequest
    }

    private func syncDatAndStart(session: NETunnelProviderSession) async throws {
        guard let userGroup = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId()) else {
            throw VPNError.routingDataSyncFailed
        }
        let directory = userGroup.appending(path: "dat")
        guard let local = try DatFileTransfer.manifest(in: directory) else {
            throw VPNError.routingDataSyncFailed
        }

        let remote: [String: Int64]?
        let listResp = try await sendTunnelRequest(session: session, .listDat, timeoutSeconds: 10)
        if case let .datManifest(m) = listResp {
            remote = m
        } else {
            throw VPNError.routingDataSyncFailed
        }

        if DatFileTransfer.needsSync(local: local, remote: remote) {
            YGLog("dat manifest mismatch, syncing \(local.count) files")
            guard case .ok = try await sendTunnelRequest(session: session, .clearDat, timeoutSeconds: 10) else {
                throw VPNError.routingDataSyncFailed
            }
            for (name, mtime) in local {
                let content = try DatFileTransfer.read(name: name, in: directory)
                guard case .ok = try await sendTunnelRequest(session: session, .putDat(name: name, content: content, mtimeMs: mtime), timeoutSeconds: 10) else {
                    throw VPNError.routingDataSyncFailed
                }
            }
            guard case .ok = try await sendTunnelRequest(session: session, .commitDatFiles(expected: local), timeoutSeconds: 10) else {
                throw VPNError.routingDataSyncFailed
            }
        } else {
            YGLog("dat manifest in sync")
        }

        guard case .ok = try await sendTunnelRequest(session: session, .startXray, timeoutSeconds: 10) else {
            throw VPNError.routingDataSyncFailed
        }
    }

    private func sendTunnelRequest(
        session: NETunnelProviderSession,
        _ request: TunnelRequest,
        timeoutSeconds: UInt64? = nil
    ) async throws -> TunnelResponse {
        let data = try TunnelMessageCoder.encode(request)
        return try await withCheckedThrowingContinuation { continuation in
            let pending = PendingTunnelResponse(continuation)
            let timeout = timeoutSeconds.map { seconds in
                Task { @MainActor in
                    do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
                    catch { return }
                    pending.resolve(.failure(RuntimeStateError.timeout))
                }
            }
            do {
                try session.sendProviderMessage(data) { response in
                    Task { @MainActor in
                        timeout?.cancel()
                        guard let response else {
                            pending.resolve(.failure(RuntimeStateError.unavailable))
                            return
                        }
                        do {
                            let decoded = try TunnelMessageCoder.decode(TunnelResponse.self, from: response)
                            pending.resolve(.success(decoded))
                        } catch {
                            pending.resolve(.failure(RuntimeStateError.invalid))
                        }
                    }
                }
            } catch {
                timeout?.cancel()
                pending.resolve(.failure(RuntimeStateError.unavailable))
            }
        }
    }

}

@MainActor
private final class PendingTunnelResponse {
    private var continuation: CheckedContinuation<TunnelResponse, Error>?

    init(_ continuation: CheckedContinuation<TunnelResponse, Error>) {
        self.continuation = continuation
    }

    func resolve(_ result: Result<TunnelResponse, Error>) {
        let pending = continuation
        continuation = nil
        pending?.resume(with: result)
    }
}
