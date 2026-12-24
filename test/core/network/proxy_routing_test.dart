import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/network/client.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/core/pigeon/model.dart';
import 'package:onexray/core/proxy/core_session.dart';
import 'package:onexray/core/proxy/host.dart';
import 'package:onexray/core/proxy/journal.dart';
import 'package:onexray/core/proxy/system_proxy.dart';
import 'package:onexray/service/advanced/xray/geodata/download.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;

import '../../support/test_directory.dart';

final class _FakeCore implements ProxyCoreSession {
  final _exits = StreamController<void>.broadcast(sync: true);
  bool _running = false;

  @override
  Map<String, dynamic>? get identity => _running ? {'pid': 1} : null;

  @override
  Stream<void> get exits => _exits.stream;

  @override
  Future<void> ensureRuntime() async {}

  @override
  Future<void> start(StartVpnRequest request) async {
    _running = true;
  }

  @override
  Future<bool> isRunning() async => _running;

  @override
  Future<void> stop() async {
    _running = false;
  }

  @override
  Future<void> recover(Map<String, dynamic>? identity) async {
    _running = false;
  }

  Future<void> close() => _exits.close();
}

final class _MemoryJournal implements ProxyJournalStore {
  Map<String, dynamic>? _value;

  @override
  Future<void> lock() async {}

  @override
  Future<Map<String, dynamic>?> read() async =>
      _value == null ? null : Map<String, dynamic>.from(_value!);

  @override
  Future<void> write(Map<String, dynamic> record) async {
    _value = Map<String, dynamic>.from(record);
  }

  @override
  Future<void> clear() async {
    _value = null;
  }
}

void main() {
  setUpAll(() {
    PackageInfo.setMockInitialValues(
      appName: 'OneXray',
      packageName: 'net.yuandev.onexray',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
  });

  group('NetClient.isLoopbackHost and resolveProxy', () {
    test('routes external hosts through active local proxy port', () {
      expect(
        NetClient.resolveProxy(
          Uri.parse('https://api.github.com/repos/YuanDevTeam/OneXray'),
          activeProxyPort: 10808,
        ),
        'PROXY 127.0.0.1:10808',
      );
      expect(
        NetClient.resolveProxy(
          Uri.parse('http://localhost.example.com/sub'),
          activeProxyPort: 10808,
        ),
        'PROXY 127.0.0.1:10808',
      );
      expect(
        NetClient.resolveProxy(
          Uri.parse('https://192.168.1.10/sub'),
          activeProxyPort: 10808,
        ),
        'PROXY 127.0.0.1:10808',
      );
    });

    test('bypasses active local proxy for loopback hosts', () {
      const loopbackUrls = [
        'http://localhost:8080/test',
        'http://LOCALHOST.:8080/test',
        'http://sub.localhost/test',
        'http://127.0.0.1:10809/debug/vars',
        'http://127.0.0.2/test',
        'http://[::1]:8080/test',
        'http://[::ffff:127.0.0.1]:8080/test',
      ];
      for (final rawUrl in loopbackUrls) {
        expect(
          NetClient.resolveProxy(Uri.parse(rawUrl), activeProxyPort: 10808),
          'DIRECT',
          reason: 'Expected $rawUrl to bypass local proxy',
        );
      }
      expect(NetClient.isLoopbackHost(''), isTrue);
      expect(NetClient.isLoopbackHost('[::1%lo0]'), isTrue);
      expect(NetClient.isLoopbackHost('notlocalhost'), isFalse);
      expect(NetClient.isLoopbackHost('localhost.example.com'), isFalse);
      expect(NetClient.isLoopbackHost('128.0.0.1'), isFalse);
    });

    test(
      'falls back to environment proxy when no active local proxy port exists',
      () {
        Uri? inspected;
        String fakeEnv(Uri uri) {
          inspected = uri;
          return 'PROXY env-proxy.test:8080';
        }

        final uri = Uri.parse('https://github.com/YuanDevTeam/OneXray');
        expect(
          NetClient.resolveProxy(
            uri,
            activeProxyPort: null,
            environmentProxy: fakeEnv,
          ),
          'PROXY env-proxy.test:8080',
        );
        expect(inspected, uri);

        expect(
          NetClient.resolveProxy(
            uri,
            activeProxyPort: 0,
            environmentProxy: (_) => 'DIRECT',
          ),
          'DIRECT',
        );
        expect(
          NetClient.resolveProxy(
            uri,
            activeProxyPort: 70000,
            environmentProxy: (_) => 'DIRECT',
          ),
          'DIRECT',
        );
      },
    );
  });

  group('NetClient local proxy integration', () {
    test('routes text and binary file downloads including redirects through active local proxy', () async {
      final proxyRequests = <String>[];
      final proxyServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => proxyServer.close(force: true));
      proxyServer.listen((request) async {
        final host = request.headers.value(HttpHeaders.hostHeader) ?? '';
        proxyRequests.add('$host${request.uri.path}');
        if (request.uri.path == '/start') {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(
            HttpHeaders.locationHeader,
            'http://cdn-target.invalid/final',
          );
        } else if (request.uri.path == '/final') {
          request.response.write('proxied-text');
        } else if (request.uri.path == '/installer.exe') {
          request.response.write('proxied-binary-payload');
        }
        await request.response.close();
      });

      final activePort = ValueNotifier<int?>(proxyServer.port);
      final client = NetClient.forTesting(
        Dio(BaseOptions(connectTimeout: const Duration(seconds: 2))),
        activeProxyPort: activePort,
      );
      addTearDown(() {
        client.disposeForTesting();
        activePort.dispose();
      });

      final text = await client.getText('http://appcast-target.invalid/start');
      expect(text, 'proxied-text');

      final dir = await createTestDirectory('onexray-netclient-proxy-');
      addTearDown(() => dir.delete(recursive: true));
      final output = File(p.join(dir.path, 'OneXray.exe'));
      await client.downloadFile(
        'http://release-target.invalid/installer.exe',
        output.path,
        httpsOnly: false,
      );
      expect(await output.readAsString(), 'proxied-binary-payload');
      expect(proxyRequests, [
        'appcast-target.invalid/start',
        'cdn-target.invalid/final',
        'release-target.invalid/installer.exe',
      ]);
    });

    test('resets idle keep-alive connections when active proxy port changes or clears', () async {
      var proxyAHits = 0;
      var proxyBHits = 0;
      var directHits = 0;

      final proxyA = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final proxyB = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final directServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() async {
        await proxyA.close(force: true);
        await proxyB.close(force: true);
        await directServer.close(force: true);
      });

      proxyA.listen((request) async {
        proxyAHits++;
        request.response.persistentConnection = true;
        request.response.write('from-proxy-a');
        await request.response.close();
      });
      proxyB.listen((request) async {
        proxyBHits++;
        request.response.persistentConnection = true;
        request.response.write('from-proxy-b');
        await request.response.close();
      });
      directServer.listen((request) async {
        directHits++;
        request.response.write('from-direct');
        await request.response.close();
      });

      final activePort = ValueNotifier<int?>(proxyA.port);
      final client = NetClient.forTesting(
        Dio(BaseOptions(connectTimeout: const Duration(milliseconds: 500))),
        activeProxyPort: activePort,
      );
      addTearDown(() {
        client.disposeForTesting();
        activePort.dispose();
      });

      expect(
        await client.getText('http://keepalive-target.invalid/check'),
        'from-proxy-a',
      );
      expect(proxyAHits, 1);
      expect(proxyBHits, 0);

      // Switching the active local proxy port must drop proxyA's idle
      // keep-alive socket and route immediately to proxyB.
      activePort.value = proxyB.port;
      expect(
        await client.getText('http://keepalive-target.invalid/check'),
        'from-proxy-b',
      );
      expect(proxyAHits, 1);
      expect(proxyBHits, 1);

      // Loopback targets bypass proxyB and connect directly.
      expect(
        await client.getText('http://127.0.0.1:${directServer.port}/ping'),
        'from-direct',
      );
      expect(directHits, 1);
      expect(proxyBHits, 1);

      // Disconnecting Proxy mode drops proxyB's idle keep-alive socket so
      // subsequent external requests no longer use proxyB.
      activePort.value = null;
      await expectLater(
        client.getText('http://keepalive-target.invalid/check'),
        throwsA(isA<DioException>()),
      );
      expect(proxyBHits, 1);
    });

    test('routes geodata downloads through active local proxy and bypasses loopback', () async {
      final proxyRequests = <String>[];
      var directHits = 0;

      final proxyServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final directServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() async {
        await proxyServer.close(force: true);
        await directServer.close(force: true);
      });

      proxyServer.listen((request) async {
        final host = request.headers.value(HttpHeaders.hostHeader) ?? '';
        proxyRequests.add('$host${request.uri.path}');
        request.response.write('proxied-geodata');
        await request.response.close();
      });
      directServer.listen((request) async {
        directHits++;
        request.response.write('direct-geodata');
        await request.response.close();
      });

      final activePort = ValueNotifier<int?>(proxyServer.port);
      final client = NetClient.forTesting(Dio(), activeProxyPort: activePort);
      addTearDown(() {
        client.disposeForTesting();
        activePort.dispose();
      });

      final dir = await createTestDirectory('onexray-geodata-proxy-');
      addTearDown(() => dir.delete(recursive: true));

      final proxiedFile = File(p.join(dir.path, 'geoip.dat'));
      await downloadGeoDataForTesting(
        'http://geodata-target.invalid/geoip.dat',
        proxiedFile,
        resolveUri: Uri.parse,
        netClient: client,
      );
      expect(await proxiedFile.readAsString(), 'proxied-geodata');
      expect(proxyRequests, ['geodata-target.invalid/geoip.dat']);

      final directFile = File(p.join(dir.path, 'geosite.dat'));
      await downloadGeoDataForTesting(
        'http://127.0.0.1:${directServer.port}/geosite.dat',
        directFile,
        resolveUri: Uri.parse,
        netClient: client,
      );
      expect(await directFile.readAsString(), 'direct-geodata');
      expect(directHits, 1);
      expect(proxyRequests, ['geodata-target.invalid/geoip.dat']);
    });

    test(
      'follows DesktopProxyHost start and stop lifecycle end to end',
      () async {
        var proxyHits = 0;
        final proxyServer = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => proxyServer.close(force: true));
        proxyServer.listen((request) async {
          proxyHits++;
          request.response.write('<rss>ok</rss>');
          await request.response.close();
        });

        final core = _FakeCore();
        addTearDown(core.close);
        final host = DesktopProxyHost.forTesting(
          core: core,
          adapter: const UnsupportedSystemProxyAdapter('manual only'),
          store: _MemoryJournal(),
          checkPort: (_) async {},
          waitReady: (_, _) async {},
          notify: (_) async {},
        );
        final client = NetClient.forTesting(
          Dio(BaseOptions(connectTimeout: const Duration(milliseconds: 500))),
          activeProxyPort: host.activeProxyPortListenable,
        );
        addTearDown(client.disposeForTesting);

        final metricsPort = proxyServer.port == 65535
            ? 65534
            : proxyServer.port + 1;
        final started = await host.start(
          StartVpnRequest(
            null,
            '${proxyServer.port}',
            '$metricsPort',
            'unused',
          ),
          autoSetSystemProxy: false,
        );
        expect(started.state, NativeVpnCommandState.success);
        expect(host.activeProxyPort, proxyServer.port);

        expect(
          await client.getText('http://updates.invalid/appcast.xml'),
          '<rss>ok</rss>',
        );
        expect(proxyHits, 1);

        final stopped = await host.stop();
        expect(stopped.state, NativeVpnCommandState.success);
        expect(host.activeProxyPort, isNull);

        await expectLater(
          client.getText('http://updates.invalid/appcast.xml'),
          throwsA(isA<DioException>()),
        );
        expect(proxyHits, 1);
      },
    );
  });
}
