import Foundation
#if os(iOS)
import Flutter
#elseif os(macOS)
import FlutterMacOS
#else
#error("Unsupported platform.")
#endif

@MainActor
class AppFlutterApi {
    private let flutterApi: BridgeFlutterApi
    init(binaryMessenger: FlutterBinaryMessenger) {
        self.flutterApi = BridgeFlutterApi(binaryMessenger: binaryMessenger)
        VPNManager.shared.registerStatusObserver(vpnStatusChanged)
    }

    deinit {
        Task {
            await VPNManager.shared.unregisterStatusObserver()
        }
    }

    func vpnStatusChanged() async throws {
        #if os(macOS)
        if DesktopProxyHost.shared.isActive { return }
        #endif
        let status = try await VPNManager.shared.readVpnStatus()
        flutterApi.vpnStatusChanged(status: status) { _ in }
    }

    #if os(iOS)
    func appleWidgetActionAvailable() {
        flutterApi.appleWidgetActionAvailable { _ in }
    }
    #endif

    #if os(macOS)
    func desktopProxyStatusChanged(_ status: VpnStatus) {
        flutterApi.vpnStatusChanged(status: status) { _ in }
    }

    func openSettings() {
        // Setup or startup can still be registering the Dart receiver. This
        // navigation command is intentionally not queued or retried.
        flutterApi.openSettings { _ in }
    }

    #if SYSTEM_EXTENSION
    func macosAppUpdateStateChanged(_ state: NativeAppUpdateState) {
        flutterApi.macosAppUpdateStateChanged(state: state) { _ in }
    }
    #endif
    #endif
}
