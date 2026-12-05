import 'dart:async';

import 'package:onexray/core/ffi/windows/model.dart';

/// Tracks only a confirmed provider session. Two identical samples debounce a
/// handover. Vole may stop the old session before the new route is ready.
class WindowsVpnUplinkWatch {
  WindowsVpnUplinkWatch(this._requestSample);

  final void Function() _requestSample;
  Timer? _confirmation;
  String? _token, _baseline, _candidate;
  bool _lostLink = false;

  bool get armed => _token != null;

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
    discardCandidate();
    _token = _baseline = null;
    _lostLink = false;
  }

  void connected(String token, String key) {
    clear();
    _token = token;
    _baseline = key;
  }

  bool changed(WindowsVpnProfileState state, String key, String? confirming) {
    final token = state.snapshotToken;
    if (token != _token) clear();
    if (token == null) return false;
    if (!armed) {
      if (state.status == WindowsVpnStatus.connected && key.isNotEmpty) {
        connected(token, key);
      }
      return false;
    }
    if (state.status == WindowsVpnStatus.connecting) return false;
    if (key.isEmpty) {
      _lostLink = true;
      discardCandidate();
      return false;
    }
    if (key == _baseline &&
        (!_lostLink || state.status == WindowsVpnStatus.connected)) {
      _lostLink = false;
      discardCandidate();
      // A stopping provider may report the old route until the interface goes down.
      if (state.status == WindowsVpnStatus.disconnected) clear();
      return false;
    }
    if (_candidate != key) {
      _confirmation?.cancel();
      _candidate = key;
      _confirmation = Timer(const Duration(milliseconds: 300), _requestSample);
      return false;
    }
    if (confirming != key || state.status == WindowsVpnStatus.disconnecting) {
      return false;
    }
    connected(token, key);
    return true;
  }
}
