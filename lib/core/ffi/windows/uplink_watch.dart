import 'dart:async';

import 'package:onexray/core/ffi/windows/model.dart';
import 'package:onexray/core/pigeon/flutter_api.dart';
import 'package:onexray/core/pigeon/messages.g.dart';

typedef WindowsVpnUplinkBaseline = ({String token, String key});

/// Tracks only a confirmed provider session. Two identical samples debounce a
/// handover. Vole may stop the old session before the new route is ready.
class WindowsVpnUplinkWatch {
  WindowsVpnUplinkWatch(this._requestSample);

  final void Function() _requestSample;
  Timer? _confirmation;
  WindowsVpnUplinkBaseline? _baseline;
  String? _candidate;
  bool _sessionLive = false;
  bool _lostLink = false;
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
    // Windows keeps the saved profile token after a Settings disconnect.
    // Only an observed empty route can arm recovery for a stopped provider.
    if (key == '') {
      _cancelPending();
      _lostLink = true;
    }
    if (state.status == WindowsVpnStatus.connecting ||
        (state.status == WindowsVpnStatus.disconnected &&
            !_lostLink &&
            _pending == null)) {
      clear();
      return null;
    }
    if (key == null || key.isEmpty) {
      discardCandidate();
      return null;
    }
    // A live provider on a restored route has survived this outage.
    if (state.status == WindowsVpnStatus.connected) _lostLink = false;
    if (key == _baseline?.key && !_lostLink) {
      discardCandidate();
      return null;
    }
    if (_candidate != key) {
      _confirmation?.cancel();
      _candidate = key;
      _confirmation = Timer(const Duration(milliseconds: 300), _requestSample);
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
