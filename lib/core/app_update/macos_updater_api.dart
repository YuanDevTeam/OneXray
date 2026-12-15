import 'package:onexray/core/pigeon/flutter_api.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/core/tools/platform.dart';

/// Thin Pigeon client for macOS SE's Sparkle 2 native updater.
final class MacOSAppUpdaterApi {
  final MacOSAppUpdateHostApi _api = MacOSAppUpdateHostApi();

  Stream<NativeAppUpdateState> get states =>
      AppFlutterApi().macosAppUpdateStateController.stream;

  Future<bool> isSupported() async {
    if (!AppPlatform.isMacOS) return false;
    return _api.isSupported();
  }

  Future<NativeAppUpdateState> readState() async {
    if (!AppPlatform.isMacOS) {
      return NativeAppUpdateState(stage: NativeAppUpdateStage.idle);
    }
    return _api.readState();
  }

  Future<void> startUpdate() async {
    if (!AppPlatform.isMacOS) {
      throw UnsupportedError('macOS native updater is unavailable');
    }
    await _api.startUpdate();
  }

  Future<void> installAndRelaunch() async {
    if (!AppPlatform.isMacOS) {
      throw UnsupportedError('macOS native updater is unavailable');
    }
    await _api.installAndRelaunch();
  }

  Future<void> cancelPendingUpdate() async {
    if (!AppPlatform.isMacOS) return;
    await _api.cancelPendingUpdate();
  }
}
