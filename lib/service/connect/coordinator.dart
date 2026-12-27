import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show AsyncCallback;
import 'package:flutter/widgets.dart';
import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/db/database/enum.dart';
import 'package:onexray/core/pigeon/flutter_api.dart';
import 'package:onexray/core/pigeon/host_api.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/core/tools/logger.dart';
import 'package:onexray/service/connect/failure.dart';
import 'package:onexray/service/connect/ordinary_plan.dart';
export 'package:onexray/service/connect/ordinary_plan.dart'
    show OrdinaryPlanRestore;
import 'package:onexray/service/connect/preparation.dart';
import 'package:onexray/service/connect/probe_session.dart';
import 'package:onexray/service/connect/runtime.dart';
import 'package:onexray/service/connect/runtime_host.dart';
import 'package:onexray/service/connect/settings.dart';
import 'package:onexray/service/connect/startup_probe.dart';
import 'package:onexray/service/advanced/platform_policy.dart';
import 'package:onexray/service/advanced/xray/geodata/service.dart';
import 'package:onexray/service/servers/subscription/model.dart';
import 'package:onexray/service/servers/subscription/service.dart';
import 'package:onexray/service/shared/app_lifecycle.dart';
import 'package:onexray/service/shared/command_serial_executor.dart';
import 'package:onexray/service/shared/share/configuration_transfer.dart';

enum ConnectionPhase {
  disconnected,
  preparing,
  connecting,
  connected,
  disconnecting,
  failed,
}

class ConnectionView {
  final ConnectionPhase phase;
  final ConnectionRuntime? runtime;
  final ConnectionTraffic? traffic;
  final bool metricsAvailable;
  final bool systemProxyActive;
  final int uploadSpeed;
  final int downloadSpeed;
  final String? issue;

  /// The command's cause (including resolver counts), kept only in memory.
  final Object? error;
  final PlatformPermissionResult? permission;
  const ConnectionView({
    this.phase = ConnectionPhase.disconnected,
    this.runtime,
    this.traffic,
    this.metricsAvailable = false,
    this.systemProxyActive = false,
    this.uploadSpeed = 0,
    this.downloadSpeed = 0,
    this.issue,
    this.error,
    this.permission,
  });
  bool get busy =>
      phase != ConnectionPhase.connected &&
      phase != ConnectionPhase.disconnected &&
      phase != ConnectionPhase.failed;
  bool get canDisconnect =>
      phase == ConnectionPhase.connected ||
      (phase == ConnectionPhase.failed &&
          (runtime != null || issue == 'stopFailed'));
  bool get isActiveForRestart =>
      phase == ConnectionPhase.connecting || canDisconnect;
  bool get failed =>
      phase == ConnectionPhase.failed ||
      (issue != null && !const {'cancelled', 'selectionReset'}.contains(issue));
}

typedef PrepareConnection = Future<ConnectionRuntime> Function(
  ConnectionConfiguration,
  Future<void>,
);

final class _NativePreparation {
  String? token;
  bool registering = false;
  bool stoppedNatively = false;
  final invalidatedDuringRegistration = <String>{};
}

/// All user/system-entry commands share one serial queue. No SQLite transaction
/// remains open while awaiting a permission prompt, a probe or a native VPN.
class ConnectionCoordinator with WidgetsBindingObserver {
  static final instance = ConnectionCoordinator();
  final AppDatabase db;
  late final PrepareConnection _prepare;
  late final Future<HostConnection> Function(
    ConnectionRuntime,
    Future<void>,
    String?,
  )
  _start;
  late final Future<String?> Function() _beginPreparation;
  late final Future<void> Function(String) _finishPreparation;
  late final Future<void> Function(bool)? _setApnsPresetPending;
  late final Future<HostConnection> Function() _stop;
  late final InspectConnection _inspect;
  late final Future<ConnectionTraffic> Function(ConnectionRuntime) _readTraffic;
  late final Future<ConnectionRuntime?> Function() _readRuntime;
  late final Future<bool?> Function(ConnectionRuntime) _probe;
  final Duration startupProbeDelay;
  final Stream<VpnStatus> _statusEvents;
  final Future<void> Function() _observeStatus;
  final void Function() _disposeStatus;
  final VoidCallback? Function() _cancelUplinkRecovery;
  final _commands = CommandSerialExecutor();
  final state = ValueNotifier(const ConnectionView());
  final startupProbeFailure = ValueNotifier<int?>(null);
  Timer? _startupProbeTimer;
  final StartupProbeSessions _probeSessions;
  String? _startupProbeSessionId;
  int _startupProbeEpoch = 0;
  bool _startupProbeScheduled = false;
  Future<void>? _initializing;
  Future<void>? _connectRequested;
  StreamSubscription<VpnStatus>? _statusSubscription;
  StreamSubscription<WindowsUplinkChange>? _uplinkSubscription;
  Timer? _trafficPoll;
  bool _refreshing = false;
  bool _readingTraffic = false;
  final Set<Object> _visibleTrafficPages = {};
  bool _ready = false;
  VpnStatus? _pendingStatus;
  bool _pendingHostRefresh = false;
  int _commandGeneration = 0;
  int _cancellationGeneration = 0;
  int _trafficGeneration = 0;
  bool _commandActive = false;
  Completer<void>? _cancel;
  VoidCallback? _resumeUplinkAfterDataClear;
  _NativePreparation? _nativePreparation;
  ConnectionRuntime? _pendingRuntime;
  Set<int> _preparingNodeIds = {};
  bool _closed = false;
  bool _observingLifecycle = false;
  bool _appVisible = true;
  bool _resetSpeed = true;
  bool _failureLatched = false;

  ConnectionCoordinator({
    AppDatabase? database,
    PrepareConnection? prepare,
    Future<HostConnection> Function(ConnectionRuntime)? start,
    Future<HostConnection> Function()? stop,
    InspectConnection? inspect,
    Future<ConnectionTraffic> Function(ConnectionRuntime)? readTraffic,
    Future<ConnectionRuntime?> Function()? readRuntime,
    Future<bool?> Function(ConnectionRuntime)? probe,
    this._probeSessions = const StartupProbeSessions(),
    this.startupProbeDelay = const Duration(seconds: 1),
    Stream<VpnStatus>? statusEvents,
    Future<void> Function()? observeStatus,
    void Function()? disposeStatus,
    VoidCallback? Function()? cancelUplinkRecovery,
    Future<String?> Function()? beginPreparation,
    Future<void> Function(String)? finishPreparation,
    Future<void> Function(bool)? setApnsPresetPending,
  }) : db = database ?? AppDatabase(),
       _statusEvents =
           statusEvents ?? AppFlutterApi().vpnStatusController.stream,
       _observeStatus = observeStatus ?? AppHostApi().observeVpnStatus,
       _disposeStatus = disposeStatus ?? AppHostApi().disposeVpnStatus,
       _cancelUplinkRecovery =
           cancelUplinkRecovery ?? AppHostApi().cancelUplinkRecovery {
    final host = ConnectionRuntimeHost(
      prefersProxy: () async =>
          (await configuration).policy.usesProxy(connectionPlatform),
    );
    _beginPreparation =
        beginPreparation ??
        (start == null ? host.beginPreparation : () async => null);
    _finishPreparation = finishPreparation ?? host.finishPreparation;
    _setApnsPresetPending =
        setApnsPresetPending ??
        (start == null && connectionPlatform == ConnectionPlatform.ios
            ? host.setApnsPresetPending
            : null);
    _start = start == null
        ? (runtime, cancelled, token) =>
              host.start(runtime, cancelled: cancelled, preparationToken: token)
        : (runtime, cancelled, _) => Future.any([
            start(runtime),
            cancelled.then<HostConnection>(
              (_) => throw const ConnectionHostException('cancelled'),
            ),
          ]);
    _stop = stop ?? host.stop;
    _inspect = inspect ?? host.inspect;
    _readTraffic = readTraffic ?? host.query;
    _readRuntime = readRuntime ?? host.readRuntime;
    _probe = probe ?? ConnectionStartupProbe().run;
    _prepare =
        prepare ??
        ((configuration, cancelled) => ConnectionPreparation(db: db).prepare(
          configuration,
          cancelled: cancelled,
          onResolved: reportResolvedNodes,
        ));
  }

  Future<ConnectionConfiguration> get configuration async =>
      ConnectionConfiguration.fromJson(
        jsonDecode((await db.connectionConfigDao.read()).configurationJson)
            as Map<String, dynamic>,
      );

  Future<ConnectionRuntime?> readCurrentRuntime() => _readRuntime();

  /// The caller confirms/applies the returned plan using the normal change flow.
  Future<OrdinaryPlanRestore> restoreOrdinaryPlan() async =>
      OrdinaryPlanService(db).restore(await configuration);

  /// Custom preparation (node/route drafts) shares the same temporary reference
  /// protection as the default path. apply clears it on success and failure.
  void reportResolvedNodes(Set<int> ids) {
    _preparingNodeIds.addAll(ids);
  }

  Future<void> initialize({
    bool observe = true,
    bool registerReferences = true,
    Future<PlatformPermissionResult> Function()? requestPermission,
  }) {
    return _initializing ??= _commands
        .run(() async {
          if (registerReferences) {
            SubscriptionService().referenceReader = readReferences;
          }
          if (observe) {
            _statusSubscription ??= _statusEvents.listen(
              _onNativeStatus,
              onError: _onStatusError,
            );
            _uplinkSubscription ??= AppFlutterApi().windowsUplinkChanged.stream
                .listen(_onWindowsUplinkChanged);
            await _observeStatus();
          }
          var current = await _inspect(await _currentRuntime());
          // Only normal startup supplies this action; passive refreshes never
          // request permission or repeat a dismissed prompt.
          if (requestPermission != null &&
              _permissionRequired(current.permission)) {
            await requestPermission();
            current = await _inspect(await _currentRuntime());
          }
          final permission = current.permission;
          final permissionRequired = _permissionRequired(permission);
          _failureLatched = false;
          _publish(
            current,
            issue: permissionRequired ? 'permissionRequired' : null,
            permission: permissionRequired ? permission : null,
          );
          _ready = true;
          if (observe) {
            WidgetsBinding.instance.addObserver(this);
            _observingLifecycle = true;
            _appVisible = isAppVisible(WidgetsBinding.instance.lifecycleState);
            _syncTrafficSampling();
            _drainNativeStatus();
          }
          _syncStartupProbe();
        })
        .catchError((Object error, StackTrace stack) {
          unawaited(_statusSubscription?.cancel());
          _statusSubscription = null;
          unawaited(_uplinkSubscription?.cancel());
          _uplinkSubscription = null;
          _initializing = null;
          _disposeStatus();
          state.value = ConnectionView(
            phase: ConnectionPhase.failed,
            issue: connectionFailureReason(
              error,
              fallback: 'runtimeUnavailable',
            ),
            error: error,
            permission: error is ConnectionHostException
                ? error.permission
                : null,
          );
          _failureLatched = true;
          Error.throwWithStackTrace(error, stack);
        });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final wasVisible = _appVisible;
    final hadDemand = _hasTrafficDemand;
    _appVisible = isAppVisible(state);
    if (!_appVisible) startupProbeFailure.value = null;
    if (hadDemand != _hasTrafficDemand) {
      _resetSpeed = true;
      _trafficGeneration++;
      _syncTrafficSampling();
    }
    if (_appVisible &&
        (!wasVisible || state == AppLifecycleState.resumed) &&
        _ready &&
        _observingLifecycle) {
      unawaited(refresh());
    }
  }

  /// Page visibility is demand, not ownership of the VPN.
  /// Each page reports independently, including secondary connection pages.
  void setTrafficVisible(Object page, bool visible) {
    if (_closed) return;
    final hadDemand = _hasTrafficDemand;
    if (visible) {
      _visibleTrafficPages.add(page);
    } else {
      _visibleTrafficPages.remove(page);
    }
    if (hadDemand == _hasTrafficDemand) return;
    _trafficGeneration++;
    _resetSpeed = true;
    _syncTrafficSampling();
  }

  bool get _hasTrafficDemand => _appVisible && _visibleTrafficPages.isNotEmpty;

  bool get _trafficWanted =>
      _ready &&
      !_closed &&
      _hasTrafficDemand &&
      !_commandActive &&
      !_pendingHostRefresh &&
      (_pendingStatus == null || _pendingStatus == VpnStatus.connected) &&
      state.value.phase == ConnectionPhase.connected &&
      state.value.runtime != null;

  void _syncTrafficSampling() {
    if (!_trafficWanted) {
      if (_trafficPoll != null) {
        _trafficPoll!.cancel();
        _trafficPoll = null;
        _trafficGeneration++;
        _resetSpeed = true;
      }
    } else if (_trafficPoll == null) {
      _trafficPoll = Timer.periodic(const Duration(seconds: 1), (_) {
        unawaited(refreshTraffic());
      });
      unawaited(refreshTraffic());
    }
  }

  void _onNativeStatus(VpnStatus status) {
    if (state.value.runtime?.isProxy == true ||
        _pendingRuntime?.isProxy == true) {
      // VPN/provider and proxy exit notifications share a bridge. Query the
      // actual proxy host so an NE event cannot overwrite a proxy session.
      if (_closed) return;
      _pendingHostRefresh = true;
      _trafficGeneration++;
      _resetSpeed = true;
      _syncTrafficSampling();
      _drainNativeStatus();
      return;
    }
    if (_closed || status == _pendingStatus) return;
    if (status != VpnStatus.connected) _invalidateStartupProbe();
    final phase = switch (status) {
      VpnStatus.connected => ConnectionPhase.connected,
      VpnStatus.connecting => ConnectionPhase.connecting,
      VpnStatus.disconnecting => ConnectionPhase.disconnecting,
      VpnStatus.disconnected => ConnectionPhase.disconnected,
    };
    if (!_commandActive &&
        !_refreshing &&
        _pendingStatus == null &&
        state.value.phase == phase &&
        // A new native run can reuse the snapshot and arrive as "connected"
        // if the intermediate stop/start happened while Flutter was away.
        phase != ConnectionPhase.connected &&
        state.value.issue != 'runtimeUnavailable') {
      return;
    }
    _pendingStatus = status;
    _trafficGeneration++;
    _resetSpeed = true;
    _syncTrafficSampling();
    _drainNativeStatus();
  }

  void _drainNativeStatus() {
    if (!_ready || _closed || _commandActive || _refreshing) return;
    if (_pendingHostRefresh) {
      unawaited(refresh());
      return;
    }
    final status = _pendingStatus;
    if (status == null) return;
    _pendingStatus = null;
    unawaited(refresh(observedStatus: status));
  }

  void _onStatusError(Object error) {
    if (_closed || _commandActive) return;
    final old = state.value;
    state.value = ConnectionView(
      phase: old.phase,
      runtime: old.runtime,
      traffic: old.traffic,
      systemProxyActive: old.systemProxyActive,
      issue: 'runtimeUnavailable',
      error: error,
      permission: old.permission,
    );
  }

  Future<SubscriptionNodeReferences> readReferences() async {
    HostConnection? current;
    try {
      current = await _inspect(await _currentRuntime());
    } catch (_) {
      current = null;
    }
    final activeRuntime = current == null
        ? (state.value.phase == ConnectionPhase.disconnected
              ? null
              : state.value.runtime)
        : (current.status == VpnStatus.disconnected ? null : current.runtime);
    return SubscriptionNodeReferences(
      runningIds: {
        ...?activeRuntime?.nodeIds,
        ...?_pendingRuntime?.nodeIds,
        ..._preparingNodeIds,
      },
      runningSourceIds: {
        ...?activeRuntime?.sourceIds,
        ...?_pendingRuntime?.sourceIds,
      },
    );
  }

  Future<ConnectionRuntime?> _currentRuntime() async =>
      await _readRuntime() ?? state.value.runtime ?? _pendingRuntime;

  Future<void> refresh({VpnStatus? observedStatus, bool force = false}) async {
    if (_closed ||
        (!force &&
            !_appVisible &&
            observedStatus == null &&
            !_pendingHostRefresh)) {
      return;
    }
    if (_commandActive || _refreshing) {
      if (observedStatus != null) _pendingStatus = observedStatus;
      return;
    }
    if (_pendingHostRefresh) {
      // Coalesce notifications while a command/read was in flight. Their VPN
      // values are not authoritative for a proxy, including after a mode switch.
      _pendingHostRefresh = false;
      _pendingStatus = null;
      observedStatus = null;
    }
    _refreshing = true;
    final commandGeneration = _commandGeneration;
    try {
      final current = await _inspect(
        await _currentRuntime(),
        observedStatus: observedStatus,
      );
      if (!_commandActive &&
          !_closed &&
          commandGeneration == _commandGeneration &&
          (_pendingStatus == null || _pendingStatus == current.status)) {
        _publish(current, keepResult: true);
      }
    } catch (_) {
      if (!_commandActive &&
          !_closed &&
          commandGeneration == _commandGeneration &&
          (_pendingStatus == null || _pendingStatus == observedStatus)) {
        final old = state.value;
        if (observedStatus != null) {
          // A confirmed native state remains true even if its runtime metadata
          // or counters cannot be read. Do not lose an external disconnect.
          _publish(
            HostConnection(
              observedStatus,
              runtime: old.runtime,
              traffic: old.traffic,
              systemProxyActive: old.systemProxyActive,
            ),
            issue: old.issue ?? 'runtimeUnavailable',
            error: old.error,
            permission: old.permission,
          );
        } else {
          state.value = ConnectionView(
            phase: old.phase,
            runtime: old.runtime,
            traffic: old.traffic,
            systemProxyActive: old.systemProxyActive,
            issue: old.issue ?? 'runtimeUnavailable',
            error: old.error,
            permission: old.permission,
          );
        }
      }
    } finally {
      _refreshing = false;
      _syncTrafficSampling();
      _drainNativeStatus();
      _syncStartupProbe();
    }
  }

  /// Live sampling never queries native VPN status. A failed HTTP request is
  /// only an unavailable sample, not a disconnection or a reason to reconnect.
  Future<void> refreshTraffic() async {
    if (!_trafficWanted || _readingTraffic || _pendingStatus != null) return;
    final runtime = state.value.runtime!;
    final generation = _trafficGeneration;
    _readingTraffic = true;
    bool stillCurrent() =>
        _trafficWanted &&
        generation == _trafficGeneration &&
        state.value.runtime?.identity == runtime.identity;
    try {
      final traffic = await _readTraffic(runtime);
      if (stillCurrent()) {
        _publish(
          HostConnection(
            VpnStatus.connected,
            runtime: runtime,
            traffic: traffic,
          ),
          keepResult: true,
          liveTraffic: true,
        );
      }
    } catch (_) {
      if (stillCurrent()) {
        final old = state.value;
        _resetSpeed = true;
        state.value = ConnectionView(
          phase: old.phase,
          runtime: old.runtime,
          traffic: old.traffic,
          systemProxyActive: old.systemProxyActive,
          issue: old.issue,
          error: old.error,
          permission: old.permission,
        );
      }
    } finally {
      _readingTraffic = false;
    }
  }

  Future<void> _onWindowsUplinkChanged(WindowsUplinkChange change) async {
    if (_closed) return;
    final generation = _cancellationGeneration;
    try {
      await initialize();
      final next = await configuration;
      if (_closed || generation != _cancellationGeneration) return;
      await apply(next, connect: true, windowsUplinkChange: change);
    } catch (error) {
      ygLogger('Windows VPN uplink reconnect: $error');
    }
  }

  Future<void> connect() =>
      _connectRequested ??= _connectOnce(_cancellationGeneration)
          .whenComplete(() => _connectRequested = null);

  /// Restarts the active VPN session (connected or connecting) with the latest
  /// persisted configuration read inside the serial command queue.
  /// If the VPN is already disconnected, this leaves it disconnected.
  Future<void> restartIfConnected() => _apply(
    null,
    affectsRuntime: true,
    allowReconnect: true,
    restartActive: true,
  );

  Future<void> _connectOnce(int generation) async {
    await initialize();
    _checkConnectionRequest(generation);
    if (_commandActive) return;
    final current = await _inspect(await _currentRuntime());
    _checkConnectionRequest(generation);
    if (current.status != VpnStatus.disconnected) {
      _publish(current);
      return;
    }
    final next = await configuration;
    _checkConnectionRequest(generation);
    await apply(next, connect: true);
  }

  /// UI has already confirmed a disruptive change before calling this method.
  /// Metadata/unselected-asset edits use affectsRuntime:false and still commit
  /// asset plus connection values in one transaction.
  Future<void> apply(
    ConnectionConfiguration next, {
    bool connect = false,
    bool disconnect = false,
    bool affectsRuntime = true,
    bool allowReconnect = true,
    String? expectedConfiguration,
    WindowsUplinkChange? windowsUplinkChange,
    Future<void> Function()? writeAssets,
    Future<void> Function()? validateAssets,
    ConfigurationImportDraft? imported,
    PrepareConnection? prepare,
  }) => _apply(
    next,
    connect: connect,
    disconnect: disconnect,
    affectsRuntime: affectsRuntime,
    allowReconnect: allowReconnect,
    expectedConfiguration: expectedConfiguration,
    windowsUplinkChange: windowsUplinkChange,
    writeAssets: writeAssets,
    validateAssets: validateAssets,
    imported: imported,
    prepare: prepare,
  );

  Future<void> _apply(
    ConnectionConfiguration? requested, {
    bool connect = false,
    bool disconnect = false,
    bool affectsRuntime = true,
    bool allowReconnect = true,
    bool restartActive = false,
    String? expectedConfiguration,
    WindowsUplinkChange? windowsUplinkChange,
    Future<void> Function()? writeAssets,
    Future<void> Function()? validateAssets,
    ConfigurationImportDraft? imported,
    PrepareConnection? prepare,
  }) {
    // Capture before entering the queue: Stop also invalidates requests still
    // waiting for configuration, native inspection or the Geodata file queue.
    final generation = _cancellationGeneration;
    Future<void> applyConfiguration() async {
      if (connect && disconnect) {
        throw ArgumentError('Conflicting connection action');
      }
      if (connect) _checkConnectionRequest(generation);
      final stored = await configuration;
      if (expectedConfiguration != null &&
          stored.encode() != expectedConfiguration) {
        throw const ConnectionHostException('configurationChanged');
      }
      late ConnectionConfiguration next;
      if (windowsUplinkChange != null) {
        if (stored.policy.usesProxy(ConnectionPlatform.windows)) return;
        // A harmless edit may have committed while the handover was queued.
        next = stored;
      } else if (restartActive) {
        next = stored;
      } else {
        next = requested!;
      }
      next = await OrdinaryPlanService(db).retain(stored, next);
      final existingReferencedSources = await _existingReferencedServerSources(
        next,
      );
      final knownRuntime = windowsUplinkChange == null
          ? await _currentRuntime()
          : await _readRuntime();
      if (windowsUplinkChange != null &&
          (knownRuntime == null ||
              knownRuntime.platform != ConnectionPlatform.windows ||
              knownRuntime.isProxy ||
              knownRuntime.request.snapshotToken !=
                  windowsUplinkChange.snapshotToken)) {
        return;
      }
      late final HostConnection current;
      var reconnectAfterCleanup = false;
      try {
        current = await _inspect(knownRuntime);
      } catch (error, stack) {
        if (knownRuntime?.isProxy != true ||
            !(connect || disconnect || affectsRuntime)) {
          Error.throwWithStackTrace(error, stack);
        }
        // A failed proxy read is not a confirmed disconnected state. Explicit
        // cleanup may still reach the owned host, which rechecks restoration.
        if (!disconnect && !allowReconnect) {
          throw ConnectionHostException('reconnectRequired', cause: error);
        }
        if (!disconnect) _checkConnectionRequest(generation);
        current = await _stopKnownProxy(knownRuntime!);
        _publish(current);
        reconnectAfterCleanup = affectsRuntime;
      }
      if (windowsUplinkChange != null &&
          !windowsUplinkChange.canRestart(
            (current.connected ? current.runtime : knownRuntime)
                ?.request
                .snapshotToken,
            current.status,
          )) {
        return;
      }
      final activeToRestart =
          current.connected ||
          reconnectAfterCleanup ||
          (restartActive && current.status == VpnStatus.connecting);
      final shouldStart =
          !disconnect && (connect || (affectsRuntime && activeToRestart));
      final shouldStop = disconnect && current.status != VpnStatus.disconnected;
      if (restartActive && !shouldStart && !shouldStop) {
        _publish(current);
        return;
      }
      if (shouldStart) _checkConnectionRequest(generation);
      // Recheck after preceding commands finish: a disconnected editor may have
      // queued behind Connect without ever asking the user to reconnect.
      if ((shouldStart || shouldStop) && current.connected && !allowReconnect) {
        throw const ConnectionHostException('reconnectRequired');
      }
      final pendingApnsPreset = _setApnsPresetPending;
      final apnsPresetChanged =
          stored.policy.appleApnsProxyPreset !=
          next.policy.appleApnsProxyPreset;
      Future<void> save(Future<void> Function() writeMetadata) async {
        Future<void> write() async {
          await writeMetadata();
          await writeAssets?.call();
        }

        Future<void> commitConfiguration(
          ConnectionConfiguration target, {
          Completer<void>? cancellation,
        }) => db.transaction(() async {
          await write();
          if (cancellation != null) _checkCancelled(cancellation);
          final resolved = await _preserveConcurrentReferenceCleanup(
            storedAtStart: stored,
            target: target,
            existingAtStart: existingReferencedSources,
          );
          await db.connectionConfigDao.commit(
            configurationJson: resolved.encode(),
          );
        });

        if (!shouldStart && !shouldStop) {
          await validateAssets?.call();
          if (apnsPresetChanged) await pendingApnsPreset?.call(true);
          await commitConfiguration(next);
          _publish(current);
          return;
        }
        if (shouldStart) _checkConnectionRequest(generation);
        _invalidateStartupProbe();
        final cancellation = Completer<void>();
        _cancel = cancellation;
        final old = current.connected ? current.runtime : null;
        if (current.connected && old == null) {
          throw const ConnectionHostException('runtimeMetadataUnavailable');
        }
        bool touchedHost = false;
        final preparation = _NativePreparation();
        _nativePreparation = preparation;
        try {
          _preparingNodeIds = {...?old?.nodeIds};
          _checkCancelled(cancellation);
          if (apnsPresetChanged ||
              (shouldStart && next.policy.appleApnsProxyPreset)) {
            await pendingApnsPreset?.call(true);
          }
          _checkCancelled(cancellation);
          var running = current;
          if (current.status != VpnStatus.disconnected) {
            touchedHost = true;
            state.value = ConnectionView(
              phase: ConnectionPhase.disconnecting,
              runtime: old,
              traffic: current.traffic,
              systemProxyActive: current.systemProxyActive ?? false,
            );
            running = await _stop();
            if (running.status != VpnStatus.disconnected) {
              throw const ConnectionHostException('stopNotConfirmed');
            }
          }
          _checkCancelled(cancellation);
          if (shouldStart) {
            preparation.registering = true;
            try {
              preparation.token = await _beginPreparation();
            } finally {
              preparation.registering = false;
            }
            if (preparation.token != null &&
                preparation.invalidatedDuringRegistration.contains(
                  preparation.token,
                )) {
              preparation.stoppedNatively = true;
              cancel();
            }
            preparation.invalidatedDuringRegistration.clear();
            _checkCancelled(cancellation);
          }
          if (!disconnect) {
            state.value = ConnectionView(
              phase: ConnectionPhase.preparing,
              traffic: running.traffic,
            );
          }
          await validateAssets?.call();
          _checkCancelled(cancellation);
          final runtime = disconnect
              ? null
              : await (prepare ?? _prepare)(next, cancellation.future);
          _checkCancelled(cancellation);
          _pendingRuntime = runtime;
          if (runtime != null) {
            touchedHost = true;
            state.value = ConnectionView(
              phase: ConnectionPhase.connecting,
              traffic: running.traffic,
            );
            running = await _start(
              runtime,
              cancellation.future,
              preparation.token,
            );
            _checkCancelled(cancellation);
            if (!running.connected ||
                running.runtime?.identity != runtime.identity) {
              throw const ConnectionHostException('startNotConfirmed');
            }
          }
          await commitConfiguration(
            runtime?.configuration ?? next,
            cancellation: cancellation,
          );
          // A prepared native request may be published before start/commit.
          // Saved starts are only admitted once it matches committed settings.
          if (runtime != null && pendingApnsPreset != null) {
            try {
              await pendingApnsPreset(false);
            } catch (error) {
              ygLogger('Could not enable saved VPN starts: $error');
            }
          }
          _publish(running, issue: runtime?.notice);
        } catch (error, stack) {
          if (error is NativePreparationCancelled) {
            preparation.stoppedNatively = true;
            cancel();
          }
          HostConnection? failed;
          if (preparation.stoppedNatively) {
            try {
              failed = await _inspect(await _currentRuntime());
            } catch (_) {
              // A later native start may already own the connection.
            }
          } else if (touchedHost) {
            try {
              failed = await _stop();
            } catch (_) {
              try {
                failed = await _inspect(await _currentRuntime());
              } catch (_) {
                // The failed state remains explicit when native state is unavailable.
              }
            }
          }
          final permission = error is ConnectionHostException
              ? error.permission
              : null;
          final issue = cancellation.isCompleted
              ? 'cancelled'
              : connectionFailureReason(error);
          if (preparation.stoppedNatively) {
            _failureLatched = false;
            if (failed != null) _publish(failed);
          } else if (touchedHost) {
            final status = failed?.status;
            _failureLatched = true;
            state.value = ConnectionView(
              phase: ConnectionPhase.failed,
              runtime: status == VpnStatus.disconnected
                  ? null
                  : failed?.runtime ??
                        _pendingRuntime ??
                        state.value.runtime ??
                        current.runtime,
              traffic: failed?.traffic ?? current.traffic,
              systemProxyActive:
                  status != VpnStatus.disconnected &&
                  (failed?.systemProxyActive ??
                      current.systemProxyActive ??
                      false),
              issue: issue,
              error: error,
              permission: permission,
            );
            _syncTrafficSampling();
          } else {
            _publish(
              current,
              issue: issue,
              error: error,
              permission: permission,
            );
          }
          Error.throwWithStackTrace(error, stack);
        } finally {
          if (identical(_nativePreparation, preparation)) {
            _nativePreparation = null;
          }
          _pendingRuntime = null;
          _preparingNodeIds = {};
          _cancel = null;
          final token = preparation.token;
          if (token != null) await _finishPreparation(token);
        }
      }

      if (!shouldStart &&
          !shouldStop &&
          writeAssets == null &&
          validateAssets == null &&
          imported == null) {
        return save(() async {});
      }
      return GeoDataService().withFiles(
        () => imported?.save(save) ?? save(() async {}),
      );
    }

    // Inspect Windows after both queues have drained. A Settings disconnect
    // can leave the saved token intact while an earlier command holds either.
    return _run(
      windowsUplinkChange == null
          ? applyConfiguration
          : () => GeoDataService().withFiles(applyConfiguration),
    );
  }

  Future<Map<int, int>> _existingReferencedServerSources(
    ConnectionConfiguration config,
  ) async {
    final ids = <int>{
      if (config.connection.selection.kind == SelectionKind.server &&
          config.connection.selection.id != null)
        config.connection.selection.id!,
      if (config.connection.rememberedOrdinarySelection?.kind ==
              SelectionKind.server &&
          config.connection.rememberedOrdinarySelection!.id != null)
        config.connection.rememberedOrdinarySelection!.id!,
      if (config.connection.configuredFinalExitId != null)
        config.connection.configuredFinalExitId!,
    };
    final existing = <int, int>{};
    for (final id in ids) {
      final row = await db.coreConfigDao.searchRow(id);
      if (row != null) {
        existing[id] = row.subId;
      }
    }
    return existing;
  }

  /// Prevents an in-flight connection command from writing back a server ID
  /// that a concurrent subscription refresh deleted and cleaned up in storage.
  Future<ConnectionConfiguration> _preserveConcurrentReferenceCleanup({
    required ConnectionConfiguration storedAtStart,
    required ConnectionConfiguration target,
    required Map<int, int> existingAtStart,
  }) async {
    final storedNow = await configuration;
    final targetConn = target.connection;
    final startConn = storedAtStart.connection;
    final nowConn = storedNow.connection;
    var changed = false;

    Future<ServerSelection?> resolveSelection({
      required ServerSelection? candidate,
      required ServerSelection? atStart,
      required ServerSelection? now,
      required bool ordinaryOnly,
    }) async {
      if (candidate == null ||
          candidate.kind != SelectionKind.server ||
          candidate.id == null) {
        return candidate;
      }
      final id = candidate.id!;
      final cleanedInStorage =
          atStart?.kind == SelectionKind.server &&
          atStart!.id == id &&
          (now == null || now.kind != SelectionKind.server || now.id != id);
      if (!cleanedInStorage && !existingAtStart.containsKey(id)) {
        return candidate;
      }
      if (await db.coreConfigDao.searchRow(id) != null) {
        return candidate;
      }
      changed = true;
      if (cleanedInStorage) {
        return now;
      }
      final subId = existingAtStart[id] ?? 0;
      if (subId > 0) {
        if (!ordinaryOnly) {
          return ServerSelection.source(subId);
        }
        final source = await db.subscriptionDao.searchRow(subId);
        if (source?.mode == SubscriptionMode.appManaged.name) {
          return ServerSelection.source(subId);
        }
        return null;
      }
      return ordinaryOnly ? null : const ServerSelection.automatic();
    }

    final nextSelection =
        await resolveSelection(
          candidate: targetConn.selection,
          atStart: startConn.selection,
          now: nowConn.selection,
          ordinaryOnly: false,
        ) ??
        const ServerSelection.automatic();
    final nextRemembered = await resolveSelection(
      candidate: targetConn.rememberedOrdinarySelection,
      atStart: startConn.rememberedOrdinarySelection,
      now: nowConn.rememberedOrdinarySelection,
      ordinaryOnly: true,
    );

    var nextFinalExitId = targetConn.configuredFinalExitId;
    if (nextFinalExitId != null) {
      final id = nextFinalExitId;
      final cleanedInStorage =
          startConn.configuredFinalExitId == id &&
          nowConn.configuredFinalExitId != id;
      if ((existingAtStart.containsKey(id) || cleanedInStorage) &&
          await db.coreConfigDao.searchRow(id) == null) {
        nextFinalExitId = cleanedInStorage
            ? nowConn.configuredFinalExitId
            : null;
        changed = true;
      }
    }

    if (!changed) return target;
    return ConnectionConfiguration(
      policy: target.policy,
      connection: ConnectionSettings.fromJson({
        ...targetConn.toJson(),
        'selection': nextSelection.toJson(),
        'rememberedOrdinarySelection': nextRemembered?.toJson(),
        'finalExitId': nextFinalExitId,
      }),
    );
  }

  void cancel() {
    _cancelPendingCommands();
  }

  VoidCallback? _cancelPendingCommands() {
    final resumeUplink = _cancelUplinkRecovery();
    _cancellationGeneration++;
    if (_cancel?.isCompleted == false) _cancel!.complete();
    return resumeUplink;
  }

  /// Native Stop already handled the tunnel; retire only its old Dart work.
  void invalidatePreparations(Iterable<String> tokens) {
    final preparation = _nativePreparation;
    if (preparation == null) return;
    if (preparation.registering) {
      preparation.invalidatedDuringRegistration.addAll(tokens);
      return;
    }
    if (preparation.token != null && tokens.contains(preparation.token)) {
      preparation.stoppedNatively = true;
      cancel();
    }
  }

  void _checkConnectionRequest(int generation) {
    if (generation != _cancellationGeneration) {
      throw const ConnectionHostException('cancelled');
    }
  }

  void _checkCancelled(Completer<void> cancellation) {
    if (cancellation.isCompleted) {
      throw const ConnectionHostException('cancelled');
    }
  }

  Future<T> _queueStop<T>(
    Future<T> Function(AsyncCallback stop) enqueue,
  ) async {
    // Data cleanup owns the uplink suspension while the queue is paused.
    if (_commands.isPaused) return enqueue(_stopForMaintenance);
    _invalidateStartupProbe();
    var resumeUplink = _cancelPendingCommands();
    try {
      return await enqueue(() async {
        await _stopForMaintenance();
        resumeUplink = null;
      });
    } catch (_) {
      resumeUplink?.call();
      rethrow;
    }
  }

  Future<void> disconnect() => _queueStop(_run);

  /// Keep platform maintenance in the same queue as connection changes. Data
  /// cleanup waits for this command too, rather than sharing its pause marker.
  Future<T> withStoppedVpn<T>(Future<T> Function() action) {
    Future<T> run(AsyncCallback stop) => _commands.run(() async {
      late T result;
      await _executeCommand(() async {
        await stop();
        state.value = const ConnectionView(
          phase: ConnectionPhase.disconnecting,
        );
        try {
          result = await action();
        } finally {
          try {
            _publish(await _inspect(await _currentRuntime()));
          } catch (error) {
            await _publishHostFailure('runtimeUnavailable', error: error);
          }
        }
      });
      return result;
    });
    return _queueStop(
      (stop) => _ready ? run(stop) : initialize().then((_) => run(stop)),
    );
  }

  Future<void> pauseForDataClear() {
    _invalidateStartupProbe();
    _resumeUplinkAfterDataClear = _cancelPendingCommands();
    return _commands.pause();
  }

  void resumeAfterDataClear() {
    _commands.resume();
    _resumeUplinkAfterDataClear?.call();
    _resumeUplinkAfterDataClear = null;
  }

  /// Clear-data already drained the connection queue. Do not take it again
  /// from inside the Geodata file queue.
  Future<void> stopForMaintenance() async {
    await _executeCommand(_stopForMaintenance);
    _resumeUplinkAfterDataClear = null;
  }

  Future<void> _stopForMaintenance() async {
    _invalidateStartupProbe();
    try {
      final knownRuntime = await _currentRuntime();
      if (knownRuntime?.isProxy == true) {
        _publish(await _stopKnownProxy(knownRuntime!));
        return;
      }
      final current = await _inspect(knownRuntime);
      state.value = ConnectionView(
        phase: ConnectionPhase.disconnecting,
        runtime: current.runtime,
        traffic: current.traffic,
        systemProxyActive: current.systemProxyActive ?? false,
      );
      _publish(await _stop());
    } catch (error) {
      await _publishHostFailure('stopFailed', error: error);
      rethrow;
    }
  }

  Future<HostConnection> _stopKnownProxy(ConnectionRuntime runtime) async {
    final previous = state.value;
    state.value = ConnectionView(
      phase: ConnectionPhase.disconnecting,
      runtime: runtime,
      traffic: previous.traffic,
      systemProxyActive: previous.systemProxyActive,
      issue: previous.issue,
      error: previous.error,
      permission: previous.permission,
    );
    try {
      final stopped = await _stop();
      if (stopped.status != VpnStatus.disconnected) {
        throw const ConnectionHostException('stopNotConfirmed');
      }
      return stopped;
    } catch (error) {
      await _publishHostFailure('stopFailed', error: error);
      rethrow;
    }
  }

  Future<void> _publishHostFailure(
    String issue, {
    required Object error,
    PlatformPermissionResult? permission,
  }) async {
    ConnectionRuntime? runtime = state.value.runtime;
    var traffic = state.value.traffic;
    var systemProxyActive = state.value.systemProxyActive;
    try {
      final current = await _inspect(await _currentRuntime());
      traffic = current.traffic ?? traffic;
      systemProxyActive =
          current.status != VpnStatus.disconnected &&
          (current.systemProxyActive ?? systemProxyActive);
      // The actual runtime can differ from saved settings after a failed change.
      // Keep it visible and protect its nodes without committing it.
      runtime = current.status == VpnStatus.disconnected
          ? null
          : current.runtime ?? runtime;
    } catch (_) {
      // Unknown host state stays an explicit failure; retry inspects it again.
    }
    state.value = ConnectionView(
      phase: ConnectionPhase.failed,
      runtime: runtime,
      traffic: traffic,
      systemProxyActive: systemProxyActive,
      issue: issue,
      error: error,
      permission:
          permission ??
          (error is ConnectionHostException ? error.permission : null),
    );
    _failureLatched = true;
  }

  Future<void> _run(Future<void> Function() action) => _commands.run(() async {
    await initialize();
    return _executeCommand(action);
  });

  Future<void> _executeCommand(Future<void> Function() action) async {
    _failureLatched = false;
    _commandActive = true;
    _commandGeneration++;
    _trafficGeneration++;
    _resetSpeed = true;
    _syncTrafficSampling();
    try {
      await action();
    } finally {
      _commandActive = false;
      _syncTrafficSampling();
      _drainNativeStatus();
      _syncStartupProbe();
    }
  }

  void _publish(
    HostConnection current, {
    String? issue,
    Object? error,
    PlatformPermissionResult? permission,
    bool keepResult = false,
    bool liveTraffic = false,
  }) {
    final old = state.value;
    final checkedPermission = current.permission;
    final permissionRequired = _permissionRequired(checkedPermission);
    if (permissionRequired) {
      issue = 'permissionRequired';
      error = null;
      permission = checkedPermission;
    }
    // A newer, different native notification must still be reconciled.
    if (_pendingStatus == current.status) _pendingStatus = null;
    if (keepResult) {
      // Reconciliation/sampling does not replace the last command's result.
      // A newly successful system connection resolves an old disconnected error.
      final permissionResolved =
          checkedPermission != null &&
          !permissionRequired &&
          old.issue == 'permissionRequired';
      if (!(current.connected && old.phase != ConnectionPhase.connected) &&
          !permissionResolved) {
        if (old.issue != 'runtimeUnavailable') issue ??= old.issue;
        if (issue == old.issue) error ??= old.error;
        permission ??= old.permission;
      }
    }
    final previous = old.traffic;
    final next = current.traffic;
    final sameSession =
        current.connected &&
        old.phase == ConnectionPhase.connected &&
        current.runtime != null &&
        current.runtime?.identity == old.runtime?.identity;
    final retainLive = !liveTraffic && sameSession && old.metricsAvailable;
    final display = current.connected
        ? next ?? (sameSession ? previous : null)
        : null;
    int upload = 0, download = 0;
    if (liveTraffic &&
        !_resetSpeed &&
        sameSession &&
        next != null &&
        previous != null) {
      final elapsed = next.sampledAtMs - previous.sampledAtMs;
      if (elapsed > 0 &&
          next.uplink >= previous.uplink &&
          next.downlink >= previous.downlink) {
        upload = ((next.uplink - previous.uplink) * 1000 / elapsed).round();
        download = ((next.downlink - previous.downlink) * 1000 / elapsed)
            .round();
      }
    }
    if (liveTraffic) _resetSpeed = false;
    state.value = ConnectionView(
      phase: _failureLatched
          ? ConnectionPhase.failed
          : switch (current.status) {
              VpnStatus.connected => ConnectionPhase.connected,
              VpnStatus.connecting => ConnectionPhase.connecting,
              VpnStatus.disconnecting => ConnectionPhase.disconnecting,
              VpnStatus.disconnected => ConnectionPhase.disconnected,
            },
      runtime: current.status == VpnStatus.disconnected
          ? null
          : current.runtime,
      traffic: display,
      metricsAvailable:
          current.connected && (retainLive || (liveTraffic && next != null)),
      systemProxyActive:
          current.connected &&
          (current.systemProxyActive ?? (sameSession && old.systemProxyActive)),
      uploadSpeed: retainLive ? old.uploadSpeed : upload,
      downloadSpeed: retainLive ? old.downloadSpeed : download,
      issue:
          issue ??
          (current.connected && current.runtime == null
              ? 'runtimeMetadataUnavailable'
              : null),
      permission: permission,
      error: error,
    );
    if (!liveTraffic) {
      final runtime = current.runtime;
      final id = current.sessionId;
      final session = current.connected && runtime != null && id != null
          ? '${runtime.platform.name}:${runtime.request.captureMode}:$id'
          : null;
      if (session != _startupProbeSessionId) _invalidateStartupProbe();
      _startupProbeSessionId = session;
    }
    _syncTrafficSampling();
    _syncStartupProbe();
  }

  void _invalidateStartupProbe() {
    _startupProbeEpoch++;
    _startupProbeTimer?.cancel();
    _startupProbeTimer = null;
    _startupProbeSessionId = null;
    _startupProbeScheduled = false;
    startupProbeFailure.value = null;
  }

  bool _isCurrentStartupProbe(int epoch) =>
      !_closed &&
      epoch == _startupProbeEpoch &&
      _startupProbeSessionId != null &&
      state.value.phase == ConnectionPhase.connected &&
      state.value.runtime != null &&
      (_pendingStatus == null || _pendingStatus == VpnStatus.connected);

  void _syncStartupProbe() {
    if (_closed) return;
    final view = state.value;
    final runtime = view.runtime;
    if (view.phase != ConnectionPhase.connected || runtime == null) return;
    if (_startupProbeScheduled ||
        !_ready ||
        !_appVisible ||
        _commands.isPaused ||
        _commandActive ||
        _refreshing ||
        _pendingStatus != null) {
      return;
    }
    final epoch = _startupProbeEpoch;
    _startupProbeScheduled = true;
    _startupProbeTimer = Timer(startupProbeDelay, () {
      _startupProbeTimer = null;
      if (_closed ||
          epoch != _startupProbeEpoch ||
          state.value.phase != ConnectionPhase.connected) {
        return;
      }
      if (!_appVisible || _commandActive || _refreshing || _commands.isPaused) {
        _startupProbeScheduled = false;
        return;
      }
      final session = _startupProbeSessionId;
      if (session == null) {
        // An inactive window already reconciles on resume.
        if (!_observingLifecycle ||
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.inactive) {
          unawaited(refresh());
        }
      } else if (_isCurrentStartupProbe(epoch)) {
        unawaited(_runStartupProbe(runtime, epoch, session));
      }
    });
  }

  Future<void> _runStartupProbe(
    ConnectionRuntime runtime,
    int epoch,
    String session,
  ) async {
    try {
      if (!_probeSessions.claim(session, proxy: runtime.isProxy)) return;
      final reachable = await _probe(runtime);
      if (reachable == false && _appVisible && _isCurrentStartupProbe(epoch)) {
        startupProbeFailure.value = epoch;
      }
    } catch (error) {
      // A reference probe is never a connection command or a startup failure.
      ygLogger('Startup node probe unavailable (${error.runtimeType})');
    }
  }

  /// Foreground UI consumes a current failure once, independently of VPN state.
  bool consumeStartupProbeFailure(int session) {
    if (_closed ||
        !_appVisible ||
        startupProbeFailure.value != session ||
        !_isCurrentStartupProbe(session)) {
      return false;
    }
    startupProbeFailure.value = null;
    return true;
  }

  static bool _permissionRequired(PlatformPermissionResult? permission) =>
      permission?.state == PlatformPermissionState.notDetermined ||
      permission?.state == PlatformPermissionState.awaitingUserApproval ||
      permission?.state == PlatformPermissionState.denied;

  void clearTrafficView() {
    _invalidateStartupProbe();
    _commandGeneration++;
    _trafficGeneration++;
    _pendingStatus = null;
    _pendingHostRefresh = false;
    _resetSpeed = true;
    _failureLatched = false;
    state.value = const ConnectionView();
    _syncTrafficSampling();
  }

  void dispose() {
    _closed = true;
    _invalidateStartupProbe();
    _visibleTrafficPages.clear();
    if (_observingLifecycle) WidgetsBinding.instance.removeObserver(this);
    cancel();
    unawaited(_statusSubscription?.cancel());
    unawaited(_uplinkSubscription?.cancel());
    _disposeStatus();
    _trafficPoll?.cancel();
    startupProbeFailure.dispose();
    state.dispose();
  }
}
