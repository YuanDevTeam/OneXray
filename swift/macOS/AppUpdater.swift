#if SYSTEM_EXTENSION && canImport(Sparkle)
import Cocoa
import Foundation
import Sparkle

/// Headless Sparkle 2 driver for macOS SE (Developer ID + App Sandbox).
/// Automatically downloads and verifies updates using Sparkle's EdDSA + code-signing
/// pipeline, then reports state back to Flutter so the user chooses when to restart.
@MainActor
final class MacOSAppUpdater: NSObject, SPUUserDriver, SPUUpdaterDelegate {
    static let shared = MacOSAppUpdater()

    var onStateChanged: ((NativeAppUpdateState) -> Void)?

    private var updater: SPUUpdater?
    private(set) var state = NativeAppUpdateState(stage: .idle)

    private var activeCancellation: (() -> Void)?
    private var pendingInstallReply: ((SPUUserUpdateChoice) -> Void)?
    private var retryTerminationHandler: (() -> Void)?
    private var currentVersion: String?
    private var expectedDownloadBytes: UInt64 = 0
    private var receivedDownloadBytes: UInt64 = 0
    private var lastReportedProgress: Double = -1
    private var lastProgressTimestamp: TimeInterval = 0

    private override init() {
        super.init()
        configureIfReady()
    }

    var isSupported: Bool {
        configureIfReady()
        return updater != nil
    }

    private func configureIfReady() {
        guard updater == nil else { return }
        guard Self.hasValidPublicKey else {
            YGLog("Sparkle updater disabled: SUPublicEDKey is missing or invalid.")
            return
        }
        guard Self.hasValidFeedURL else {
            YGLog("Sparkle updater disabled: SUFeedURL is missing or invalid.")
            return
        }

        let instance = SPUUpdater(
            hostBundle: Bundle.main,
            applicationBundle: Bundle.main,
            userDriver: self,
            delegate: self
        )
        instance.automaticallyChecksForUpdates = false
        instance.automaticallyDownloadsUpdates = false
        instance.sendsSystemProfile = false

        do {
            try instance.start()
            updater = instance
        } catch {
            YGLog("Sparkle updater failed to start: \(error.localizedDescription)")
        }
    }

    private static var hasValidPublicKey: Bool {
        guard let rawKey = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String else {
            return false
        }
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let decoded = Data(base64Encoded: trimmed) else {
            return false
        }
        return decoded.count == 32
    }

    private static var hasValidFeedURL: Bool {
        guard let rawURL = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https",
              !(url.host ?? "").isEmpty else {
            return false
        }
        return true
    }

    func startUpdate() throws {
        configureIfReady()
        guard let updater else {
            throw MacOSAppUpdaterError.unavailable
        }
        if state.stage == .readyToRestart && pendingInstallReply != nil {
            publish(state)
            return
        }
        if updater.sessionInProgress {
            publish(state)
            return
        }
        publish(NativeAppUpdateState(stage: .checking))
        updater.checkForUpdates()
    }

    func installAndRelaunch() throws {
        if let reply = pendingInstallReply {
            pendingInstallReply = nil
            publish(NativeAppUpdateState(stage: .installing, version: currentVersion, progress: 1.0))
            reply(.install)
            return
        }
        if let retry = retryTerminationHandler {
            retry()
            return
        }
        throw MacOSAppUpdaterError.notReady
    }

    func cancelPendingUpdate() {
        if let cancel = activeCancellation {
            activeCancellation = nil
            cancel()
        }
        if let reply = pendingInstallReply {
            pendingInstallReply = nil
            reply(.skip)
        }
        retryTerminationHandler = nil
        currentVersion = nil
        expectedDownloadBytes = 0
        receivedDownloadBytes = 0
        lastReportedProgress = -1
        publish(NativeAppUpdateState(stage: .idle))
    }

    private func publish(_ next: NativeAppUpdateState) {
        state = next
        onStateChanged?(next)
    }

    private func shouldEmitProgress(_ progress: Double?) -> Bool {
        guard let progress else { return true }
        let now = ProcessInfo.processInfo.systemUptime
        if lastReportedProgress < 0 ||
            progress >= 1.0 ||
            abs(progress - lastReportedProgress) >= 0.02 ||
            (now - lastProgressTimestamp) >= 0.25 {
            lastReportedProgress = progress
            lastProgressTimestamp = now
            return true
        }
        return false
    }

    // MARK: - SPUUpdaterDelegate

    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool {
        return false
    }

    // MARK: - SPUUserDriver

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        activeCancellation = cancellation
        publish(NativeAppUpdateState(stage: .checking))
    }

    func showUpdateFound(
        with appcastItem: SUAppcastItem,
        state updateState: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        activeCancellation = nil
        currentVersion = appcastItem.displayVersionString

        switch updateState.stage {
        case .notDownloaded, .downloaded:
            expectedDownloadBytes = 0
            receivedDownloadBytes = 0
            lastReportedProgress = -1
            publish(NativeAppUpdateState(stage: .downloading, version: currentVersion, progress: 0.0))
            reply(.install)
        case .installing:
            pendingInstallReply = reply
            publish(NativeAppUpdateState(stage: .readyToRestart, version: currentVersion, progress: 1.0))
        @unknown default:
            reply(.dismiss)
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        // Release notes are displayed by Flutter from the GitHub release body.
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {
        // Release notes are displayed by Flutter from the GitHub release body.
    }

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        activeCancellation = nil
        pendingInstallReply = nil
        retryTerminationHandler = nil
        acknowledgement()
        publish(NativeAppUpdateState(stage: .upToDate))
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        activeCancellation = nil
        pendingInstallReply = nil
        retryTerminationHandler = nil
        let message = error.localizedDescription
        YGLog("Sparkle updater error: \(message)")
        acknowledgement()
        publish(NativeAppUpdateState(stage: .failed, version: currentVersion, message: message))
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        activeCancellation = cancellation
        expectedDownloadBytes = 0
        receivedDownloadBytes = 0
        lastReportedProgress = -1
        publish(NativeAppUpdateState(stage: .downloading, version: currentVersion, progress: 0.0))
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        expectedDownloadBytes = expectedContentLength
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        receivedDownloadBytes &+= length
        let progress: Double?
        if expectedDownloadBytes > 0 {
            progress = min(1.0, Double(receivedDownloadBytes) / Double(expectedDownloadBytes))
        } else {
            progress = nil
        }
        if shouldEmitProgress(progress) {
            publish(NativeAppUpdateState(stage: .downloading, version: currentVersion, progress: progress))
        }
    }

    func showDownloadDidStartExtractingUpdate() {
        activeCancellation = nil
        lastReportedProgress = -1
        publish(NativeAppUpdateState(stage: .extracting, version: currentVersion, progress: 0.0))
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        let clamped = max(0.0, min(1.0, progress))
        if shouldEmitProgress(clamped) {
            publish(NativeAppUpdateState(stage: .extracting, version: currentVersion, progress: clamped))
        }
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        activeCancellation = nil
        pendingInstallReply = reply
        publish(NativeAppUpdateState(stage: .readyToRestart, version: currentVersion, progress: 1.0))
    }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool,
        retryTerminatingApplication: @escaping () -> Void
    ) {
        retryTerminationHandler = applicationTerminated ? nil : retryTerminatingApplication
        publish(NativeAppUpdateState(stage: .installing, version: currentVersion, progress: 1.0))
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        activeCancellation = nil
        pendingInstallReply = nil
        retryTerminationHandler = nil
        switch state.stage {
        case .checking, .downloading, .extracting, .readyToRestart, .installing:
            publish(NativeAppUpdateState(stage: .idle))
        case .idle, .upToDate, .failed:
            break
        }
    }
}

enum MacOSAppUpdaterError: LocalizedError {
    case unavailable
    case notReady

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "Automatic updates are not configured for this build."
        case .notReady:
            return "No downloaded update is ready to install."
        }
    }
}

@MainActor
final class MacOSAppUpdaterHostApi: @preconcurrency MacOSAppUpdateHostApi {
    private let flutterApi: AppFlutterApi

    init(flutterApi: AppFlutterApi) {
        self.flutterApi = flutterApi
        MacOSAppUpdater.shared.onStateChanged = { [weak flutterApi] state in
            flutterApi?.macosAppUpdateStateChanged(state)
        }
    }

    func isSupported(completion: @escaping (Result<Bool, any Error>) -> Void) {
        completion(.success(MacOSAppUpdater.shared.isSupported))
    }

    func readState(completion: @escaping (Result<NativeAppUpdateState, any Error>) -> Void) {
        completion(.success(MacOSAppUpdater.shared.state))
    }

    func startUpdate(completion: @escaping (Result<Void, any Error>) -> Void) {
        do {
            try MacOSAppUpdater.shared.startUpdate()
            completion(.success(()))
        } catch {
            completion(.failure(error))
        }
    }

    func installAndRelaunch(completion: @escaping (Result<Void, any Error>) -> Void) {
        do {
            try MacOSAppUpdater.shared.installAndRelaunch()
            completion(.success(()))
        } catch {
            completion(.failure(error))
        }
    }

    func cancelPendingUpdate(completion: @escaping (Result<Void, any Error>) -> Void) {
        MacOSAppUpdater.shared.cancelPendingUpdate()
        completion(.success(()))
    }
}
#endif
