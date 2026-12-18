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
    var isTerminationDeferred: () -> Bool = { false }
    var terminationCheckDelay: TimeInterval = 2.0

    private static let terminationCanceledMessage =
        "Unable to quit OneXray to install the update. Disconnect the active proxy and try again."

    private var updater: SPUUpdater?
    private(set) var state = NativeAppUpdateState(stage: .idle)

    private var activeCancellation: (() -> Void)?
    private var pendingInstallReply: ((SPUUserUpdateChoice) -> Void)?
    private var retryTerminationHandler: (() -> Void)?
    private var terminationWatchdogTask: Task<Void, Never>?
    private var willTerminateObserver: NSObjectProtocol?
    private var pendingCancellation = false
    private var terminationCanceled = false
    private var currentVersion: String?
    private var expectedDownloadBytes: UInt64 = 0
    private var receivedDownloadBytes: UInt64 = 0
    private var lastReportedProgress: Double = -1
    private var lastProgressTimestamp: TimeInterval = 0

    private override init() {
        super.init()
        willTerminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cancelTerminationWatchdog()
            }
        }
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
        pendingCancellation = false
        if state.stage == .readyToRestart && (pendingInstallReply != nil || retryTerminationHandler != nil) {
            publish(state)
            return
        }
        if updater.sessionInProgress {
            if state.stage == .idle {
                publish(NativeAppUpdateState(stage: .extracting, version: currentVersion))
            } else {
                publish(state)
            }
            return
        }
        publish(NativeAppUpdateState(stage: .checking))
        updater.checkForUpdates()
    }

    func installAndRelaunch() throws {
        if let reply = pendingInstallReply {
            pendingInstallReply = nil
            terminationCanceled = false
            publish(NativeAppUpdateState(stage: .installing, version: currentVersion, progress: 1.0))
            reply(.install)
            return
        }
        if let retry = retryTerminationHandler {
            terminationCanceled = false
            publish(NativeAppUpdateState(stage: .installing, version: currentVersion, progress: 1.0))
            scheduleTerminationWatchdog()
            retry()
            return
        }
        throw MacOSAppUpdaterError.notReady
    }

    func handleApplicationTerminationCanceled() {
        if retryTerminationHandler != nil {
            publishTerminationCanceled()
        } else if state.stage == .installing {
            terminationCanceled = true
        }
    }

    func cancelPendingUpdate() {
        cancelTerminationWatchdog()
        let hadInstallOrRetry = pendingInstallReply != nil || retryTerminationHandler != nil
        if let cancel = activeCancellation {
            activeCancellation = nil
            cancel()
        }
        if let reply = pendingInstallReply {
            pendingInstallReply = nil
            reply(.skip)
        }
        // Sparkle exposes no cancellation block during extraction or between callbacks;
        // remember cancellation so the next driver callback skips/cancels immediately.
        let inActiveSession =
            (updater?.sessionInProgress ?? false) ||
            state.stage == .checking ||
            state.stage == .downloading ||
            state.stage == .extracting
        pendingCancellation = !hadInstallOrRetry && inActiveSession
        retryTerminationHandler = nil
        terminationCanceled = false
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

    private func publishTerminationCanceled() {
        cancelTerminationWatchdog()
        terminationCanceled = false
        publish(
            NativeAppUpdateState(
                stage: .readyToRestart,
                version: currentVersion,
                progress: 1.0,
                message: Self.terminationCanceledMessage
            )
        )
    }

    private func cancelTerminationWatchdog() {
        terminationWatchdogTask?.cancel()
        terminationWatchdogTask = nil
    }

    private func scheduleTerminationWatchdog() {
        cancelTerminationWatchdog()
        let delay = max(0.01, terminationCheckDelay)
        terminationWatchdogTask = Task { @MainActor [weak self] in
            let nanos = UInt64(delay * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            guard self.state.stage == .installing, self.retryTerminationHandler != nil else { return }
            if self.isTerminationDeferred() {
                self.scheduleTerminationWatchdog()
                return
            }
            self.publishTerminationCanceled()
        }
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
        if pendingCancellation {
            pendingCancellation = false
            cancellation()
            return
        }
        activeCancellation = cancellation
        publish(NativeAppUpdateState(stage: .checking))
    }

    func showUpdateFound(
        with appcastItem: SUAppcastItem,
        state updateState: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        activeCancellation = nil
        if pendingCancellation {
            pendingCancellation = false
            reply(.skip)
            return
        }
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
        cancelTerminationWatchdog()
        let wasCanceled = pendingCancellation
        pendingCancellation = false
        activeCancellation = nil
        pendingInstallReply = nil
        retryTerminationHandler = nil
        terminationCanceled = false
        acknowledgement()
        guard !wasCanceled else { return }
        publish(NativeAppUpdateState(stage: .upToDate))
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        cancelTerminationWatchdog()
        let wasCanceled = pendingCancellation
        pendingCancellation = false
        activeCancellation = nil
        pendingInstallReply = nil
        retryTerminationHandler = nil
        terminationCanceled = false
        let message = error.localizedDescription
        YGLog("Sparkle updater error: \(message)")
        acknowledgement()
        guard !wasCanceled else { return }
        publish(NativeAppUpdateState(stage: .failed, version: currentVersion, message: message))
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        if pendingCancellation {
            pendingCancellation = false
            cancellation()
            return
        }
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
        guard !pendingCancellation else { return }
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
        guard !pendingCancellation else { return }
        publish(NativeAppUpdateState(stage: .extracting, version: currentVersion, progress: 0.0))
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        guard !pendingCancellation else { return }
        let clamped = max(0.0, min(1.0, progress))
        if shouldEmitProgress(clamped) {
            publish(NativeAppUpdateState(stage: .extracting, version: currentVersion, progress: clamped))
        }
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        activeCancellation = nil
        if pendingCancellation {
            pendingCancellation = false
            reply(.skip)
            return
        }
        pendingInstallReply = reply
        publish(NativeAppUpdateState(stage: .readyToRestart, version: currentVersion, progress: 1.0))
    }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool,
        retryTerminatingApplication: @escaping () -> Void
    ) {
        cancelTerminationWatchdog()
        retryTerminationHandler = applicationTerminated ? nil : retryTerminatingApplication
        if applicationTerminated {
            terminationCanceled = false
            publish(NativeAppUpdateState(stage: .installing, version: currentVersion, progress: 1.0))
            return
        }
        if terminationCanceled {
            publishTerminationCanceled()
            return
        }
        publish(NativeAppUpdateState(stage: .installing, version: currentVersion, progress: 1.0))
        scheduleTerminationWatchdog()
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func showUpdateInFocus() {
        if retryTerminationHandler != nil && state.stage == .installing && !isTerminationDeferred() {
            publishTerminationCanceled()
        }
    }

    func dismissUpdateInstallation() {
        cancelTerminationWatchdog()
        pendingCancellation = false
        activeCancellation = nil
        pendingInstallReply = nil
        retryTerminationHandler = nil
        terminationCanceled = false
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
