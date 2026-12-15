import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/core/pigeon/messages.g.dart',
    dartOptions: DartOptions(),
    kotlinOut:
        'android/app/src/main/kotlin/net/yuandev/onexray/pigeon/Messages.g.kt',
    kotlinOptions: KotlinOptions(package: "net.yuandev.onexray.pigeon"),
    swiftOut: 'swift/App/pigeon/Messages.g.swift',
    swiftOptions: SwiftOptions(),
    dartPackageName: 'onexray',
  ),
)
@HostApi()
abstract class BridgeHostApi {
  @asyncCallback
  String getTunFilesDir();

  @asyncCallback
  NativeVpnCommandResult readVpnStatus();

  @asyncCallback
  NativeVpnCommandResult startVpn();

  @asyncCallback
  NativeVpnCommandResult stopVpn();

  @asyncCallback
  String invoke(String requestJson);

  //platform======================
  @asyncCallback
  PlatformPermissionResult queryPlatformPermission();

  @asyncCallback
  PlatformPermissionResult requestPlatformPermission();

  @asyncCallback
  AppleVpnRemovalResult removeAppleVpn();

  //android=======================

  @asyncCallback
  List<AndroidAppInfo> getInstalledApps();

  @asyncCallback
  Uint8List? getAppIcon(String packageName);

  //macOS======================
  @asyncCallback
  bool useSystemExtension();

  @asyncCallback
  AppleVpnCapabilities appleVpnCapabilities();

  @asyncCallback
  NativeLaunchAtLoginResult queryLaunchAtLogin();

  @asyncCallback
  NativeLaunchAtLoginResult setLaunchAtLogin(bool enabled);

  @asyncCallback
  bool openLaunchAtLoginSettings();

  //Apple app icon======================
  @asyncCallback
  bool setAppIcon(String appIcon);

  @asyncCallback
  String getCurrentAppIcon();
}

enum VpnStatus { disconnecting, disconnected, connecting, connected }

/// macOS local proxy runtime; this does not create a VPN configuration.
@HostApi()
abstract class BridgeDesktopProxyApi {
  @asyncCallback
  NativeVpnCommandResult startProxy(String requestJson);

  @asyncCallback
  NativeVpnCommandResult stopProxy();

  @asyncCallback
  NativeVpnCommandResult readProxyStatus();
}

enum NativeAppUpdateStage {
  idle,
  checking,
  downloading,
  extracting,
  readyToRestart,
  installing,
  upToDate,
  failed,
}

class NativeAppUpdateState {
  NativeAppUpdateState({
    required this.stage,
    this.version,
    this.progress,
    this.message,
  });

  final NativeAppUpdateStage stage;
  final String? version;
  final double? progress;
  final String? message;
}

/// macOS SE native Sparkle updater; unavailable on Mac App Store builds.
@HostApi()
abstract class MacOSAppUpdateHostApi {
  @asyncCallback
  bool isSupported();

  @asyncCallback
  NativeAppUpdateState readState();

  @asyncCallback
  void startUpdate();

  @asyncCallback
  void installAndRelaunch();

  @asyncCallback
  void cancelPendingUpdate();
}

@HostApi()
abstract class AppleWidgetHostApi {
  @asyncCallback
  String? takeAction();

  @asyncCallback
  void setLanguage(String languageCode);

  @asyncCallback
  String beginPreparation();

  @asyncCallback
  void finishPreparation(String token);

  @asyncCallback
  NativeVpnCommandResult startPreparedVpn(String token, String requestJson);

  @asyncCallback
  void setStartBlocked(bool blocked);
}

class AndroidAutomationSettings {
  AndroidAutomationSettings({required this.enabled, this.token});
  final bool enabled;
  final String? token;
}

@HostApi()
abstract class AndroidAutomationHostApi {
  @asyncCallback
  AndroidAutomationSettings read();

  @asyncCallback
  AndroidAutomationSettings setEnabled(bool enabled);

  @asyncCallback
  AndroidAutomationSettings resetToken();

  @asyncCallback
  void setStartBlocked(bool blocked);

  @asyncCallback
  void clear();
}

class BackupLocation {
  BackupLocation({required this.identifier, required this.label});
  final String identifier;
  final String label;
}

@HostApi()
abstract class FileExportHostApi {
  @asyncCallback
  bool saveFile(String path, String name);
}

@HostApi()
abstract class BackupHostApi {
  @asyncCallback
  BackupLocation? selectBackupFile(bool create);

  @asyncCallback
  void requireBackupAccess(String identifier);

  @asyncCallback
  void releaseBackupFile(String identifier);
}

@HostApi()
abstract class AppleBackupHostApi {
  @asyncCallback
  bool hasBackupFileContents(String identifier);

  @asyncCallback
  Uint8List readBackupFile(String identifier);

  @asyncCallback
  void writeBackupFile(String identifier, Uint8List bytes);
}

class AppleVpnCapabilities {
  AppleVpnCapabilities({
    required this.serviceExclusions,
    required this.deviceCommunication,
  });
  final bool serviceExclusions;
  final bool deviceCommunication;
}

enum PlatformPermissionKind {
  none,
  androidVpn,
  macosSystemExtension,
  appleVpn,
  androidLocalNetwork,
}

enum PlatformPermissionState {
  notRequired,
  notDetermined,
  awaitingUserApproval,
  granted,
  denied,
  failed,
}

enum NativeVpnCommandState { success, waitingForPlatformPermission, failed }

enum AppleVpnRemovalResult { removed, restartRequired }

enum NativeLaunchAtLoginState {
  enabled,
  disabled,
  requiresApproval,
  unavailable,
  error,
}

class NativeLaunchAtLoginResult {
  NativeLaunchAtLoginResult({required this.state, this.message});

  final NativeLaunchAtLoginState state;
  final String? message;
}

class PlatformPermissionResult {
  PlatformPermissionResult({
    required this.kind,
    required this.state,
    this.message,
  });

  final PlatformPermissionKind kind;
  final PlatformPermissionState state;
  final String? message;
}

class NativeVpnCommandResult {
  NativeVpnCommandResult({
    required this.state,
    this.permission,
    this.message,
    this.status,
    this.sessionId,
    this.connectedAtMilliseconds,
  });

  final NativeVpnCommandState state;
  // Successful status reads and commands supply the confirmed native status.
  // Failures and permission-waiting results may omit it.
  final VpnStatus? status;
  final PlatformPermissionResult? permission;
  final String? message;
  // Identifies this live backend run, including starts that reuse a saved request.
  final String? sessionId;
  // Epoch milliseconds when the native VPN entered connected state, if reported.
  final int? connectedAtMilliseconds;
}

class AndroidAppInfo {
  AndroidAppInfo({required this.name, required this.packageName});

  final String name;
  final String packageName;
}

@FlutterApi()
abstract class BridgeFlutterApi {
  @asyncCallback
  void appleWidgetActionAvailable();

  @asyncCallback
  void vpnStatusChanged(VpnStatus status);

  @asyncCallback
  void openSettings();

  @asyncCallback
  void macosAppUpdateStateChanged(NativeAppUpdateState state);
}
