import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart' show AppLifecycleListener, VoidCallback;
import 'package:onexray/core/ffi/base_ffi_api.dart';
import 'package:onexray/core/ffi/windows/ffi_api.dart';
import 'package:onexray/core/ffi/windows/core_process.dart';
import 'package:onexray/core/ffi/windows/model.dart';
import 'package:onexray/core/ffi/windows/native_api.dart';
import 'package:onexray/core/ffi/windows/power_notifications.dart';
import 'package:onexray/core/ffi/windows/uplink_notifications.dart';
import 'package:onexray/core/ffi/windows/uplink_watch.dart';
import 'package:onexray/core/ffi/windows/vpn_status_notifications.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/core/pigeon/flutter_api.dart';
import 'package:onexray/core/pigeon/model.dart';
import 'package:onexray/core/pigeon/model_reader.dart';
import 'package:onexray/core/pigeon/model_writer.dart';
import 'package:onexray/core/tools/logger.dart';

class WindowsMsixFfiApi extends WindowsFfiApi {
  WindowsMsixFfiApi({
    WindowsNativeApi? native,
    WindowsCoreProcess? coreProcess,
    Future<StartVpnRequest> Function()? readRequest,
    Future<void> Function(VpnStatus)? notify,
    void Function(Object)? notifyError,
    this._readUplink,
    void Function(WindowsUplinkChange)? uplinkChanged,
    this._subscribeUplink = listenWindowsUplinkChanges,
    this._statusNotifications = windowsVpnStatusNotifications,
    this._powerNotifications = windowsPowerNotifications,
    this.now,
    this.confirmInterval = const Duration(milliseconds: 200),
    this.startTimeout = const Duration(seconds: 30),
    this.stopTimeout = const Duration(seconds: 15),
  }) : _native = native ?? WindowsNativeApi(),
       _coreProcess = coreProcess ?? WindowsCoreProcess(),
       _readRequest = readRequest ?? StartVpnRequestReader.readFromStartFile,
       _notify = notify ?? AppFlutterApi().vpnStatusChanged,
       _uplinkChanged =
           uplinkChanged ?? AppFlutterApi().windowsUplinkChanged.add,
       _notifyError =
           notifyError ?? AppFlutterApi().vpnStatusController.addError,
       super.base();

  static const _coreRelativePath = 'OneXrayCore.exe';

  final WindowsNativeApi _native;
  final WindowsCoreProcess _coreProcess;
  final Future<StartVpnRequest> Function() _readRequest;
  final Future<void> Function(VpnStatus) _notify;
  final void Function(Object) _notifyError;
  final Duration confirmInterval, startTimeout, stopTimeout;
  final Future<String> Function()? _readUplink;
  final void Function(WindowsUplinkChange) _uplinkChanged;
  final VoidCallback Function(VoidCallback) _subscribeUplink;
  final Stream<void> Function(String) _statusNotifications;
  final Stream<WindowsPowerEvent> Function() _powerNotifications;
  final DateTime Function()? now;
  late final _uplink = WindowsVpnUplinkWatch(_requestUplinkSample, now: now);
  VoidCallback? _unsubscribeUplink;
  StreamSubscription<void>? _statusSubscription;
  StreamSubscription<WindowsPowerEvent>? _powerSubscription;
  AppLifecycleListener? _lifecycle;
  Timer? _eventWindow, _statusSettlement, _registrationRetry, _readRetry;
  WindowsVpnProfileState? _checkedProfile;
  bool _checkPending = false;
  bool _statusPending = false;
  bool _uplinkPending = false;
  int _uplinkGeneration = 0;
  bool _watchSuspended = false;
  WindowsVpnUplinkBaseline? _uplinkBeforeStop;
  String? _migrationRequested;
  Future<void>? _checking;
  bool _commandActive = false;
  VpnStatus? _lastNotified;
  String? _lastConnectedSession;
  String? _packageLocalDataDir;

  @override
  Future<String> getTunFilesDir() async => _packageLocalDataDir ??=
      (await _native.getEnvironment()).packageLocalDataDir;

  @override
  Future<void> ensureRuntime() async {
    await getTunFilesDir();
    await checkRuntimeFiles(const [
      'libXray.dll',
      _coreRelativePath,
      'vole.dll',
      'vole-windows-vpn-host.exe',
      'vole-windows-session-host.exe',
    ]);
  }

  @override
  Future<NativeVpnCommandResult> readVpnStatus() async {
    try {
      final state = await _native.getVpnStatus();
      final status = _status(state.status);
      return commandSuccess(
        status: status,
        sessionId: status == VpnStatus.connected
            ? await _coreSessionId()
            : null,
      );
    } catch (error) {
      ygLogger('read Windows VPN status failed: $error');
      return commandFailed(error.toString());
    }
  }

  // A Windows Settings start can reuse the entire saved provider snapshot.
  Future<String?> _coreSessionId() async {
    try {
      final pids = await _coreProcess.findPids();
      return pids.length == 1
          ? await _coreProcess.sessionId(pids.single)
          : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> observeVpnStatus() async {
    final observer = _lifecycle ??= AppLifecycleListener(
      onResume: () {
        if (_lifecycle != null) {
          _uplink.onSleepTrackingLost();
          unawaited(observeVpnStatus());
        }
      },
    );
    _subscribe(observer);
    await _check(sampleUplink: true, checkSession: true);
  }

  void _subscribe(AppLifecycleListener observer) {
    if (_statusSubscription == null) {
      void subscriptionEnded() {
        if (_lifecycle != observer) return;
        _statusSubscription = null;
        _retryRegistration(observer);
      }

      try {
        _statusSubscription = _statusNotifications(WindowsNativeApi.profileName)
            .listen(
              (_) {
                if (_lifecycle == observer) _onStatusEvent();
              },
              onError: (Object error) {
                ygLogger(
                  'Windows VPN status notifications unavailable: $error',
                );
                subscriptionEnded();
              },
              onDone: subscriptionEnded,
              cancelOnError: true,
            );
      } catch (error) {
        ygLogger('Windows VPN status notifications unavailable: $error');
        _retryRegistration(observer);
      }
    }
    if (_powerSubscription == null) {
      void subscriptionEnded() {
        if (_lifecycle != observer) return;
        _powerSubscription = null;
        if (_uplink.onSleepTrackingLost()) {
          unawaited(_check(sampleUplink: true, checkSession: true));
          _scheduleStatusSettlement();
        }
        _retryRegistration(observer);
      }

      try {
        _powerSubscription = _powerNotifications().listen(
          (event) {
            if (_lifecycle == observer) _onPowerEvent(event);
          },
          onError: (Object error) {
            ygLogger('Windows power notifications unavailable: $error');
            subscriptionEnded();
          },
          onDone: subscriptionEnded,
          cancelOnError: true,
        );
      } catch (error) {
        ygLogger('Windows power notifications unavailable: $error');
        _retryRegistration(observer);
      }
    }
    if (_unsubscribeUplink == null) {
      try {
        _unsubscribeUplink = _subscribeUplink(() {
          if (_lifecycle == observer) _onUplinkEvent();
        });
      } catch (error) {
        ygLogger('Windows uplink notifications unavailable: $error');
        _retryRegistration(observer);
      }
    }
  }

  void _retryRegistration(AppLifecycleListener observer) {
    _registrationRetry ??= Timer(const Duration(seconds: 10), () {
      _registrationRetry = null;
      if (_lifecycle != observer) return;
      final missingUplink = _unsubscribeUplink == null;
      _subscribe(observer);
      if (missingUplink && _unsubscribeUplink != null) _requestUplinkSample();
    });
  }

  @override
  void disposeVpnStatus() {
    cancelUplinkRecovery();
    _uplinkBeforeStop = null;
    _registrationRetry?.cancel();
    _registrationRetry = null;
    _statusSettlement?.cancel();
    _statusSettlement = null;
    _checkPending = false;
    _statusPending = false;
    _uplinkPending = false;
    _lifecycle?.dispose();
    _lifecycle = null;
    unawaited(_statusSubscription?.cancel());
    _statusSubscription = null;
    unawaited(_powerSubscription?.cancel());
    _powerSubscription = null;
    _unsubscribeUplink?.call();
    _unsubscribeUplink = null;
    _watchSuspended = false;
    _lastNotified = null;
    _lastConnectedSession = null;
  }

  void _scheduleStatusSettlement() {
    _statusSettlement?.cancel();
    _statusSettlement = Timer(
      const Duration(milliseconds: 300),
      () => unawaited(_check(checkSession: true)),
    );
  }

  void _onStatusEvent() {
    unawaited(_check(checkSession: true));
    // A RasClient record can precede the new WinRT snapshot.
    _scheduleStatusSettlement();
  }

  void _onPowerEvent(WindowsPowerEvent event) {
    if (_commandActive || _watchSuspended) return;
    if (_uplink.onPowerEvent(event)) {
      unawaited(_check(sampleUplink: true, checkSession: true));
      // WinRT VPN status can lag briefly behind Kernel-Power wake events.
      _scheduleStatusSettlement();
    }
  }

  void _onUplinkEvent() {
    // A fixed window also bounds the wait during continuous route updates.
    _eventWindow ??= Timer(const Duration(milliseconds: 200), () {
      _eventWindow = null;
      _requestUplinkSample();
    });
  }

  void _requestUplinkSample() => unawaited(_check(sampleUplink: true));

  Future<void> _check({bool sampleUplink = false, bool checkSession = false}) {
    if (_lifecycle == null) return Future.value();
    _checkPending = true;
    if (sampleUplink) _uplinkPending = true;
    if (checkSession) _statusPending = true;
    if (_commandActive) return Future.value();
    return _checking ??= _drainChecks();
  }

  Future<void> _drainChecks() async {
    try {
      do {
        final sampleUplink = _uplinkPending;
        final checkSession = _statusPending;
        _checkPending = false;
        _uplinkPending = false;
        _statusPending = false;
        await _reconcile(
          sampleUplink: sampleUplink,
          checkSession: checkSession,
        );
      } while (_checkPending && !_commandActive && _lifecycle != null);
    } finally {
      _checking = null;
    }
  }

  Future<void> _reconcile({
    required bool sampleUplink,
    required bool checkSession,
  }) async {
    final observer = _lifecycle;
    if (_commandActive || observer == null) return;
    final generation = _uplinkGeneration;
    try {
      final state = await _native.getVpnStatus();
      if (_commandActive || _lifecycle != observer) return;
      final active =
          state.status == WindowsVpnStatus.connected ||
          state.status == WindowsVpnStatus.connecting;
      final saved = active ? await _matchingSession(state.snapshotToken) : null;
      final stale = active && saved == null;
      if (_commandActive ||
          _lifecycle != observer ||
          generation != _uplinkGeneration) {
        return;
      }
      _uplink.observeProfile(state.snapshotToken, _status(state.status));
      if (state.status == WindowsVpnStatus.disconnected) {
        _migrationRequested = null;
        _watchSuspended = false;
      }
      if (stale) {
        // Reconcile a restored provider session here, never inside a read.
        _uplinkBeforeStop = null;
        _uplink.clear();
        final result = await _stopVpn(reconcileAfterward: false);
        if (result.state != NativeVpnCommandState.success) {
          throw StateError(
            result.message ?? 'Could not stop stale Windows VPN',
          );
        }
        return;
      }
      _restoreSurvivingUplink(state);
      // RasClient events can be coalesced past the intermediate disconnect,
      // and route changes can coalesce an uplink sample into the same check.
      // Ordinary uplink-only samples do not need another process query.
      final session =
          state.status == WindowsVpnStatus.connected &&
              (checkSession || _lastNotified != VpnStatus.connected)
          ? await _coreSessionId()
          : null;
      if (_commandActive ||
          _lifecycle != observer ||
          generation != _uplinkGeneration) {
        return;
      }
      await _emitWindowsStatus(state.status, sessionId: session);
      if (generation != _uplinkGeneration) return;
      if (sampleUplink ||
          _unsubscribeUplink == null ||
          _checkedProfile?.status != state.status ||
          _checkedProfile?.snapshotToken != state.snapshotToken) {
        _checkedProfile = state;
        await _observeUplink(state, saved, generation);
      }
      if (generation == _uplinkGeneration && _checkedProfile != null) {
        _readRetry?.cancel();
        _readRetry = null;
      }
    } catch (error) {
      // Stopping a stale provider advances the uplink generation. Failures
      // still belong to this status observer until it has been disposed.
      if (_lifecycle == observer) {
        if (generation == _uplinkGeneration) {
          _uplink.discardCandidate();
          _retryRead();
        }
        _checkedProfile = null;
        _lastNotified = null;
        _notifyError(error);
      }
    }
  }

  // One retry per failure streak. New system events and resume also reread.
  void _retryRead() {
    _readRetry ??= Timer(const Duration(seconds: 1), _requestUplinkSample);
  }

  void _restoreSurvivingUplink(WindowsVpnProfileState state) {
    final previous = _uplinkBeforeStop;
    if (previous == null) return;
    if (state.snapshotToken != previous.token ||
        state.status == WindowsVpnStatus.connecting ||
        state.status == WindowsVpnStatus.disconnected) {
      _uplinkBeforeStop = null;
    } else if (!_watchSuspended && state.status == WindowsVpnStatus.connected) {
      // Reconcile has matched this live provider to the saved request.
      _uplink.connected(previous.token, previous.key);
      _uplinkBeforeStop = null;
    }
  }

  Future<void> _observeUplink(
    WindowsVpnProfileState state,
    StartVpnRequest? saved,
    int generation,
  ) async {
    if (generation != _uplinkGeneration || _watchSuspended) return;
    final token = state.snapshotToken;
    if (token == null) {
      _uplink.clear();
      return;
    }
    if (state.status != WindowsVpnStatus.connected && !_uplink.armed) return;
    final confirming = _uplink.confirmableCandidate;
    final key = await _sampleUplink();
    if (generation != _uplinkGeneration || _lifecycle == null) return;
    if (key == null) {
      _checkedProfile = null;
      _retryRead();
    }
    final WindowsUplinkChange? change;
    if (state.status == WindowsVpnStatus.connected &&
        key != null &&
        key.isNotEmpty &&
        saved?.legacyWindowsUplink == true &&
        _migrationRequested != token) {
      _migrationRequested = token;
      change = _uplink.confirm(token, key);
    } else {
      change = _uplink.changed(state, key, confirming);
    }
    if (change == null) return;
    final matching = saved ?? await _matchingSession(token);
    if (generation != _uplinkGeneration) return;
    if (matching == null) {
      _uplink.clear();
      return;
    }
    _uplinkChanged(change);
  }

  @override
  VoidCallback cancelUplinkRecovery() {
    final generation = ++_uplinkGeneration;
    _watchSuspended = true;
    // The coordinator and the native command can both cancel the same session.
    _uplinkBeforeStop = _uplink.suspend() ?? _uplinkBeforeStop;
    _eventWindow?.cancel();
    _eventWindow = null;
    _readRetry?.cancel();
    _readRetry = null;
    _uplinkPending = false;
    _checkedProfile = null;
    return () {
      if (generation != _uplinkGeneration || !_watchSuspended) return;
      // Discard reads started during the suspension and check the live session.
      _uplinkGeneration++;
      _watchSuspended = false;
      _requestUplinkSample();
    };
  }

  Future<String?> _sampleUplink() async {
    try {
      if (_readUplink != null) return await _readUplink();
      final request = LibXrayInvokeRequest(
        method: LibXrayMethod.getWindowsVpnUplink,
      );
      final response = LibXrayInvokeResponseParser.parse(
        await invoke(jsonEncode(request.toJson())),
      );
      if (!response.success) throw StateError(response.error);
      return response.data!['fingerprint'] as String;
    } catch (error) {
      // A failed query is not evidence of link loss.
      ygLogger('Could not read Windows VPN uplink: $error');
      return null;
    }
  }

  Future<void> _confirm(
    WindowsVpnStatus wanted,
    WindowsVpnStatus initial,
  ) async {
    var status = initial;
    final deadline = DateTime.now().add(
      wanted == WindowsVpnStatus.connected ? startTimeout : stopTimeout,
    );
    while (true) {
      await _emitWindowsStatus(status);
      if (status == wanted) return;
      if (wanted == WindowsVpnStatus.connected &&
          status == WindowsVpnStatus.disconnected) {
        throw StateError('Windows VPN disconnected during start');
      }
      if (!DateTime.now().isBefore(deadline)) {
        throw TimeoutException('Windows VPN did not reach ${wanted.name}');
      }
      await Future<void>.delayed(confirmInterval);
      status = (await _native.getVpnStatus()).status;
    }
  }

  Future<void> _stopProvider() async {
    final state = await _native.stopVpn();
    await _confirm(WindowsVpnStatus.disconnected, state.status);
    _uplinkBeforeStop = null;
  }

  @override
  Future<NativeVpnCommandResult> startVpn({
    String? configYaml,
    WindowsVpnNetworkSettings? networkSettings,
    WindowsVpnPolicy policy = const WindowsVpnPolicy(
      alwaysOn: false,
      allowLocalNetwork: true,
      excludedCidrs: [],
    ),
  }) async {
    if (configYaml == null || configYaml.isEmpty || networkSettings == null) {
      return commandFailed('Windows VPN settings are missing');
    }

    cancelUplinkRecovery();
    final generation = _uplinkGeneration;
    _commandActive = true;
    var providerStartInvoked = false;
    var previousStopped = false;
    String? coreConfig;
    try {
      final request = await _readRequest();
      await _stopProvider();
      if ((await _coreProcess.findPids()).isNotEmpty) {
        throw StateError('The previous Windows Core process is still running.');
      }
      previousStopped = true;
      coreConfig = await _publishCoreConfig(readRunXrayRequest(request));
      final errorFile = desktopCoreErrorFile(coreConfig);
      await errorFile.writeAsString('', flush: true);
      final backend = WindowsSessionBackend(
        processes: [
          WindowsManagedProcess(
            executableRelativePath: _coreRelativePath,
            arguments: desktopCoreRunArguments(
              setDns: true,
              dns: networkSettings.dnsIpv4Address,
              configPath: coreConfig,
              errorFile: errorFile.path,
            ),
          ),
        ],
      );

      await clearRuntimeLogs();
      await _emitWindowsStatus(WindowsVpnStatus.connecting);
      final uplink = await _sampleUplink();
      providerStartInvoked = true;
      final state = await _native.startVpn(
        configYaml,
        networkSettings,
        policy: policy,
        sessionBackend: backend,
      );
      final token = state.snapshotToken;
      if (token == null) {
        throw const FormatException('Windows VPN start returned no token');
      }
      request.snapshotToken = token;
      await request.writeToStartFile();
      await _confirm(WindowsVpnStatus.connected, state.status);
      final sessionId = await _coreSessionId();
      if (_lastNotified == VpnStatus.connected) {
        _lastConnectedSession = sessionId;
      }
      if (generation == _uplinkGeneration) {
        if (uplink != null && uplink.isNotEmpty) {
          _uplink.connected(token, uplink);
        }
        // The route may have changed while Windows was starting the provider.
        _uplinkPending = _lifecycle != null;
      }
      return commandSuccess(status: VpnStatus.connected, sessionId: sessionId);
    } catch (error, stackTrace) {
      ygLogger('start Windows VPN failed: $error\n$stackTrace');
      if (previousStopped) await _cleanupFailedStart(providerStartInvoked);
      return commandFailed(
        providerStartInvoked && coreConfig != null
            ? await readDesktopCoreStartError(coreConfig, error.toString())
            : error.toString(),
      );
    } finally {
      _finishCommand(generation);
    }
  }

  @override
  Future<NativeVpnCommandResult> stopVpn() =>
      _stopVpn(reconcileAfterward: true);

  Future<NativeVpnCommandResult> _stopVpn({
    required bool reconcileAfterward,
  }) async {
    cancelUplinkRecovery();
    final generation = _uplinkGeneration;
    _commandActive = true;
    try {
      await _emitWindowsStatus(WindowsVpnStatus.disconnecting);
      await _stopProvider();
      return commandSuccess(status: VpnStatus.disconnected);
    } catch (error, stackTrace) {
      ygLogger('stop Windows VPN failed: $error\n$stackTrace');
      return commandFailed(error.toString());
    } finally {
      _finishCommand(generation, reconcileAfterward: reconcileAfterward);
    }
  }

  void _finishCommand(int generation, {bool reconcileAfterward = true}) {
    _commandActive = false;
    if (generation == _uplinkGeneration) _watchSuspended = false;
    // A failed command can leave its previous status in place with no RAS
    // event. A stale-session stop already belongs to the running reconcile.
    if (reconcileAfterward || _checkPending) {
      unawaited(_check(checkSession: reconcileAfterward));
    }
  }

  Future<void> _cleanupFailedStart(bool providerStartInvoked) async {
    if (!providerStartInvoked) {
      await _emitWindowsStatus(WindowsVpnStatus.disconnected);
      return;
    }
    try {
      await _stopProvider();
    } catch (error) {
      ygLogger('failed to clean up Windows VPN start: $error');
    }
  }

  Future<StartVpnRequest?> _matchingSession(String? token) async {
    if (token == null) return null;
    try {
      final request = await _readRequest();
      return request.snapshotToken == token ? request : null;
    } catch (_) {
      return null;
    }
  }

  Future<String> _publishCoreConfig(LibXrayRunConfig request) async {
    final paths = await materializeRunXrayConfig(request);
    if (paths == null) throw const FormatException('xrayJson is empty');
    return paths;
  }

  Future<void> _emitWindowsStatus(
    WindowsVpnStatus status, {
    String? sessionId,
  }) async {
    final value = _status(status);
    final changedRun = sessionId != null && sessionId != _lastConnectedSession;
    if (value == _lastNotified && !changedRun) return;
    _lastConnectedSession = value == VpnStatus.connected ? sessionId : null;
    _lastNotified = value;
    await _notify(value);
  }

  static VpnStatus _status(WindowsVpnStatus status) => switch (status) {
    WindowsVpnStatus.disconnecting => VpnStatus.disconnecting,
    WindowsVpnStatus.disconnected => VpnStatus.disconnected,
    WindowsVpnStatus.connecting => VpnStatus.connecting,
    WindowsVpnStatus.connected => VpnStatus.connected,
  };
}
