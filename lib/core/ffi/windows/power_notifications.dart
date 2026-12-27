import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:win32/win32.dart';

enum WindowsPowerEventKind { enteringSleep, exitingSleep }

final class WindowsPowerEvent {
  const WindowsPowerEvent(this.kind, this.occurredAt);

  final WindowsPowerEventKind kind;
  final DateTime occurredAt;
}

const _evtRenderEventValues = 0;
const _evtRenderContextSystem = 1;
const _evtSubscribeToFutureEvents = 1;
const _evtSystemEventIdIndex = 2;
const _evtSystemTimeCreatedIndex = 8;
const _evtVariantSize = 16;
const _evtVariantTypeMask = 0x7f;
const _evtVarTypeUInt16 = 6;
const _evtVarTypeFileTime = 17;
// 100-nanosecond intervals between 1601-01-01T00:00:00Z and 1970-01-01T00:00:00Z.
const _windowsToUnixEpochTicks = 116444736000000000;
const _initialRenderBufferBytes = 4096;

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
final _createRenderContext = _eventLog
    .lookupFunction<
      Pointer<Void> Function(Uint32, Pointer<Pointer<Utf16>>, Uint32),
      Pointer<Void> Function(int, Pointer<Pointer<Utf16>>, int)
    >('EvtCreateRenderContext');
final _render = _eventLog
    .lookupFunction<
      Int32 Function(
        Pointer<Void>,
        Pointer<Void>,
        Uint32,
        Uint32,
        Pointer<Void>,
        Pointer<Uint32>,
        Pointer<Uint32>,
      ),
      int Function(
        Pointer<Void>,
        Pointer<Void>,
        int,
        int,
        Pointer<Void>,
        Pointer<Uint32>,
        Pointer<Uint32>,
      )
    >('EvtRender');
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

/// Parses a rendered `EvtRenderContextSystem` (`EvtRenderEventValues`) variant
/// buffer into a sleep-entry or wake event.
@visibleForTesting
WindowsPowerEvent? parseWindowsPowerSystemProperties(
  Uint8List bytes,
  int propertyCount, {
  DateTime Function()? fallbackNow,
}) {
  if (propertyCount <= _evtSystemTimeCreatedIndex ||
      bytes.length < propertyCount * _evtVariantSize) {
    return null;
  }
  final data = ByteData.sublistView(bytes);
  const idOffset = _evtSystemEventIdIndex * _evtVariantSize;
  final idType =
      data.getUint32(idOffset + 12, Endian.little) & _evtVariantTypeMask;
  if (idType != _evtVarTypeUInt16) return null;
  final eventId = data.getUint16(idOffset, Endian.little);
  final kind = switch (eventId) {
    42 || 506 => WindowsPowerEventKind.enteringSleep,
    107 || 507 || 1 => WindowsPowerEventKind.exitingSleep,
    _ => null,
  };
  if (kind == null) return null;

  const timeOffset = _evtSystemTimeCreatedIndex * _evtVariantSize;
  final timeType =
      data.getUint32(timeOffset + 12, Endian.little) & _evtVariantTypeMask;
  DateTime? occurredAt;
  if (timeType == _evtVarTypeFileTime) {
    final fileTime = data.getUint64(timeOffset, Endian.little);
    if (fileTime >= _windowsToUnixEpochTicks) {
      occurredAt = DateTime.fromMicrosecondsSinceEpoch(
        (fileTime - _windowsToUnixEpochTicks) ~/ 10,
        isUtc: true,
      );
    }
  }
  return WindowsPowerEvent(
    kind,
    occurredAt ?? (fallbackNow?.call().toUtc() ?? DateTime.now().toUtc()),
  );
}

/// Streams Windows sleep / Modern Standby entry and exit transitions from the
/// System event log (Kernel-Power 42/107/506/507 and Power-Troubleshooter 1).
Stream<WindowsPowerEvent> windowsPowerNotifications({
  void Function()? onReady,
}) => Stream.multi((events) {
  if (!Platform.isWindows) {
    events.addError(
      UnsupportedError('Windows power notifications require Windows'),
    );
    events.close();
    return;
  }
  final stop = CreateEvent(null, true, false, null);
  if (!stop.value.isValid) {
    events.addError(OSError('CreateEvent', stop.error));
    events.close();
    return;
  }
  final port = ReceivePort()
    ..listen((message) {
      if (message == null) {
        onReady?.call();
      } else if (message is WindowsPowerEvent) {
        events.add(message);
      }
    });
  var finished = false;
  final done = _watch(port.sendPort, stop.value.address)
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

Future<void> _watch(SendPort output, int stop) => Isolate.run(
  () => using((arena) {
    final ready = CreateEvent(null, true, true, null);
    if (!ready.value.isValid) throw OSError('CreateEvent', ready.error);
    try {
      final renderContext = _createRenderContext(
        0,
        nullptr,
        _evtRenderContextSystem,
      );
      if (renderContext == nullptr) {
        throw OSError('EvtCreateRenderContext', GetLastError());
      }
      var bufferSize = _initialRenderBufferBytes;
      var buffer = calloc<Uint8>(bufferSize);
      try {
        const query =
            "*[System[(Provider[@Name='Microsoft-Windows-Kernel-Power'] and "
            '(EventID=42 or EventID=107 or EventID=506 or EventID=507)) or '
            "(Provider[@Name='Microsoft-Windows-Power-Troubleshooter'] and "
            'EventID=1)]]';
        final subscription = _subscribe(
          nullptr,
          ready.value.cast(),
          'System'.toNativeUtf16(allocator: arena),
          query.toNativeUtf16(allocator: arena),
          nullptr,
          nullptr,
          nullptr,
          _evtSubscribeToFutureEvents,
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
          final bufferUsed = arena<Uint32>();
          final propertyCount = arena<Uint32>();
          var initial = true;
          while (true) {
            final wait = WaitForMultipleObjects(2, waits, false, INFINITE);
            if (wait.value == WAIT_OBJECT_0) return;
            if (wait.value != WAIT_EVENT(WAIT_OBJECT_0 + 1)) {
              throw OSError('WaitForMultipleObjects', wait.error);
            }
            final reset = ResetEvent(ready.value);
            if (!reset.value) throw OSError('ResetEvent', reset.error);
            while (_next(subscription, 16, records, INFINITE, 0, count) != 0) {
              try {
                for (var i = 0; i < count.value; i++) {
                  final record = records[i];
                  var rendered = _render(
                    renderContext,
                    record,
                    _evtRenderEventValues,
                    bufferSize,
                    buffer.cast(),
                    bufferUsed,
                    propertyCount,
                  );
                  if (rendered == 0) {
                    final error = GetLastError();
                    if (error != ERROR_INSUFFICIENT_BUFFER) {
                      throw OSError('EvtRender', error);
                    }
                    final needed = bufferUsed.value;
                    if (needed <= bufferSize) {
                      throw OSError('EvtRender', ERROR_INSUFFICIENT_BUFFER);
                    }
                    final grown = calloc<Uint8>(needed);
                    calloc.free(buffer);
                    buffer = grown;
                    bufferSize = needed;
                    rendered = _render(
                      renderContext,
                      record,
                      _evtRenderEventValues,
                      bufferSize,
                      buffer.cast(),
                      bufferUsed,
                      propertyCount,
                    );
                    if (rendered == 0) {
                      throw OSError('EvtRender', GetLastError());
                    }
                  }
                  final parsed = parseWindowsPowerSystemProperties(
                    buffer.asTypedList(bufferUsed.value),
                    propertyCount.value,
                  );
                  if (parsed != null) output.send(parsed);
                }
              } finally {
                for (var i = 0; i < count.value; i++) {
                  _close(records[i]);
                }
              }
            }
            final error = GetLastError();
            if (error != ERROR_NO_MORE_ITEMS) throw OSError('EvtNext', error);
            if (initial) {
              output.send(null);
              initial = false;
            }
          }
        } finally {
          _close(subscription);
        }
      } finally {
        calloc.free(buffer);
        _close(renderContext);
      }
    } finally {
      CloseHandle(ready.value);
    }
  }),
);
