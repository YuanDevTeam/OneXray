import 'dart:async';

import 'package:onexray/core/ffi/windows/model.dart';
import 'package:onexray/core/ffi/windows/power_notifications.dart';
import 'package:onexray/core/pigeon/flutter_api.dart';
import 'package:onexray/core/pigeon/messages.g.dart';

typedef WindowsVpnUplinkBaseline = ({String token, String key});

DateTime _utcNow() => DateTime.now().toUtc();

/// Tracks only a confirmed provider session. Two identical samples debounce a
/// handover. Vole may stop the old session before the new route is ready.
class WindowsVpnUplinkWatch {
  WindowsVpnUplinkWatch(
    this._requestSample, {
    DateTime Function()? now,
    this.confirmDuration = const Duration(milliseconds: 300),
    this.wakeConfirmDuration = const Duration(seconds: 1),
    this.sleepGraceDuration = const Duration(seconds: 5),
  }) : _now = now ?? _utcNow;

  final void Function() _requestSample;
  final DateTime Function() _now;
  final Duration confirmDuration;
  final Duration wakeConfirmDuration;
  final Duration sleepGraceDuration;
  Timer? _confirmation;
  WindowsVpnUplinkBaseline? _baseline;
  String? _candidate;
  bool _sessionLive = false;
  bool _lostLink = false;
  bool _sleeping = false;
  bool _wakeRecovery = false;
  DateTime? _wakeGraceUntil;
  ({String token, String key, DateTime at})? _recentDisconnect;
  WindowsUplinkChange? _pending;

  bool get armed => _baseline != null;

  // Capture this before reading the OS. A query already in flight when the
  // timer fires cannot serve as the delayed confirmation.
  String? get confirmableCandidate =>
      _confirmation?.isActive == false ? _candidate : null;

  void discardCandidate() {
    _confirmation?.cancel();
    _confirmation = null;
    _candidate = null;
  }

  void clear() {
    _cancelPending();
    discardCandidate();
    _baseline = null;
    _sessionLive = false;
    _lostLink = false;
    _sleeping = false;
    _wakeRecovery = false;
    _wakeGraceUntil = null;
    _recentDisconnect = null;
  }

  /// Cancel every pending change and retain only a live provider's baseline.
  WindowsVpnUplinkBaseline? suspend() {
    final previous = _sessionLive ? _baseline : null;
    clear();
    return previous;
  }

  void connected(String token, String key) =>
      _setBaseline(token, key, live: true);

  void _setBaseline(String token, String key, {required bool live}) {
    clear();
    _baseline = (token: token, key: key);
    _sessionLive = live;
  }

  void _cancelPending() {
    _pending?.cancel();
    _pending = null;
  }

  void observeProfile(String? token, VpnStatus status) {
    _sessionLive =
        token != null &&
        token == _baseline?.token &&
        (status == VpnStatus.connected ||
            (status == VpnStatus.disconnecting && _sessionLive));
    if (_pending?.canRestart(token, status) == false) _cancelPending();
  }

  bool _withinSleepGrace(DateTime occurredAt, DateTime disconnectedAt) {
    final now = _now().toUtc();
    final eventUtc = occurredAt.toUtc();
    return eventUtc.difference(disconnectedAt).abs() <= sleepGraceDuration ||
        now.difference(disconnectedAt).abs() <= sleepGraceDuration;
  }

  bool _armFromRecentDisconnect(DateTime occurredAt) {
    final recent = _recentDisconnect;
    if (recent != null && _withinSleepGrace(occurredAt, recent.at)) {
      clear();
      _baseline = (token: recent.token, key: recent.key);
      _wakeRecovery = true;
      return true;
    }
    _recentDisconnect = null;
    return false;
  }

  /// Records a Windows sleep/Modern Standby transition. Returns true when the
  /// host should reconcile VPN status and physical uplinks after waking.
  bool onPowerEvent(WindowsPowerEvent event) {
    switch (event.kind) {
      case WindowsPowerEventKind.enteringSleep:
        if (armed) {
          _cancelPending();
          discardCandidate();
          _sleeping = true;
          _wakeGraceUntil = null;
          return false;
        }
        if (_armFromRecentDisconnect(event.occurredAt)) {
          _sleeping = true;
        }
        return false;
      case WindowsPowerEventKind.exitingSleep:
        if (_sleeping) {
          _sleeping = false;
          _wakeGraceUntil = _now().toUtc().add(sleepGraceDuration);
          return true;
        }
        if (armed) {
          if (_pending != null) return false;
          _wakeGraceUntil = _now().toUtc().add(sleepGraceDuration);
          return true;
        }
        if (_armFromRecentDisconnect(event.occurredAt)) {
          _wakeGraceUntil = _now().toUtc().add(sleepGraceDuration);
          return true;
        }
        return false;
    }
  }

  /// Clears a latched sleep gate when the System event subscription drops or
  /// the app visibly resumes, so wake recovery and handovers never stay wedged.
  bool onSleepTrackingLost() {
    if (!_sleeping) return false;
    _sleeping = false;
    _wakeGraceUntil = _now().toUtc().add(sleepGraceDuration);
    return true;
  }

  WindowsUplinkChange confirm(
    String token,
    String key, {
    bool linkRestored = false,
  }) {
    _setBaseline(token, key, live: !linkRestored);
    return _pending = linkRestored
        ? WindowsUplinkChange.linkRestored(token)
        : WindowsUplinkChange.handover(token);
  }

  WindowsUplinkChange? changed(
    WindowsVpnProfileState state,
    String? key,
    String? confirming,
  ) {
    final token = state.snapshotToken;
    if (token != _baseline?.token) clear();
    if (token == null) return null;
    if (!armed) {
      if (state.status == WindowsVpnStatus.connected &&
          key != null &&
          key.isNotEmpty) {
        connected(token, key);
      }
      return null;
    }
    if (_sleeping) {
      if (key == '') {
        _cancelPending();
        _lostLink = true;
      }
      if (state.status == WindowsVpnStatus.disconnected) {
        _wakeRecovery = true;
      }
      discardCandidate();
      return null;
    }
    final now = _now().toUtc();
    final inWakeGrace =
        _wakeGraceUntil != null && !now.isAfter(_wakeGraceUntil!);
    if (!inWakeGrace) _wakeGraceUntil = null;
    // Windows keeps the saved profile token after a Settings disconnect.
    // Only an observed empty route or sleep transition can arm recovery for
    // a stopped provider.
    if (key == '') {
      _cancelPending();
      _lostLink = true;
    }
    if (state.status == WindowsVpnStatus.disconnected &&
        inWakeGrace &&
        _pending == null) {
      _wakeRecovery = true;
    }
    if (state.status == WindowsVpnStatus.connecting) {
      clear();
      return null;
    }
    if (state.status == WindowsVpnStatus.disconnected &&
        !_lostLink &&
        !_wakeRecovery &&
        _pending == null) {
      final previousKey = _baseline?.key ?? '';
      clear();
      _recentDisconnect = (token: token, key: previousKey, at: now);
      return null;
    }
    if (key == null || key.isEmpty) {
      discardCandidate();
      return null;
    }
    // A live provider on a restored route has survived this outage or sleep.
    if (state.status == WindowsVpnStatus.connected) {
      _lostLink = false;
      _wakeRecovery = false;
      if (_baseline != null && _baseline!.key.isEmpty) {
        _baseline = (token: token, key: key);
      }
    }
    if (key == _baseline?.key && !_lostLink && !_wakeRecovery) {
      discardCandidate();
      return null;
    }
    if (_candidate != key) {
      _confirmation?.cancel();
      _candidate = key;
      _confirmation = Timer(
        _wakeRecovery ? wakeConfirmDuration : confirmDuration,
        _requestSample,
      );
      return null;
    }
    if (confirming != key || state.status == WindowsVpnStatus.disconnecting) {
      return null;
    }
    return confirm(
      token,
      key,
      linkRestored: state.status == WindowsVpnStatus.disconnected,
    );
  }
}
