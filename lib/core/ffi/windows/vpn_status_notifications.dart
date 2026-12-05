import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

final _eventLog = DynamicLibrary.open('wevtapi.dll');
final _subscribe = _eventLog
    .lookupFunction<
      Pointer<Void> Function(
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Utf16>,
        Pointer<Utf16>,
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Void>,
        Uint32,
      ),
      Pointer<Void> Function(
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Utf16>,
        Pointer<Utf16>,
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Void>,
        int,
      )
    >('EvtSubscribe');
final _next = _eventLog
    .lookupFunction<
      Int32 Function(
        Pointer<Void>,
        Uint32,
        Pointer<Pointer<Void>>,
        Uint32,
        Uint32,
        Pointer<Uint32>,
      ),
      int Function(
        Pointer<Void>,
        int,
        Pointer<Pointer<Void>>,
        int,
        int,
        Pointer<Uint32>,
      )
    >('EvtNext');
final _close = _eventLog
    .lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
      'EvtClose',
    );

/// Signals once after registration and again when Windows reports a RAS
/// connection attempt, success, failure or termination for this profile.
Stream<void> windowsVpnStatusNotifications(String profileName) =>
    Stream.multi((events) {
      final stop = CreateEvent(null, true, false, null);
      if (!stop.value.isValid) {
        events.addError(OSError('CreateEvent', stop.error));
        events.close();
        return;
      }
      final port = ReceivePort()..listen((_) => events.add(null));
      var finished = false;
      final done = _watch(profileName, port.sendPort, stop.value.address)
          .catchError((Object error, StackTrace trace) {
            events.addError(error, trace);
          })
          .whenComplete(() {
            finished = true;
            port.close();
            CloseHandle(stop.value);
            events.close();
          });
      events.onCancel = () {
        port.close();
        if (!finished) SetEvent(stop.value);
        return done;
      };
    });

// Keep the subscription and its event handles on the worker thread. Windows
// wakes the wait only for matching records or cancellation.
Future<void> _watch(
  String profileName,
  SendPort changed,
  int stop,
) => Isolate.run(
  () => using((arena) {
    // EvtNext must drain the initial result set to arm future wakeups.
    final ready = CreateEvent(null, true, true, null);
    if (!ready.value.isValid) throw OSError('CreateEvent', ready.error);
    try {
      // Both profile names are OneXray constants. Classic RasClient records
      // put the profile name in different EventData positions by event ID.
      final query =
          "*[System[Provider[@Name='RasClient'] and "
          '(EventID=20221 or EventID=20222 or EventID=20225 or '
          "EventID=20226 or EventID=20227)] and EventData[Data='$profileName']]";
      final subscription = _subscribe(
        nullptr,
        ready.value.cast(),
        'Application'.toNativeUtf16(allocator: arena),
        query.toNativeUtf16(allocator: arena),
        nullptr,
        nullptr,
        nullptr,
        1, // EvtSubscribeToFutureEvents
      );
      if (subscription == nullptr) {
        throw OSError('EvtSubscribe', GetLastError());
      }
      try {
        final waits = arena<Pointer>(2);
        waits[0] = Pointer.fromAddress(stop);
        waits[1] = ready.value;
        final records = arena<Pointer<Void>>(16);
        final count = arena<Uint32>();
        var initial = true;
        while (true) {
          final wait = WaitForMultipleObjects(2, waits, false, INFINITE);
          if (wait.value == WAIT_OBJECT_0) return;
          if (wait.value != WAIT_EVENT(WAIT_OBJECT_0 + 1)) {
            throw OSError('WaitForMultipleObjects', wait.error);
          }
          // Reset before draining so an arrival during the drain stays signaled.
          final reset = ResetEvent(ready.value);
          if (!reset.value) throw OSError('ResetEvent', reset.error);
          var received = false;
          while (_next(subscription, 16, records, INFINITE, 0, count) != 0) {
            for (var i = 0; i < count.value; i++) {
              _close(records[i]);
            }
            received = true;
          }
          final error = GetLastError();
          if (error != ERROR_NO_MORE_ITEMS) throw OSError('EvtNext', error);
          // Windows is ready for future signals after the first drain.
          // Snapshot only then, so an immediate dial cannot fall in the gap.
          if (initial || received) changed.send(null);
          initial = false;
        }
      } finally {
        _close(subscription);
      }
    } finally {
      CloseHandle(ready.value);
    }
  }),
);
