import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef _Callback = Void Function(Pointer<Void>, Pointer<Void>, Int32);
typedef _RegisterNative = Uint32 Function(
  Uint16,
  Pointer<NativeFunction<_Callback>>,
  Pointer<Void>,
  Uint8,
  Pointer<Pointer<Void>>,
);
typedef _Register = int Function(
  int,
  Pointer<NativeFunction<_Callback>>,
  Pointer<Void>,
  int,
  Pointer<Pointer<Void>>,
);

final _ipHelper = DynamicLibrary.open('iphlpapi.dll');

/// Subscribe from the full-trust Flutter process. The OS owns each callback
/// row and may release it before Dart runs, so deliver only a change signal.
void Function() listenWindowsUplinkChanges(void Function() onChange) {
  final cancel = _ipHelper
      .lookupFunction<
        Uint32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('CancelMibChangeNotify2');
  final handles = <Pointer<Void>>[];
  void Function()? listener = onChange;
  void onNotification(Pointer<Void> _, Pointer<Void> _, int _) {
    listener?.call();
  }

  final callback = NativeCallable<_Callback>.listener(onNotification);

  void unregister() {
    handles.removeWhere((handle) => cancel(handle) == 0);
    if (handles.isEmpty) {
      callback.close();
    } else {
      // Windows can still invoke the trampoline for a live handle.
      Timer(const Duration(seconds: 5), unregister);
    }
  }

  void dispose() {
    if (listener == null) return;
    listener = null;
    unregister();
  }

  try {
    using((arena) {
      final handle = arena<Pointer<Void>>();
      for (final name in const [
        'NotifyRouteChange2',
        'NotifyIpInterfaceChange',
        'NotifyUnicastIpAddressChange',
      ]) {
        final register = _ipHelper.lookupFunction<_RegisterNative, _Register>(
          name,
        );
        handle.value = nullptr;
        // AF_UNSPEC covers both families. The caller reads its own initial
        // snapshot after registration, so no initial notification is needed.
        final error = register(0, callback.nativeFunction, nullptr, 0, handle);
        if (error != 0 || handle.value == nullptr) throw OSError(name, error);
        handles.add(handle.value);
      }
    });
  } catch (_) {
    dispose();
    rethrow;
  }
  return dispose;
}
