import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:macos_window_utils/macos_window_utils.dart';
import 'package:onexray/core/constants/preferences.dart';
import 'package:onexray/core/desktop_window/native_window.dart';
import 'package:onexray/core/tools/logger.dart';
import 'package:onexray/core/tools/platform.dart';
import 'package:nativeapi/nativeapi.dart' show Application;
import 'package:window_manager/window_manager.dart';

final class WindowService {
  static final WindowService _singleton = WindowService._internal();

  factory WindowService() => _singleton;

  WindowService._internal()
    : this._(
        resolveDesktopWindow,
        Application.instance.setDockIconVisible,
        AppPlatform.isDesktop,
        AppPlatform.isMacOS,
        AppPlatform.isLinux,
        _requestAppExit,
      );

  WindowService._(
    this._readWindow,
    this._setDockIconVisible,
    this._isDesktop,
    this._isMacOS,
    this._isLinux,
    this._requestExit,
  );

  @visibleForTesting
  WindowService.forTesting({
    required Window? Function() readWindow,
    required bool Function(bool) setDockIconVisible,
    bool isDesktop = true,
    bool isMacOS = true,
    bool isLinux = false,
    Future<void> Function()? requestExit,
  }) : this._(
         readWindow,
         setDockIconVisible,
         isDesktop,
         isMacOS,
         isLinux,
         requestExit ?? _requestAppExit,
       );

  final Window? Function() _readWindow;
  final bool Function(bool) _setDockIconVisible;
  final bool _isDesktop;
  final bool _isMacOS;
  final bool _isLinux;
  final Future<void> Function() _requestExit;
  Window? _window;
  ListenerId? _listenerId;
  final _titlebarHeight = ValueNotifier<double?>(null);

  //==========================
  var _initialized = false;
  var _closeToTray = false;
  var _hasSidebarMaterial = false;
  Brightness? _brightness;

  bool get hasSidebarMaterial => _hasSidebarMaterial;
  double? get titlebarHeight => _titlebarHeight.value;
  ValueListenable<double?> get titlebarChanges => _titlebarHeight;
  Window? get nativeWindow => _window;

  Window get _target => _window ??=
      _readWindow() ??
      (throw StateError('The desktop application window is unavailable'));

  /// Configure the window before showing either Setup or the main shell.
  Future<void> prepare({required Size size, required Size minimumSize}) async {
    if (!_isDesktop) return;
    _hasSidebarMaterial = false;
    _titlebarHeight.value = null;
    _brightness = null;
    final window = _target;
    if (_isMacOS) {
      try {
        // nativeapi owns the window events; avoid a second NSWindowDelegate.
        await WindowManipulator.initialize(enableWindowDelegate: false);
        await WindowManipulator.setMaterial(NSVisualEffectViewMaterial.sidebar);
        _hasSidebarMaterial = true;
      } catch (error, stackTrace) {
        ygLogger('initialize window material failed: $error\n$stackTrace');
      }
    }
    // Linux uses the system caption and resize frame. Native macOS chrome
    // retains AppKit gestures; other windows use the plugin's Flutter caption.
    window.titleBarStyle = _hasSidebarMaterial || _isLinux
        ? TitleBarStyle.normal
        : TitleBarStyle.hidden;
    window.isWindowControlButtonsVisible = true;
    if (_hasSidebarMaterial) {
      window.setContentUnderTitleBar(true);
      window.backgroundColor = const Color(0x00000000).toNative();
    }
    window.setSize(size.toNative(), false);
    window.minimumSize = minimumSize.toNative();
    window.center();
    await refreshTitlebarHeight();
    _listen();
  }

  /// Window geometry changes on resize and fullscreen transitions, not a timer.
  Future<double?> refreshTitlebarHeight() async {
    if (!_hasSidebarMaterial) return titlebarHeight;
    try {
      _titlebarHeight.value = _target.isFullScreen
          ? 0
          : await WindowManipulator.getTitlebarHeight();
    } catch (error, stackTrace) {
      ygLogger('read window titlebar height failed: $error\n$stackTrace');
    }
    return titlebarHeight;
  }

  void _listen() {
    _listenerId ??= _target.addListener((event) async {
      if (event is WindowCloseRequestedEvent) {
        if (_closeToTray) {
          event.request.cancel();
          await hide();
        } else if (_isMacOS) {
          // Closing the last window on macOS leaves the process alive.
          event.request.cancel();
          await quit();
        }
      } else if (event is WindowResizedEvent ||
          event is WindowEnteredFullScreenEvent ||
          event is WindowExitedFullScreenEvent) {
        await refreshTitlebarHeight();
      }
    });
  }

  void enableCloseToTray() => _closeToTray = true;

  Future<void> quit() => _requestExit();

  static Future<void> _requestAppExit() async {
    await ServicesBinding.instance.exitApplication(AppExitType.cancelable);
  }

  /// Receives the resolved Flutter brightness, including system-theme changes.
  Future<void> updateAppearance(Brightness brightness) async {
    if (!_hasSidebarMaterial || _brightness == brightness) return;
    _brightness = brightness;
    try {
      await WindowManipulator.overrideMacOSBrightness(
        dark: brightness == Brightness.dark,
      );
    } catch (error, stackTrace) {
      _brightness = null;
      ygLogger('update window appearance failed: $error\n$stackTrace');
    }
  }

  Future<void> asyncInit() async {
    if (!_isDesktop || _initialized) {
      return;
    }
    _listen();
    _initialized = true;

    final hideDockIcon = await PreferencesKey().readHideDockIcon();
    await setHideDockIcon(hideDockIcon);
  }

  Future<void> setHideDockIcon(bool hidden) async {
    if (!_isDesktop) return;
    if (_isMacOS) {
      if (!_setDockIconVisible(!hidden)) {
        throw StateError('Unable to update Dock icon visibility');
      }
    } else {
      _target.isVisibleInTaskbar = !hidden;
    }
  }

  Future<void> showAndFocus() async {
    if (!_isDesktop) {
      return;
    }
    final window = _target;
    if (window.isMinimized) window.restore();
    window.show();
    window.focus();
  }

  Future<void> hide() async {
    if (!_isDesktop) {
      return;
    }
    _target.hide();
  }

  void dispose() {
    final listenerId = _listenerId;
    if (listenerId != null) {
      _window?.removeListener(listenerId);
      _listenerId = null;
    }
    _initialized = false;
    _closeToTray = false;
  }
}
