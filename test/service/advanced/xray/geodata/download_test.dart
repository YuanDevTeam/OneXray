import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/errors/failure.dart';
import 'package:onexray/core/network/client.dart';
import 'package:onexray/service/advanced/xray/geodata/download.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;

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

  Future<Directory> createTempDir() async {
    final fixtures = await Directory('../references/onexray-tests').absolute
        .create(recursive: true);
    final dir = await fixtures.createTemp('geodata-download-');
    addTearDown(() => dir.delete(recursive: true));
    return dir;
  }

  test('downloads 200 payload and captures ETag and Last-Modified', () async {
    final dir = await createTempDir();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response.headers.set(HttpHeaders.etagHeader, '"v1-etag"');
      request.response.headers.set(
        HttpHeaders.lastModifiedHeader,
        'Sat, 05 Dec 2026 06:36:26 GMT',
      );
      request.response.write('geodata-bytes');
      await request.response.close();
    });

    final file = File(p.join(dir.path, 'geoip.dat'));
    final result = await downloadGeoDataForTesting(
      _serverUrl(server, '/geoip.dat'),
      file,
      resolveUri: Uri.parse,
    );

    expect(result.notModified, isFalse);
    expect(result.validators.etag, '"v1-etag"');
    expect(result.validators.lastModified, 'Sat, 05 Dec 2026 06:36:26 GMT');
    expect(await file.readAsString(), 'geodata-bytes');
  });

  test(
    'sends conditional headers across redirects and honors 304 Not Modified',
    () async {
      final dir = await createTempDir();
      final assetServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final entryServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => assetServer.close(force: true));
      addTearDown(() => entryServer.close(force: true));

      final receivedIfNoneMatch = <String?>[];
      final receivedIfModifiedSince = <String?>[];

      entryServer.listen((request) async {
        receivedIfNoneMatch.add(
          request.headers.value(HttpHeaders.ifNoneMatchHeader),
        );
        receivedIfModifiedSince.add(
          request.headers.value(HttpHeaders.ifModifiedSinceHeader),
        );
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          _serverUrl(assetServer, '/release/geoip.dat'),
        );
        await request.response.close();
      });

      assetServer.listen((request) async {
        receivedIfNoneMatch.add(
          request.headers.value(HttpHeaders.ifNoneMatchHeader),
        );
        receivedIfModifiedSince.add(
          request.headers.value(HttpHeaders.ifModifiedSinceHeader),
        );
        request.response.statusCode = HttpStatus.notModified;
        request.response.headers.set(HttpHeaders.etagHeader, '"v1-refreshed"');
        await request.response.close();
      });

      final file = File(p.join(dir.path, 'geoip.dat'));
      var progressCalls = 0;
      final result = await downloadGeoDataForTesting(
        _serverUrl(entryServer, '/latest/geoip.dat'),
        file,
        onProgress: (_, _) => progressCalls++,
        validators: const GeoDataHttpValidators(
          etag: '"v1-etag"',
          lastModified: 'Sat, 05 Dec 2026 06:36:26 GMT',
        ),
        resolveUri: Uri.parse,
      );

      expect(result.notModified, isTrue);
      expect(result.validators.etag, '"v1-refreshed"');
      expect(result.validators.lastModified, 'Sat, 05 Dec 2026 06:36:26 GMT');
      expect(receivedIfNoneMatch, ['"v1-etag"', '"v1-etag"']);
      expect(receivedIfModifiedSince, [
        'Sat, 05 Dec 2026 06:36:26 GMT',
        'Sat, 05 Dec 2026 06:36:26 GMT',
      ]);
      expect(progressCalls, 0);
      expect(await file.exists(), isFalse);
    },
  );

  test('rejects 304 when no conditional headers were sent', () async {
    final dir = await createTempDir();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response.statusCode = HttpStatus.notModified;
      await request.response.close();
    });

    final file = File(p.join(dir.path, 'geoip.dat'));
    await expectLater(
      downloadGeoDataForTesting(
        _serverUrl(server, '/geoip.dat'),
        file,
        resolveUri: Uri.parse,
      ),
      throwsA(
        isA<AppFailure>()
            .having((e) => e.category, 'category', FailureCategory.network)
            .having((e) => e.code, 'code', 'httpStatus'),
      ),
    );
  });

  test(
    'ignores duplicate ETag headers and clears absent validators on 200',
    () async {
      final dir = await createTempDir();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.headers.add(HttpHeaders.etagHeader, '"a"');
        request.response.headers.add(HttpHeaders.etagHeader, '"b"');
        request.response.write('fresh-body');
        await request.response.close();
      });

      final file = File(p.join(dir.path, 'geoip.dat'));
      final result = await downloadGeoDataForTesting(
        _serverUrl(server, '/geoip.dat'),
        file,
        validators: const GeoDataHttpValidators(
          etag: '"old"',
          lastModified: 'Fri, 04 Dec 2026 00:00:00 GMT',
        ),
        resolveUri: Uri.parse,
      );

      expect(result.notModified, isFalse);
      expect(result.validators.etag, isNull);
      expect(result.validators.lastModified, isNull);
      expect(await file.readAsString(), 'fresh-body');
    },
  );

  test(
    'routes downloads through active local proxy and bypasses loopback targets',
    () async {
      final dir = await createTempDir();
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
        _serverUrl(directServer, '/geosite.dat'),
        directFile,
        resolveUri: Uri.parse,
        netClient: client,
      );
      expect(await directFile.readAsString(), 'direct-geodata');
      expect(directHits, 1);
      expect(proxyRequests, ['geodata-target.invalid/geoip.dat']);
    },
  );
}

String _serverUrl(HttpServer server, String path) =>
    'http://${server.address.address}:${server.port}$path';
