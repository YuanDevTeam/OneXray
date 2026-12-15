import 'dart:async';

import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/core/tools/logger.dart';

/// A confirmed change belongs to the provider state in which it was observed.
final class WindowsUplinkChange {
  WindowsUplinkChange.handover(this.snapshotToken)
    : _expectedStatus = VpnStatus.connected;
  WindowsUplinkChange.linkRestored(this.snapshotToken)
    : _expectedStatus = VpnStatus.disconnected;

  final String snapshotToken;
  final VpnStatus _expectedStatus;
  bool _cancelled = false;

  bool canRestart(String? token, VpnStatus status) =>
      !_cancelled && token == snapshotToken && status == _expectedStatus;

  void cancel() => _cancelled = true;
}

class AppFlutterApi extends BridgeFlutterApi {
  static final AppFlutterApi _singleton = AppFlutterApi._internal();

  factory AppFlutterApi() => _singleton;

  AppFlutterApi._internal();

  final windowsUplinkChanged = StreamController<WindowsUplinkChange>.broadcast(
    sync: true,
  );
  final vpnStatusController = StreamController<VpnStatus>.broadcast();
  final openSettingsController = StreamController<void>.broadcast(sync: true);
  final appleWidgetActions = StreamController<void>.broadcast(sync: true);
  final macosAppUpdateStateController =
      StreamController<NativeAppUpdateState>.broadcast();
  VpnStatus? _lastLoggedVpnStatus;

  @override
  Future<void> vpnStatusChanged(VpnStatus status) async {
    if (_lastLoggedVpnStatus != status) {
      ygLogger("vpnStatusChanged ${status.name}");
      _lastLoggedVpnStatus = status;
    }
    vpnStatusController.add(status);
  }

  @override
  Future<void> appleWidgetActionAvailable() async {
    appleWidgetActions.add(null);
  }

  @override
  Future<void> openSettings() async {
    openSettingsController.add(null);
  }

  @override
  Future<void> macosAppUpdateStateChanged(NativeAppUpdateState state) async {
    macosAppUpdateStateController.add(state);
  }
}
