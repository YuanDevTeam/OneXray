import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/ffi/windows/msix_ffi_api.dart';
import 'package:onexray/core/ffi/windows/model.dart';
import 'package:onexray/core/ffi/windows/native_api.dart';
import 'package:onexray/core/ffi/windows/power_notifications.dart';
import 'package:onexray/core/model/tun_json.dart';
import 'package:onexray/core/pigeon/flutter_api.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/core/pigeon/model.dart';

import '../../support/fake_windows_core_process.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final token = 'vole-session-v2:${'a' * 64}';
  String response(String status) => jsonEncode({
    'success': true,
    'error': '',
    'data': {
      'status': status,
      'snapshotToken': status == 'disconnected' ? null : token,
    },
  });

  test('a live legacy profile requests one migration per connection', () async {
    final restart = <WindowsUplinkChange>[];
    var status = 'connected';
    final request = StartVpnRequest.fromJson({
      'tun': {'autoOutboundsInterface': 'Unplugged adapter'},
      'snapshotToken': token,
    });
    expect(request.tun!.toJson(), isNot(contains('autoOutboundsInterface')));
    final api = WindowsMsixFfiApi(
      coreProcess: FakeWindowsCoreProcess(),
      native: WindowsNativeApi.forTest((_) async => response(status)),
      readRequest: () async => request,
      readUplink: () async => 'wifi',
      uplinkChanged: restart.add,
      notify: (_) async {},
      statusNotifications: (_) => const Stream.empty(),
      powerNotifications: () => Stream<WindowsPowerEvent>.multi((_) {}),
      subscribeUplink: (_) => () {},
    );
    addTearDown(api.disposeVpnStatus);
    await api.observeVpnStatus();
    await api.observeVpnStatus();
    expect(restart.single.canRestart(token, VpnStatus.connected), isTrue);
    expect(restart.single.canRestart(token, VpnStatus.disconnected), isFalse);
    status = 'disconnected';
    await api.observeVpnStatus();
    status = 'connected';
    await api.observeVpnStatus();
    expect(restart, hasLength(2));
    expect(restart.first.canRestart(token, VpnStatus.connected), isFalse);
    expect(restart.last.canRestart(token, VpnStatus.connected), isTrue);
  });

  test('the same MSIX profile token can have a new Core session', () async {
    final core = FakeWindowsCoreProcess()..pids = {42};
    final api = WindowsMsixFfiApi(
      coreProcess: core,
      native: WindowsNativeApi.forTest((_) async => response('connected')),
    );
    final first = (await api.readVpnStatus()).sessionId;
    expect(first, '42:first');
    expect((await api.readVpnStatus()).sessionId, first);
    core.created = 'second';
    expect((await api.readVpnStatus()).sessionId, '42:second');
    core.pids = {};
    final unknown = await api.readVpnStatus();
    expect(unknown.status, VpnStatus.connected);
    expect(unknown.sessionId, isNull);
  });

  test('status reads are pure and never return the last successful status on error', () async {
    var failQuery = false;
    final calls = <String>[];
    final api = WindowsMsixFfiApi(
      coreProcess: FakeWindowsCoreProcess(),
      readUplink: () async => 'wifi',
      native: WindowsNativeApi.forTest((request) async {
        calls.add(jsonDecode(request)['method'] as String);
        if (failQuery) throw StateError('System query failed');
        return response('connected');
      }),
      readRequest: () async => throw StateError('No matching token'),
    );
    expect((await api.readVpnStatus()).status, VpnStatus.connected);
    failQuery = true;
    final failed = await api.readVpnStatus();
    expect(failed.state, NativeVpnCommandState.failed);
    expect(failed.status, isNull);
    expect(calls, ['getVpnStatus', 'getVpnStatus']);
  });

  testWidgets(
    'MSIX follows external profile changes and stays idle between events',
    (tester) async {
      var status = 'disconnected';
      var reads = 0;
      final signals = StreamController<void>.broadcast(sync: true);
      final events = <VpnStatus>[];
      final core = FakeWindowsCoreProcess()..pids = {42};
      final api = WindowsMsixFfiApi(
        coreProcess: core,
        readUplink: () async => 'wifi',
        native: WindowsNativeApi.forTest((request) async {
          expectSync(jsonDecode(request)['method'], 'getVpnStatus');
          reads++;
          return response(status);
        }),
        readRequest: () async =>
            StartVpnRequest(null, null, null, null)..snapshotToken = token,
        notify: (value) async => events.add(value),
        statusNotifications: (profile) {
          expectSync(profile, WindowsNativeApi.profileName);
          return signals.stream;
        },
        powerNotifications: () => Stream<WindowsPowerEvent>.multi((_) {}),
        subscribeUplink: (_) => () {},
      );
      addTearDown(api.disposeVpnStatus);
      await api.observeVpnStatus();
      await tester.pump(const Duration(minutes: 2));
      expect(reads, 1);
      for (final next in [
        'connecting',
        'connected',
        'disconnecting',
        'disconnected',
      ]) {
        status = next;
        signals.add(null);
        await tester.pump();
      }
      expect(events, [
        VpnStatus.disconnected,
        VpnStatus.connecting,
        VpnStatus.connected,
        VpnStatus.disconnecting,
        VpnStatus.disconnected,
      ]);
      // The terminal event can arrive just before Windows exposes the new state.
      signals.add(null);
      await tester.pump();
      status = 'connected';
      await tester.pump(const Duration(milliseconds: 300));
      expect(events.last, VpnStatus.connected);
      final beforeRestart = events.length;
      core.created = 'replacement';
      signals.add(null);
      await tester.pump();
      expect(events.length, beforeRestart + 1);
      expect(events.last, VpnStatus.connected);
      signals.add(null);
      await tester.pump(const Duration(milliseconds: 300));
      expect(events.length, beforeRestart + 1);
      final stableReads = reads;
      await tester.pump(const Duration(hours: 1));
      expect(reads, stableReads);
      api.disposeVpnStatus();
      expect(signals.hasListener, isFalse);
      signals.add(null);
      await tester.pump(const Duration(seconds: 1));
      expect(reads, stableReads);
      await signals.close();
    },
  );

  test(
    'restored stale sessions are stopped by monitoring, not by a read',
    () async {
      final calls = <String>[];
      final events = <VpnStatus>[];
      final api = WindowsMsixFfiApi(
        coreProcess: FakeWindowsCoreProcess(),
        statusNotifications: (_) => const Stream.empty(),
        powerNotifications: () => Stream<WindowsPowerEvent>.multi((_) {}),
        subscribeUplink: (_) => () {},
        readUplink: () async => 'wifi',
        native: WindowsNativeApi.forTest((request) async {
          final method = jsonDecode(request)['method'] as String;
          calls.add(method);
          return response(method == 'stopVpn' ? 'disconnected' : 'connected');
        }),
        readRequest: () async => StartVpnRequest(null, null, null, null),
        notify: (status) async => events.add(status),
      );
      addTearDown(api.disposeVpnStatus);
      await api.readVpnStatus();
      expect(calls, ['getVpnStatus']);
      await api.observeVpnStatus();
      expect(calls, ['getVpnStatus', 'getVpnStatus', 'stopVpn']);
      expect(events, [VpnStatus.disconnecting, VpnStatus.disconnected]);
    },
  );

  test('monitor reports a failure to stop a stale provider', () async {
    final errors = <Object>[];
    final api = WindowsMsixFfiApi(
      coreProcess: FakeWindowsCoreProcess(),
      statusNotifications: (_) => const Stream.empty(),
      powerNotifications: () => Stream<WindowsPowerEvent>.multi((_) {}),
      subscribeUplink: (_) => () {},
      native: WindowsNativeApi.forTest((text) async {
        if (jsonDecode(text)['method'] == 'stopVpn') {
          throw StateError('Stop failed');
        }
        return response('connected');
      }),
      readRequest: () async => StartVpnRequest(null, null, null, null),
      notify: (_) async {},
      notifyError: errors.add,
    );
    addTearDown(api.disposeVpnStatus);
    await api.observeVpnStatus();
    expect(errors.single.toString(), contains('Stop failed'));
  });

  test(
    'stop is confirmed internally and times out without inventing success',
    () async {
      var status = 'disconnecting';
      var reads = 0;
      final api = WindowsMsixFfiApi(
        coreProcess: FakeWindowsCoreProcess(),
        readUplink: () async => 'wifi',
        native: WindowsNativeApi.forTest((request) async {
          if (jsonDecode(request)['method'] == 'getVpnStatus') reads++;
          return response(status);
        }),
        notify: (_) async {},
        confirmInterval: const Duration(milliseconds: 1),
        stopTimeout: const Duration(milliseconds: 5),
      );
      expect((await api.stopVpn()).state, NativeVpnCommandState.failed);
      expect(reads, greaterThan(0));
      status = 'disconnected';
      final result = await api.stopVpn();
      expect(result.state, NativeVpnCommandState.success);
      expect(result.status, VpnStatus.disconnected);
    },
  );

  for (final diagnostic in [
    'failed to load geosite: category TEST-MISSING not found',
    '',
    null,
  ]) {
    test('MSIX preserves Core startup diagnostics: $diagnostic', () async {
      final root = await Directory('../references/windows-msix-tests').absolute
          .create(recursive: true);
      final directory = await root.createTemp('ffi-');
      addTearDown(() => directory.delete(recursive: true));
      final calls = <String>[];
      final events = <VpnStatus>[];
      final access = File('${directory.path}/run/access.log');
      final logError = File('${directory.path}/run/error.log');
      await access.parent.create();
      await access.writeAsString('old access');
      await logError.writeAsString('old error');
      File? errorFile;
      List<String>? arguments;
      final api = WindowsMsixFfiApi(
        readUplink: () async => 'wifi',
        coreProcess: FakeWindowsCoreProcess(),
        native: WindowsNativeApi.forTest((text) async {
          final request = jsonDecode(text) as Map<String, dynamic>;
          final method = request['method'] as String;
          calls.add(method);
          if (method == 'getEnvironment') {
            return jsonEncode({
              'success': true,
              'error': '',
              'data': {
                'packageFamilyName': 'OneXray.Test',
                'packageLocalDataDir': directory.path,
              },
            });
          }
          if (method == 'startVpn') {
            expect(await access.exists(), isFalse);
            expect(await logError.exists(), isFalse);
            await logError.writeAsString('current connection');
            final process =
                request['payload']['sessionBackend']['processes'].single;
            expect(process['executableRelativePath'], 'OneXrayCore.exe');
            arguments = (process['arguments'] as List).cast<String>();
            final config = arguments![arguments!.indexOf('-config') + 1];
            expect(arguments, [
              'run',
              '-set-dns=true',
              '-dns',
              '8.8.8.8:53',
              '-config',
              config,
              '-error-file',
              '$config.error',
            ]);
            errorFile = File('$config.error');
            // The GUI creates the file before dispatching the managed process.
            expect(await errorFile!.readAsString(), isEmpty);
            throw const WindowsNativeException(
              'Session backend process exited',
            );
          }
          expect(method, 'stopVpn');
          if (errorFile == null) return response('disconnected');
          // Diagnostics may finish writing while the failed session is stopped.
          if (diagnostic == null) {
            await errorFile!.delete();
          } else {
            await errorFile!.writeAsString(diagnostic);
          }
          return response('disconnected');
        }),
        readRequest: () async => StartVpnRequest(
          TunJson.fromJson({}),
          '18187',
          '18186',
          jsonEncode(
            LibXrayInvokeRequest(
              method: LibXrayMethod.runXray,
              payload: RunXrayRequest('{"inbounds":[]}').toJson(),
            ).toJson(),
          ),
        ),
        notify: (status) async => events.add(status),
      );
      addTearDown(api.stopSharedIsolate);
      final result = await api.startVpn(
        configYaml: 'fixture',
        networkSettings: const WindowsVpnNetworkSettings(
          ipv4Address: '172.19.0.1',
          ipv6Address: '',
          dnsIpv4Address: '8.8.8.8',
          dnsIpv6Address: '',
        ),
      );
      expect(result.state, NativeVpnCommandState.failed);
      expect(
        result.message,
        diagnostic == null || diagnostic.isEmpty
            ? 'Session backend process exited'
            : diagnostic,
      );
      expect(arguments, contains('-error-file'));
      expect(
        arguments![arguments!.indexOf('-error-file') + 1],
        errorFile!.path,
      );
      expect(calls, ['stopVpn', 'getEnvironment', 'startVpn', 'stopVpn']);
      expect(events, [
        VpnStatus.disconnected,
        VpnStatus.connecting,
        VpnStatus.disconnected,
      ]);
      expect(await logError.readAsString(), 'current connection');
    });
  }

  for (final failure in ['stop', 'running', 'query']) {
    test(
      'MSIX preserves logs when previous Core cannot be confirmed stopped: $failure',
      () async {
        final root = await Directory('../references/windows-msix-tests')
            .absolute
            .create(recursive: true);
        final directory = await root.createTemp('logs-');
        addTearDown(() => directory.delete(recursive: true));
        final access = File('${directory.path}/run/access.log');
        await access.parent.create();
        await access.writeAsString('previous connection');
        final processes = FakeWindowsCoreProcess()
          ..pids = failure == 'running' ? {42} : {}
          ..error = failure == 'query'
              ? StateError('process enumeration denied')
              : null;
        final calls = <String>[];
        final events = <VpnStatus>[];
        final api = WindowsMsixFfiApi(
          readUplink: () async => 'wifi',
          coreProcess: processes,
          native: WindowsNativeApi.forTest((text) async {
            final method = jsonDecode(text)['method'] as String;
            calls.add(method);
            expect(method, 'stopVpn');
            if (failure == 'stop') throw StateError('Stop failed');
            return response('disconnected');
          }),
          readRequest: () async => StartVpnRequest(null, null, null, null),
          notify: (status) async => events.add(status),
        );
        addTearDown(api.stopSharedIsolate);
        final result = await api.startVpn(
          configYaml: 'fixture',
          networkSettings: const WindowsVpnNetworkSettings(
            ipv4Address: '172.19.0.1',
            ipv6Address: '',
            dnsIpv4Address: '8.8.8.8',
            dnsIpv6Address: '',
          ),
        );
        expect(result.state, NativeVpnCommandState.failed);
        expect(
          result.message,
          contains(switch (failure) {
            'stop' => 'Stop failed',
            'running' => 'previous Windows Core process is still running',
            _ => 'process enumeration denied',
          }),
        );
        expect(calls, ['stopVpn']);
        expect(await access.readAsString(), 'previous connection');
        if (failure == 'stop') expect(events, isEmpty);
      },
    );
  }

  testWidgets(
    'MSIX coalesced status and uplink events still detect a new Core session',
    (tester) async {
      final signals = StreamController<void>();
      void Function()? triggerUplink;
      final events = <VpnStatus>[];
      final core = FakeWindowsCoreProcess()..pids = {42};
      Completer<String>? pendingRead;
      final api = WindowsMsixFfiApi(
        coreProcess: core,
        statusNotifications: (_) => signals.stream,
        powerNotifications: () => Stream<WindowsPowerEvent>.multi((_) {}),
        subscribeUplink: (callback) {
          triggerUplink = callback;
          return () {};
        },
        readUplink: () async => 'wifi',
        native: WindowsNativeApi.forTest((request) async {
          final pending = pendingRead;
          if (pending != null) return pending.future;
          return response('connected');
        }),
        readRequest: () async =>
            StartVpnRequest(null, null, null, null)..snapshotToken = token,
        notify: (status) async => events.add(status),
      );
      addTearDown(api.disposeVpnStatus);
      await api.observeVpnStatus();
      expect(events, [VpnStatus.connected]);

      // Block an in-flight read so a status event and an uplink sample coalesce
      // into the same queued reconcile pass.
      final blocked = Completer<String>();
      pendingRead = blocked;
      signals.add(null);
      await tester.pump();
      core.created = 'reconnected';
      triggerUplink!();
      await tester.pump(const Duration(milliseconds: 200));
      signals.add(null);
      await tester.pump();
      pendingRead = null;
      blocked.complete(response('connected'));
      await tester.pump();

      expect(events, [VpnStatus.connected, VpnStatus.connected]);
      await tester.pump(const Duration(milliseconds: 300));
      expect(events, [VpnStatus.connected, VpnStatus.connected]);
      await signals.close();
    },
  );
}
