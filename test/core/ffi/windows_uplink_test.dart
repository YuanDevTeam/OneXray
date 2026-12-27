import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/ffi/windows/model.dart';
import 'package:onexray/core/ffi/windows/msix_ffi_api.dart';
import 'package:onexray/core/ffi/windows/native_api.dart';
import 'package:onexray/core/ffi/windows/power_notifications.dart';
import 'package:onexray/core/ffi/windows/uplink_notifications.dart';
import 'package:onexray/core/ffi/windows/vpn_status_notifications.dart';
import 'package:onexray/core/pigeon/flutter_api.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/core/pigeon/model.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/connect/runtime_host.dart';

import '../../support/fake_windows_core_process.dart';

const _window = Duration(milliseconds: 200);
const _confirm = Duration(milliseconds: 300);
const _wakeConfirm = Duration(seconds: 1);

void main() {
  _testSession(
    'one route notification confirms a handover after an idle period',
    (tester, session) async {
      await tester.pump(const Duration(seconds: 5));
      expect(session.statusReads, 1);
      expect(session.samples, 1);
      session.key = 'wifi';
      session.signal!();
      await tester.pump(const Duration(milliseconds: 199));
      expect(session.samples, 1);
      await tester.pump(const Duration(milliseconds: 1));
      expect(session.samples, 2);
      await tester.pump(const Duration(milliseconds: 299));
      expect(session.restarts, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      expect(session.restarts, [session.token]);
      // The VPN's own routes can also generate notifications.
      session.signal!();
      await tester.pump(_window);
      await tester.pump(_confirm);
      expect(session.restarts, [session.token]);
      session.key = 'dock'; // Wi-Fi can stay up when Ethernet wins.
      session.signal!();
      await tester.pump(_window);
      await tester.pump(_confirm);
      expect(session.restarts, [session.token, session.token]);
    },
  );

  _testSession('bursts are bounded and a transient candidate is discarded', (
    tester,
    session,
  ) async {
    session.key = 'wifi';
    for (var i = 0; i < 4; i++) {
      session.signal!();
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(session.samples, 2);
    session.key = 'dock';
    session.signal!();
    await tester.pump(_window);
    await tester.pump(_confirm);
    expect(session.restarts, isEmpty);
  });

  _testSession('a sample begun before the confirmation timer cannot confirm', (
    tester,
    session,
  ) async {
    session.key = 'wifi';
    session.signal!();
    await tester.pump(_window);
    final blocked = session.nextRead = Completer<String>();
    session.signal!();
    await tester.pump(_window);
    await tester.pump(const Duration(milliseconds: 100));
    session.key = 'dock';
    blocked.complete('wifi');
    await tester.pump();
    expect(session.samples, 4);
    expect(session.restarts, isEmpty);
  });

  _testSession('a notification during a pending sample gets a fresh read', (
    tester,
    session,
  ) async {
    final blocked = session.nextRead = Completer<String>();
    session.signal!();
    await tester.pump(_window);
    expect(session.samples, 2);
    session.key = 'wifi';
    session.signal!();
    await tester.pump(_window);
    expect(session.samples, 2);
    blocked.complete('dock');
    await tester.pump();
    expect(session.samples, 3);
    await tester.pump(_confirm);
    expect(session.restarts, [session.token]);
  });

  _testSession(
    'a Windows Settings disconnect cancels a handover awaiting confirmation',
    (tester, session) async {
      session.key = 'wifi';
      session.signal!();
      await tester.pump(_window);
      expect(session.restarts, isEmpty);

      // Windows keeps the profile token and the new physical route.
      session.status = 'disconnected';
      session.statusEvents.add(null);
      await tester.pump();
      expect(session.notified.last, VpnStatus.disconnected);
      await tester.pump(_confirm);
      expect(session.restarts, isEmpty);

      session.key = 'dock';
      session.signal!();
      await tester.pump(_window);
      await tester.pump(_confirm);
      expect(session.restarts, isEmpty);
    },
  );

  _testSession(
    'a live provider on a restored route cannot reuse that loss after a Settings disconnect',
    (tester, session) async {
      session.key = '';
      session.signal!();
      await tester.pump(_window);
      session.key = 'wifi';
      session.signal!();
      await tester.pump(_window);
      session.status = 'disconnected';
      session.statusEvents.add(null);
      await tester.pump();
      await tester.pump(_confirm);
      expect(session.restarts, isEmpty);
    },
  );

  _testSession(
    'a stopped provider can recover when the physical route returns',
    (tester, session) async {
      session.status = 'disconnecting';
      session.signal!();
      await tester.pump(_window);
      session.status = 'disconnected';
      session.key = '';
      session.signal!();
      await tester.pump(_window);
      await tester.pump(_confirm);
      expect(session.restarts, isEmpty);
      session.key = 'wifi';
      session.signal!();
      await tester.pump(_window);
      await tester.pump(_confirm);
      expect(session.restarts, [session.token]);
      final recovery = session.changes.single;
      expect(
        recovery.canRestart(session.token, VpnStatus.disconnected),
        isTrue,
      );
      await session.api.observeVpnStatus();
      expect(session.changes, hasLength(1));
      expect(
        recovery.canRestart(session.token, VpnStatus.disconnected),
        isTrue,
      );

      session.status = 'connected';
      await session.api.observeVpnStatus();
      session.status =
          'disconnected'; // Ordinary system stop on a working link.
      session.statusEvents.add(null);
      await tester.pump();
      session.key = 'dock';
      session.signal!();
      await tester.pump(_window);
      await tester.pump(_confirm);
      expect(session.restarts, [session.token]);
      expect(
        recovery.canRestart(session.token, VpnStatus.disconnected),
        isFalse,
      );
    },
  );

  _testSession(
    'losing the restored route revokes a queued recovery until it returns',
    (tester, session) async {
      session.status = 'disconnected';
      session.key = '';
      await session.api.observeVpnStatus();
      session.key = 'wifi';
      await session.api.observeVpnStatus();
      await tester.pump(_confirm);
      final first = session.changes.single;
      await session.api.observeVpnStatus();

      session.key = '';
      await session.api.observeVpnStatus();
      expect(first.canRestart(session.token, VpnStatus.disconnected), isFalse);
      session.key = 'wifi';
      await session.api.observeVpnStatus();
      await tester.pump(_confirm);
      expect(session.changes, hasLength(2));
      expect(
        session.changes.last.canRestart(session.token, VpnStatus.disconnected),
        isTrue,
      );
    },
  );

  _testSession(
    'restoring the same physical route can recover a stopped provider',
    (tester, session) async {
      session.key = '';
      session.signal!();
      await tester.pump(_window);
      session.status = 'disconnected';
      session.statusEvents.add(null);
      await tester.pump();
      expect(session.restarts, isEmpty);

      session.key = 'dock';
      session.signal!();
      await tester.pump(_window);
      expect(session.restarts, isEmpty);
      await tester.pump(_confirm);
      expect(session.restarts, [session.token]);
      expect(
        session.changes.single.canRestart(
          session.token,
          VpnStatus.disconnected,
        ),
        isTrue,
      );
    },
  );

  _testSession('user cancellation and disposal discard pending confirmations', (
    tester,
    session,
  ) async {
    session.key = 'wifi';
    session.signal!();
    await tester.pump(_window);
    session.api.cancelUplinkRecovery();
    await tester.pump(_confirm);
    expect(session.restarts, isEmpty);
    final oldSignal = session.signal!;
    session.api.disposeVpnStatus();
    expect(session.stops, 1);
    await session.api.observeVpnStatus();
    final samples = session.samples;
    session.key = 'dock';
    oldSignal();
    await tester.pump(_window);
    await tester.pump(_confirm);
    expect(session.samples, samples);
    expect(session.restarts, isEmpty);
  });

  _testSession('a new profile cannot confirm an earlier session candidate', (
    tester,
    session,
  ) async {
    session.key = 'wifi';
    session.signal!();
    await tester.pump(_window);
    session.token = 'vole-session-v2:${'b' * 64}';
    await tester.pump(_confirm);
    expect(session.restarts, isEmpty);
    session.key = 'dock';
    session.signal!();
    await tester.pump(_window);
    await tester.pump(_confirm);
    expect(session.restarts, [session.token]);
  });

  _testSession(
    'failed uplink registration retries without querying a stable VPN',
    (tester, session) async {
      session.key = 'wifi';
      await tester.pump(const Duration(seconds: 10));
      expect(session.statusReads, 1);
      expect(session.samples, 1);
      session.registrationUnavailable = false;
      await tester.pump(const Duration(seconds: 10));
      expect(session.signal, isNotNull);
      await tester.pump(_confirm);
      expect(session.restarts, [session.token]);
      final samples = session.samples;
      await tester.pump(const Duration(minutes: 1));
      expect(session.samples, samples);
    },
    failRegistration: true,
  );

  _testSession('a transient uplink read failure gets one delayed retry', (
    tester,
    session,
  ) async {
    session.key = 'wifi';
    session.signal!();
    await tester.pump(_window);
    final blocked = session.nextRead = Completer<String>();
    await tester.pump(_confirm);
    blocked.completeError(StateError('temporarily unavailable'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(session.restarts, isEmpty);
    await tester.pump(_confirm);
    expect(session.restarts, [session.token]);
  });

  _testSession(
    'tray notifications and returning to the foreground both sample the route',
    (tester, session) async {
      final binding = tester.binding;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      session.key = 'wifi';
      session.signal!();
      await tester.pump(_window);
      await tester.pump(_confirm);
      expect(session.restarts, [session.token]);
      session.key = 'new network identity';
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(_window);
      await tester.pump(_confirm);
      expect(session.restarts, [session.token, session.token]);
    },
  );

  _testSession(
    'a late route event during an explicit stop cannot restart the VPN',
    (tester, session) async {
      final gate = session.stopReply = Completer<void>();
      final stopping = session.api.stopVpn();
      await tester.pump();
      session.key = 'wifi';
      session.statusEvents.add(null);
      session.signal!();
      await tester.pump(_window);
      session.status = 'disconnected';
      gate.complete();
      await stopping;
      await tester.pump();
      expect(session.statusReads, 2); // Process the queued events after stop.
      await tester.pump(_confirm);
      expect(session.statusReads, 3); // Delayed WinRT snapshot.
      expect(session.samples, 1);
      expect(session.restarts, isEmpty);
    },
  );

  _testSession('status events during a snapshot queue a fresh profile read', (
    tester,
    session,
  ) async {
    session.status = 'disconnecting';
    final pending = session.nextStatus = Completer<void>();
    session.statusEvents.add(null);
    await tester.pump();
    session.status = 'disconnected';
    session.statusEvents.add(null);
    await tester.pump();
    expect(session.statusReads, 2);
    pending.complete();
    await tester.pump();
    expect(session.statusReads, 3);
    expect(session.notified, [
      VpnStatus.connected,
      VpnStatus.disconnecting,
      VpnStatus.disconnected,
    ]);
  });

  _testSession('a failed stop restores the true state without a RAS event', (
    tester,
    session,
  ) async {
    final gate = session.stopReply = Completer<void>();
    final stopping = session.api.stopVpn();
    await tester.pump();
    gate.completeError(StateError('disconnect rejected'));
    expect((await stopping).state, NativeVpnCommandState.failed);
    await tester.pump();
    expect(session.notified, [
      VpnStatus.connected,
      VpnStatus.disconnecting,
      VpnStatus.connected,
    ]);
    final reads = session.statusReads;
    await tester.pump(const Duration(minutes: 1));
    expect(session.statusReads, reads);
    session.key = 'wifi';
    session.signal!();
    await tester.pump(_window);
    await tester.pump(_confirm);
    expect(session.restarts, [session.token]);
  });

  for (final starting in [false, true]) {
    _testSession(
      starting
          ? 'a failed stop during startup detects a route change during the command'
          : 'a failed user stop detects a route change during the command',
      (tester, session) async {
        session.key = 'wifi';
        session.signal!();
        await tester.pump(_window);
        await tester.pump(_confirm);
        final old = session.changes.single;
        expect(old.canRestart(session.token, VpnStatus.connected), isTrue);

        // The coordinator cancels handovers before entering a user stop.
        if (!starting) session.api.cancelUplinkRecovery();
        final gate = session.stopReply = Completer<void>();
        final command = starting
            ? session.api.startVpn(
                configYaml: 'fixture',
                networkSettings: const WindowsVpnNetworkSettings(
                  ipv4Address: '172.19.0.1',
                  ipv6Address: '',
                  dnsIpv4Address: '127.0.0.1',
                  dnsIpv6Address: '',
                ),
              )
            : session.api.stopVpn();
        await tester.pump();
        expect(old.canRestart(session.token, VpnStatus.connected), isFalse);
        final reads = session.samples;
        session.key = 'cellular';
        session.signal!();
        await tester.pump(_window);
        expect(session.samples, reads);

        gate.completeError(StateError('old provider refused stop'));
        final result = await command;
        expect(result.state, NativeVpnCommandState.failed);
        expect(result.message, contains('old provider refused stop'));
        await tester.pump();
        expect(session.notified.last, VpnStatus.connected);
        await tester.pump(_confirm - const Duration(milliseconds: 1));
        expect(session.changes, [old]);
        await tester.pump(const Duration(milliseconds: 1));
        expect(session.changes, hasLength(2));
        expect(old.canRestart(session.token, VpnStatus.connected), isFalse);
        expect(
          session.changes.last.canRestart(session.token, VpnStatus.connected),
          isTrue,
        );
        session.signal!();
        await tester.pump(_window);
        await tester.pump(_confirm);
        expect(session.changes, hasLength(2));
      },
    );
  }

  _testStopInspection(
    'a failed Stop inspection detects a route change during the command',
  );
  _testStopInspection(
    'a second cancellation supersedes a failed Stop inspection',
    cancelAgain: true,
  );
  _testStopInspection(
    'a failed maintenance Stop inspection restores uplink observation',
    request: _StopRequest.maintenance,
  );
  _testStopInspection(
    'a failed clear-data Stop inspection waits for the queue to resume',
    request: _StopRequest.dataClear,
  );

  _testSession(
    'a failed stop retains the last live baseline after a status read error',
    (tester, session) async {
      final query = session.nextStatus = Completer<void>();
      session.statusEvents.add(null);
      await tester.pump();
      query.completeError(StateError('status temporarily unavailable'));
      await tester.pump();
      expect(
        session.errors.single.toString(),
        contains('temporarily unavailable'),
      );
      session.errors.clear();

      await session.rejectStop(tester, () => session.key = 'wifi');
      await tester.pump(_confirm);
      expect(session.restarts, [session.token]);
    },
  );

  _testSession('a newer cancellation supersedes a failed stop', (
    tester,
    session,
  ) async {
    await session.rejectStop(tester, () {
      session.key = 'wifi';
      session.api.cancelUplinkRecovery();
    });
    await session.api.observeVpnStatus();
    await tester.pump(_confirm);
    expect(session.notified.last, VpnStatus.connected);
    expect(session.changes, isEmpty);
  });

  _testSession(
    'a replacement session gets a fresh baseline after a failed stop',
    (tester, session) async {
      await session.rejectStop(tester, () {
        session.token = 'vole-session-v2:${'b' * 64}';
        session.key = 'wifi';
      });
      await tester.pump(_confirm);
      expect(session.changes, isEmpty);

      session.key = 'dock';
      session.signal!();
      await tester.pump(_window);
      await tester.pump(_confirm);
      expect(session.restarts, [session.token]);
    },
  );

  _testSession(
    'a failed stop cannot recover a provider that actually disconnected',
    (tester, session) async {
      await session.rejectStop(tester, () {
        session.status = 'disconnected';
        session.key = '';
      });
      expect(session.notified.last, VpnStatus.disconnected);
      session.key = 'wifi';
      session.signal!();
      await tester.pump(_window);
      await tester.pump(_confirm);
      expect(session.changes, isEmpty);
    },
  );

  _testSession(
    'a failed stop cannot carry an offline session baseline into a new connection with the same token',
    (tester, session) async {
      session.status = 'disconnected';
      session.key = '';
      await session.api.observeVpnStatus();
      await session.rejectStop(tester, () {
        session.status = 'connected';
        session.key = 'wifi';
      });
      await tester.pump(_confirm);
      expect(session.changes, isEmpty);
    },
  );

  _testSession('a status subscription error retries while the tray is idle', (
    tester,
    session,
  ) async {
    final failed = session.statusEvents;
    session.statusEvents = StreamController<void>.broadcast(sync: true);
    failed.addError(StateError('event log temporarily unavailable'));
    await tester.pump();
    expect(failed.hasListener, isFalse);
    await tester.pump(const Duration(seconds: 10));
    expect(session.statusEvents.hasListener, isTrue);
    // A new native subscription signals once after registration to catch gaps.
    session.status = 'disconnected';
    session.statusEvents.add(null);
    await tester.pump();
    expect(session.notified.last, VpnStatus.disconnected);
    await tester.pump(_confirm);
    final reads = session.statusReads;
    await tester.pump(const Duration(minutes: 10));
    expect(session.statusReads, reads);
    await failed.close();
  });

  _testSession(
    'Modern Standby sleep disconnect recovers after wake even when route stays up',
    (tester, session) async {
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.enteringSleep, session.now),
      );
      await tester.pump();
      session.status = 'disconnected';
      session.statusEvents.add(null);
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      expect(session.restarts, isEmpty);

      session.advance(const Duration(minutes: 30));
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.exitingSleep, session.now),
      );
      await tester.pump();
      await tester.pump(_confirm);
      expect(session.restarts, isEmpty);
      await tester.pump(
        _wakeConfirm - _confirm - const Duration(milliseconds: 1),
      );
      expect(session.restarts, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      expect(session.restarts, [session.token]);
      expect(
        session.changes.single.canRestart(
          session.token,
          VpnStatus.disconnected,
        ),
        isTrue,
      );

      // A follow-up Power-Troubleshooter wake record must not duplicate it.
      session.advance(const Duration(milliseconds: 200));
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.exitingSleep, session.now),
      );
      await tester.pump();
      await tester.pump(_wakeConfirm);
      expect(session.restarts, [session.token]);
    },
  );

  _testSession(
    'sleep disconnect arriving before enteringSleep still recovers after long DAM freeze',
    (tester, session) async {
      final sleepStartedAt = session.now;
      session.status = 'disconnected';
      session.statusEvents.add(null);
      await tester.pump();
      expect(session.restarts, isEmpty);

      // Process was frozen by DAM for 3 hours before Kernel-Power 506/507 were drained.
      session.advance(const Duration(hours: 3));
      session.powerEvents.add(
        WindowsPowerEvent(
          WindowsPowerEventKind.enteringSleep,
          sleepStartedAt.add(const Duration(milliseconds: 50)),
        ),
      );
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.exitingSleep, session.now),
      );
      await tester.pump();
      await tester.pump(_wakeConfirm);
      expect(session.restarts, [session.token]);
    },
  );

  _testSession(
    'wake-burst race where disconnect arrives just before power events still recovers',
    (tester, session) async {
      final sleepStartedAt = session.now;
      session.advance(const Duration(hours: 2));
      session.status = 'disconnected';
      session.statusEvents.add(null);
      await tester.pump();
      expect(session.restarts, isEmpty);

      session.advance(const Duration(milliseconds: 30));
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.enteringSleep, sleepStartedAt),
      );
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.exitingSleep, session.now),
      );
      await tester.pump();
      await tester.pump(_wakeConfirm);
      expect(session.restarts, [session.token]);
    },
  );

  _testSession(
    'disconnect shortly after wake recovers, while later Settings disconnect does not',
    (tester, session) async {
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.enteringSleep, session.now),
      );
      session.advance(const Duration(minutes: 10));
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.exitingSleep, session.now),
      );
      await tester.pump();
      expect(session.restarts, isEmpty);

      // Delayed teardown (e.g. provider FailClosedStop) within 5s wake grace.
      session.advance(const Duration(seconds: 2));
      session.status = 'disconnected';
      session.statusEvents.add(null);
      await tester.pump();
      await tester.pump(_wakeConfirm);
      expect(session.restarts, [session.token]);

      // After reconnecting and waiting past wake grace, Settings disconnect stays off.
      session.status = 'connected';
      await session.api.observeVpnStatus();
      session.advance(const Duration(seconds: 10));
      session.status = 'disconnected';
      session.statusEvents.add(null);
      await tester.pump();
      await tester.pump(_wakeConfirm);
      expect(session.restarts, [session.token]);
    },
  );

  _testSession(
    'VPN surviving sleep does not reconnect and old Settings disconnect is never resurrected',
    (tester, session) async {
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.enteringSleep, session.now),
      );
      session.advance(const Duration(minutes: 1));
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.exitingSleep, session.now),
      );
      await tester.pump();
      await tester.pump(_wakeConfirm);
      expect(session.restarts, isEmpty);

      // Manual Windows Settings disconnect well before a later sleep.
      session.advance(const Duration(seconds: 10));
      session.status = 'disconnected';
      session.statusEvents.add(null);
      await tester.pump();

      session.advance(const Duration(minutes: 1));
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.enteringSleep, session.now),
      );
      session.advance(const Duration(hours: 1));
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.exitingSleep, session.now),
      );
      await tester.pump();
      await tester.pump(_wakeConfirm);
      expect(session.restarts, isEmpty);
    },
  );

  _testSession(
    're-entering sleep pauses wake confirmation and explicit stop cancels wake recovery',
    (tester, session) async {
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.enteringSleep, session.now),
      );
      session.status = 'disconnected';
      session.statusEvents.add(null);
      await tester.pump();

      session.advance(const Duration(minutes: 5));
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.exitingSleep, session.now),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(session.restarts, isEmpty);

      // Back to sleep before 1s wake settle finishes.
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.enteringSleep, session.now),
      );
      await tester.pump(const Duration(seconds: 2));
      expect(session.restarts, isEmpty);

      // Explicit in-app stop/cancel clears sleep recovery completely.
      session.api.cancelUplinkRecovery();
      session.advance(const Duration(minutes: 5));
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.exitingSleep, session.now),
      );
      await tester.pump();
      await tester.pump(_wakeConfirm);
      expect(session.restarts, isEmpty);
    },
  );

  _testSession(
    'wake with no physical route waits for link return and confirms after 1s',
    (tester, session) async {
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.enteringSleep, session.now),
      );
      session.status = 'disconnected';
      session.key = '';
      session.statusEvents.add(null);
      await tester.pump();

      session.advance(const Duration(minutes: 10));
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.exitingSleep, session.now),
      );
      await tester.pump();
      await tester.pump(_wakeConfirm);
      expect(session.restarts, isEmpty);

      session.advance(const Duration(seconds: 10));
      session.key = 'wifi';
      session.signal!();
      await tester.pump(_window);
      await tester.pump(_confirm);
      expect(session.restarts, isEmpty);
      await tester.pump(_wakeConfirm - _confirm);
      expect(session.restarts, [session.token]);
    },
  );

  _testSession('a power subscription error retries while the tray is idle', (
    tester,
    session,
  ) async {
    final failed = session.powerEvents;
    session.powerEvents = StreamController<WindowsPowerEvent>.broadcast(
      sync: true,
    );
    failed.addError(StateError('system log temporarily unavailable'));
    await tester.pump();
    expect(failed.hasListener, isFalse);
    await tester.pump(const Duration(seconds: 10));
    expect(session.powerEvents.hasListener, isTrue);
    await failed.close();
  });

  _testSession(
    'a disconnect before sleep followed by same-session wake keeps uplink baseline',
    (tester, session) async {
      // Disconnect on 'dock' just before entering sleep.
      session.status = 'disconnected';
      session.statusEvents.add(null);
      await tester.pump();

      session.advance(const Duration(seconds: 2));
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.enteringSleep, session.now),
      );
      await tester.pump();

      // Windows resumes and automatically reconnects the same session on 'dock'.
      session.advance(const Duration(minutes: 5));
      session.status = 'connected';
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.exitingSleep, session.now),
      );
      await tester.pump();
      session.signal!();
      await tester.pump(_window);
      await tester.pump(_wakeConfirm);
      expect(session.restarts, isEmpty);

      // Switching to a genuinely different uplink afterward still triggers handover.
      session.key = 'wifi';
      session.signal!();
      await tester.pump(_window);
      await tester.pump(_wakeConfirm);
      expect(session.restarts, [session.token]);
    },
  );

  _testSession(
    'dropping the power subscription during sleep clears sleep suppression',
    (tester, session) async {
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.enteringSleep, session.now),
      );
      session.status = 'disconnected';
      session.statusEvents.add(null);
      await tester.pump();

      session.advance(const Duration(minutes: 5));
      final failed = session.powerEvents;
      session.powerEvents = StreamController<WindowsPowerEvent>.broadcast(
        sync: true,
      );
      failed.addError(StateError('power log subscription dropped'));
      await tester.pump();
      await tester.pump(_wakeConfirm);
      expect(session.restarts, [session.token]);
      await failed.close();
    },
  );

  _testSession(
    'resuming the app clears sleep suppression if exitingSleep was missed',
    (tester, session) async {
      final binding = tester.binding;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      session.powerEvents.add(
        WindowsPowerEvent(WindowsPowerEventKind.enteringSleep, session.now),
      );
      session.status = 'disconnected';
      session.statusEvents.add(null);
      await tester.pump();

      session.advance(const Duration(minutes: 5));
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(_wakeConfirm);
      expect(session.restarts, [session.token]);
    },
  );

  test(
    'parseWindowsPowerSystemProperties decodes sleep/wake IDs and FILETIME',
    () {
      const fileTimeTicks = 134428114269515849; // 2026-12-27T02:17:06.9515849Z
      Uint8List buildBuffer(int eventId, {int? fileTime, int idType = 6}) {
        final bytes = Uint8List(18 * 16);
        final data = ByteData.sublistView(bytes);
        data.setUint16(2 * 16, eventId, Endian.little);
        data.setUint32(2 * 16 + 12, idType, Endian.little);
        if (fileTime != null) {
          data.setUint64(8 * 16, fileTime, Endian.little);
          data.setUint32(8 * 16 + 12, 17, Endian.little);
        }
        return bytes;
      }

      for (final id in [42, 506]) {
        final parsed = parseWindowsPowerSystemProperties(
          buildBuffer(id, fileTime: fileTimeTicks),
          18,
        );
        expect(parsed, isNotNull);
        expect(parsed!.kind, WindowsPowerEventKind.enteringSleep);
        expect(
          parsed.occurredAt,
          DateTime.utc(2026, 12, 27, 2, 17, 6, 951, 584),
        );
      }
      for (final id in [107, 507, 1]) {
        final parsed = parseWindowsPowerSystemProperties(
          buildBuffer(id, fileTime: fileTimeTicks),
          18,
        );
        expect(parsed, isNotNull);
        expect(parsed!.kind, WindowsPowerEventKind.exitingSleep);
      }
      expect(parseWindowsPowerSystemProperties(buildBuffer(999), 18), isNull);
      expect(
        parseWindowsPowerSystemProperties(buildBuffer(506, idType: 8), 18),
        isNull,
      );
      expect(parseWindowsPowerSystemProperties(Uint8List(32), 18), isNull);
      final fallback = DateTime.utc(2026, 12, 27, 3, 0, 0);
      final withoutTime = parseWindowsPowerSystemProperties(
        buildBuffer(507),
        18,
        fallbackNow: () => fallback,
      );
      expect(withoutTime!.occurredAt, fallback);
    },
  );

  test('Windows IP Helper subscriptions can be opened and disposed twice', () {
    for (var i = 0; i < 2; i++) {
      final stop = listenWindowsUplinkChanges(() {});
      stop();
      stop();
    }
  }, skip: !Platform.isWindows);

  test(
    'Windows registers and cancels both real RasClient profile watches',
    () async {
      for (final profile in ['OneXray', 'OneXray Dev']) {
        // The initial signal is sent only after EvtSubscribe succeeds. first
        // also waits for cancellation to wake and release the worker.
        await windowsVpnStatusNotifications(profile).first
            .timeout(const Duration(seconds: 10));
      }
    },
    skip: !Platform.isWindows,
  );

  test(
    'Windows registers and cancels the real System power event watch',
    () async {
      final ready = Completer<void>();
      final sub = windowsPowerNotifications(
        onReady: () {
          if (!ready.isCompleted) ready.complete();
        },
      ).listen((_) {});
      try {
        await ready.future.timeout(const Duration(seconds: 10));
      } finally {
        await sub.cancel();
      }
    },
    skip: !Platform.isWindows,
  );
}

enum _StopRequest { disconnect, maintenance, dataClear }

void _testStopInspection(
  String name, {
  _StopRequest request = _StopRequest.disconnect,
  bool cancelAgain = false,
}) {
  _testSession(name, (tester, session) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    Completer<HostConnection>? nextInspection;
    var nativeStops = 0;
    final coordinator = ConnectionCoordinator(
      database: db,
      readRuntime: () async => null,
      inspect: (_, {observedStatus}) async {
        final pending = nextInspection;
        nextInspection = null;
        if (pending != null) return pending.future;
        return HostConnection((await session.api.readVpnStatus()).status!);
      },
      stop: () async {
        nativeStops++;
        return const HostConnection(VpnStatus.disconnected);
      },
      cancelUplinkRecovery: session.api.cancelUplinkRecovery,
      disposeStatus: () {},
    );
    addTearDown(coordinator.dispose);
    await coordinator.initialize(observe: false, registerReferences: false);

    session.key = 'wifi';
    session.signal!();
    await tester.pump(_window);
    await tester.pump(_confirm);
    final old = session.changes.single;
    expect(old.canRestart(session.token, VpnStatus.connected), isTrue);

    if (request == _StopRequest.dataClear) {
      await coordinator.pauseForDataClear();
    }
    final gate = nextInspection = Completer<HostConnection>();
    final stopping = switch (request) {
      _StopRequest.disconnect => coordinator.disconnect(),
      _StopRequest.maintenance => coordinator.withStoppedVpn<void>(
        () async => fail('Maintenance requires a successful Stop'),
      ),
      _StopRequest.dataClear => coordinator.stopForMaintenance(),
    };
    final error = StateError('Stop inspection failed');
    final failed = expectLater(stopping, throwsA(same(error)));
    await tester.pump();
    expect(nextInspection, isNull);
    expect(old.canRestart(session.token, VpnStatus.connected), isFalse);
    final before = session.samples;
    session.key = 'cellular';
    session.signal!();
    await tester.pump(_window);
    expect(session.samples, before);
    if (cancelAgain) coordinator.cancel();
    gate.completeError(error);
    await failed;
    await tester.pump();
    expect(nativeStops, 0);
    expect(coordinator.state.value.issue, 'stopFailed');
    expect(session.notified.last, VpnStatus.connected);

    if (request == _StopRequest.dataClear) {
      await expectLater(coordinator.disconnect(), throwsStateError);
      await tester.pump(_confirm);
      expect(session.samples, before);
      coordinator.resumeAfterDataClear();
      await tester.pump();
    }
    await tester.pump(_confirm - const Duration(milliseconds: 1));
    expect(session.changes, [old]);
    await tester.pump(const Duration(milliseconds: 1));
    final expected = cancelAgain ? 1 : 2;
    expect(session.changes, hasLength(expected));
    await session.api.observeVpnStatus();
    session.signal!();
    await tester.pump(_window);
    await tester.pump(_confirm);
    expect(session.changes, hasLength(expected));
    expect(old.canRestart(session.token, VpnStatus.connected), isFalse);
    if (cancelAgain) {
      expect(session.samples, before);
    } else {
      expect(
        session.changes.last.canRestart(session.token, VpnStatus.connected),
        isTrue,
      );
    }
  });
}

void _testSession(
  String name,
  Future<void> Function(WidgetTester, _Session) body, {
  bool failRegistration = false,
}) {
  testWidgets(name, (tester) async {
    final session = _Session(registrationUnavailable: failRegistration);
    try {
      await session.api.observeVpnStatus();
      await body(tester, session);
      expect(session.errors, isEmpty);
    } finally {
      session.api.disposeVpnStatus();
      await session.statusEvents.close();
      await session.powerEvents.close();
    }
  });
}

class _Session {
  var status = 'connected';
  var key = 'dock';
  var token = 'vole-session-v2:${'a' * 64}';
  var now = DateTime.utc(2026, 12, 27, 2, 0, 0);
  var statusReads = 0;
  var samples = 0;
  var stops = 0;
  final changes = <WindowsUplinkChange>[];
  Iterable<String> get restarts =>
      changes.map((change) => change.snapshotToken);
  final errors = <Object>[];
  final notified = <VpnStatus>[];
  var statusEvents = StreamController<void>.broadcast(sync: true);
  var powerEvents = StreamController<WindowsPowerEvent>.broadcast(sync: true);
  VoidCallback? signal;
  Completer<String>? nextRead;
  Completer<void>? nextStatus;
  Completer<void>? stopReply;
  bool registrationUnavailable;
  late final WindowsMsixFfiApi api;

  void advance(Duration delta) {
    now = now.add(delta);
  }

  Future<void> rejectStop(WidgetTester tester, VoidCallback duringStop) async {
    final gate = stopReply = Completer<void>();
    final stopping = api.stopVpn();
    await tester.pump();
    duringStop();
    gate.completeError(StateError('stop failed'));
    expect((await stopping).state, NativeVpnCommandState.failed);
    await tester.pump();
  }

  _Session({required this.registrationUnavailable}) {
    api = WindowsMsixFfiApi(
      coreProcess: FakeWindowsCoreProcess(),
      statusNotifications: (_) => statusEvents.stream,
      powerNotifications: () => powerEvents.stream,
      now: () => now,
      subscribeUplink: (callback) {
        if (registrationUnavailable) {
          throw StateError('registration unavailable');
        }
        signal = callback;
        return () {
          signal = null;
          stops++;
        };
      },
      native: WindowsNativeApi.forTest((request) async {
        final method = jsonDecode(request)['method'];
        var snapshot = status;
        if (method == 'stopVpn') {
          await stopReply!.future;
          snapshot = status;
        } else {
          expectSync(method, 'getVpnStatus');
          statusReads++;
          final pending = nextStatus;
          nextStatus = null;
          if (pending != null) await pending.future;
        }
        return jsonEncode({
          'success': true,
          'error': '',
          'data': {'status': snapshot, 'snapshotToken': token},
        });
      }),
      readRequest: () async =>
          StartVpnRequest(null, null, null, null)..snapshotToken = token,
      readUplink: () async {
        samples++;
        final blocked = nextRead;
        nextRead = null;
        return blocked == null ? key : await blocked.future;
      },
      uplinkChanged: changes.add,
      notify: (status) async => notified.add(status),
      notifyError: errors.add,
    );
  }
}
