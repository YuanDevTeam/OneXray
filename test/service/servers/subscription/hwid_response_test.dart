import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/db/database/enum.dart';
import 'package:onexray/core/errors/failure.dart';
import 'package:onexray/core/network/client.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/l10n/localizations/app_localizations_en.dart';
import 'package:onexray/service/servers/outbound/state_db.dart';
import 'package:onexray/service/servers/subscription/failure.dart';
import 'package:onexray/service/servers/subscription/model.dart';
import 'package:onexray/service/servers/subscription/reader.dart';
import 'package:onexray/service/servers/subscription/service.dart';
import 'package:onexray/service/shared/event_bus/service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase database;

  setUp(() {
    final bus = AppEventBus();
    addTearDown(bus.close);
    database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
  });

  final cases = [
    (
      {
        'x-hwid-not-supported': ['true'],
        'x-hwid-limit': ['true'],
      },
      SubscriptionUpdateResult.hwidRequired,
      [200, 403],
    ),
    (
      {
        'X-Hwid-Max-Devices-Reached': ['TRUE'],
        'x-hwid-limit': ['true'],
      },
      SubscriptionUpdateResult.hwidLimitReached,
      [200, 403, 404],
    ),
    (
      {
        'X-Hwid-Active': ['true'],
        'X-Hwid-Blocked': ['true'],
      },
      SubscriptionUpdateResult.hwidRejected,
      [200, 403, 404],
    ),
    (
      {
        'x-hwid-limit': ['true'],
      },
      SubscriptionUpdateResult.hwidRejected,
      [403, 404],
    ),
    (
      {
        'x-hwid-active': ['true'],
        'x-hwid-limit': ['false'],
      },
      SubscriptionUpdateResult.downloadFailed,
      [403],
    ),
  ];

  for (final (headers, expected, statuses) in cases) {
    for (final status in statuses) {
      test(
        'HTTP $status / $expected is reported before parsing and preserves saved nodes',
        () async {
          final id = await database.subscriptionDao.insertRow(
            SubscriptionCompanion.insert(
              name: 'Provider',
              url: 'https://provider.example/sub',
              timestamp: DateTime.utc(2025),
              uploadBytes: const Value(10),
              downloadBytes: const Value(20),
              totalBytes: const Value(100),
              expireTimestamp: const Value(0),
              userInfoUpdatedAt: Value(DateTime.utc(2025)),
            ),
          );
          final row = (await database.subscriptionDao.searchRow(id))!;
          final nodeId = await database.coreConfigDao.insertRow(
            outboundCompanion({'tag': 'Saved node', 'protocol': 'socks'})
                .copyWith(subId: Value(id)),
          );
          final requests = <RequestOptions>[];
          final client = Dio()
            ..httpClientAdapter = _ResponseAdapter((options) {
              requests.add(options);
              return ResponseBody.fromString(
                // Providers can return remark-only subscriptions even with HTTP 200.
                'vless://00000000-0000-0000-0000-000000000000@example.com:443#Device%20limit',
                status,
                headers: {
                  ...headers,
                  'Subscription-Userinfo': [
                    'upload=0;download=0;total=0;expire=0',
                  ],
                },
              );
            });
          addTearDown(client.close);
          final pings = <int>[];
          final service = SubscriptionService.forTesting(
            database: database,
            client: NetClient.forTesting(client),
            schedulePing: pings.add,
          );

          final result = await service.refreshSubscriptionResult(row);
          expect(result.status, expected);
          expect(result.success, isFalse);
          expect(await database.subscriptionDao.searchRow(id), row);
          expect(
            (await database.coreConfigDao.allOutboundRowsWithDataBySubId(id))
                .single
                .id,
            nodeId,
          );
          expect(requests.single.headers['x-hwid'], isNull);
          expect(pings, isEmpty);
          expect(AppEventBus.instance.state.downloading, isFalse);

          final added = await service.insertSubscription(
            const SubscriptionInput(
              name: 'New',
              url: 'https://provider.example/another',
              hwidEnabled: true,
              hwid: 'draft-device-identity',
              ageSecretKey: 'secret',
              agePublicKey: 'public',
            ),
          );
          expect(added.status, expected);
          expect(await database.subscriptionDao.allRows, [row]);
          expect(requests.last.headers['x-hwid'], 'draft-device-identity');
          expect(requests.last.headers['X-Age-Public-Key'], 'public');
          expect(pings, isEmpty);
          if (expected != SubscriptionUpdateResult.downloadFailed) {
            final l = AppLocalizationsEn();
            expect(result.error, isNull);
            expect(subscriptionFailureMessage(l, expected), switch (expected) {
              SubscriptionUpdateResult.hwidRequired =>
                l.subscriptionHwidRequired,
              SubscriptionUpdateResult.hwidLimitReached =>
                l.subscriptionHwidLimitReached,
              _ => l.subscriptionHwidRejected,
            });
          }
        },
      );
    }
  }

  test(
    'normal responses use saved consent; active alone never opts in',
    () async {
      const channel = BasicMessageChannel<Object?>(
        'dev.flutter.pigeon.onexray.BridgeHostApi.invoke',
        BridgeHostApi.pigeonChannelCodec,
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var parsed = 0;
      messenger.setMockDecodedMessageHandler(channel, (request) async {
        final json = jsonDecode((request as List).single as String) as Map;
        expect(json['payload'], {'text': 'valid subscription'});
        if (json['method'] == 'decodeSubscriptionText') {
          return [
            jsonEncode({
              'success': true,
              'error': '',
              'data': {'text': json['payload']['text']},
            }),
          ];
        }
        expect(json['method'], 'convertShareLinksToXrayJson');
        parsed++;
        return [
          jsonEncode({
            'success': true,
            'error': '',
            'data': {
              'outbounds': [
                {'protocol': 'socks', 'tag': 'Node'},
              ],
            },
          }),
        ];
      });
      addTearDown(() => messenger.setMockDecodedMessageHandler(channel, null));
      final sent = <String?>[];
      String? userInfoHeader;
      final client = Dio()
        ..httpClientAdapter = _ResponseAdapter((options) {
          sent.add(options.headers['x-hwid'] as String?);
          return ResponseBody.fromString(
            'valid subscription',
            200,
            headers: {
              'x-hwid-active': ['true'],
              'x-hwid-limit': ['false'],
              if (userInfoHeader != null)
                'Subscription-Userinfo': [userInfoHeader],
            },
          );
        });
      addTearDown(client.close);
      final pings = <int>[];
      final service = SubscriptionService.forTesting(
        database: database,
        client: NetClient.forTesting(client),
        schedulePing: pings.add,
      );
      for (final enabled in [false, true]) {
        userInfoHeader = 'upload=100; download=200; total=1000; expire=0';
        final beforeDownload = DateTime.now().subtract(
          const Duration(seconds: 1),
        );
        final inserted = await service.insertSubscription(
          SubscriptionInput(
            name: 'Provider $enabled',
            url: 'https://provider.example/$enabled',
            hwidEnabled: enabled,
          ),
        );
        expect(inserted.success, isTrue);
        final row = (await database.subscriptionDao.searchRow(inserted.subId))!;
        expect(row.hwidEnabled, enabled);
        expect(sent.last, row.hwid);
        expect(row.hwid, enabled ? isNotNull : isNull);
        expect(row.uploadBytes, 100);
        expect(row.downloadBytes, 200);
        expect(row.totalBytes, 1000);
        expect(row.expireTimestamp, 0);
        expect(row.userInfoUpdatedAt!.isAfter(beforeDownload), isTrue);
        // A successful node refresh must neither fail on malformed metadata nor
        // retain a previous response's cache when metadata is absent.
        userInfoHeader = enabled ? null : 'upload=bad;total=-1;expire=NaN';
        expect((await service.refreshSubscriptionResult(row)).success, isTrue);
        final refreshed = (await database.subscriptionDao.searchRow(row.id))!;
        expect(refreshed.uploadBytes, isNull);
        expect(refreshed.downloadBytes, isNull);
        expect(refreshed.totalBytes, isNull);
        expect(refreshed.expireTimestamp, isNull);
        expect(refreshed.userInfoUpdatedAt, isNull);
        expect(sent.last, row.hwid);
        if (enabled) {
          await service.saveSubscriptionInput(
            row.id,
            SubscriptionInput(name: row.name, url: row.url),
          );
          expect(
            (await service.refreshSubscriptionResult(row)).success,
            isTrue,
          );
          expect(sent.last, isNull);
          expect(
            (await database.subscriptionDao.searchRow(row.id))!.hwid,
            row.hwid,
          );
        }
      }
      expect(parsed, 5);
      expect(pings, hasLength(5));
      expect(AppEventBus.instance.state.downloading, isFalse);
    },
    skip: !(Platform.isMacOS || Platform.isIOS || Platform.isAndroid),
  );

  test('HTTP 200 with X-Hwid-Active and X-Hwid-Limit succeeds when valid nodes are returned (3x-ui full slots)', () async {
    final client = Dio()
      ..httpClientAdapter = _ResponseAdapter((options) {
        return ResponseBody.fromString(
          'valid 3x-ui subscription',
          200,
          headers: {
            'X-Hwid-Active': ['true'],
            'X-Hwid-Limit': ['true'],
            'Subscription-Userinfo': [
              'upload=10; download=20; total=100; expire=0',
            ],
          },
        );
      });
    addTearDown(client.close);
    final pings = <int>[];
    final reader = SubscriptionConfigurationReader(
      decode: (text, {String? ageSecretKey}) async => text,
      readNodes: (text) async => [
        outboundCompanion({'tag': '3x-ui Node', 'protocol': 'vless'}),
      ],
    );
    final service = SubscriptionService.forTesting(
      database: database,
      client: NetClient.forTesting(client),
      configurationReader: reader,
      schedulePing: pings.add,
    );

    final inserted = await service.insertSubscription(
      const SubscriptionInput(
        name: '3x-ui',
        url: 'https://panel.example/sub/test',
        hwidEnabled: true,
        hwid: 'registered-device-hwid',
      ),
    );
    expect(inserted.success, isTrue);
    expect(inserted.status, SubscriptionUpdateResult.success);
    expect(inserted.count, 1);

    final row = (await database.subscriptionDao.searchRow(inserted.subId))!;
    final refreshed = await service.refreshSubscriptionResult(row);
    expect(refreshed.success, isTrue);
    expect(refreshed.status, SubscriptionUpdateResult.success);
    expect(refreshed.count, 1);
    expect(pings, [inserted.subId, inserted.subId]);
  });

  test('HTTP 200 with bare X-Hwid-Limit and empty or unparseable body reports hwidRejected and preserves saved nodes', () async {
    final id = await database.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: 'Legacy Provider',
        url: 'https://legacy.example/sub',
        timestamp: DateTime.utc(2025),
      ),
    );
    final row = (await database.subscriptionDao.searchRow(id))!;
    final nodeId = await database.coreConfigDao.insertRow(
      outboundCompanion({'tag': 'Saved node', 'protocol': 'socks'})
          .copyWith(subId: Value(id)),
    );
    var responseBody = '';
    final client = Dio()
      ..httpClientAdapter = _ResponseAdapter((options) {
        return ResponseBody.fromString(
          responseBody,
          200,
          headers: {
            'x-hwid-limit': ['true'],
          },
        );
      });
    addTearDown(client.close);
    var confirmCalls = 0;
    final reader = SubscriptionConfigurationReader(
      decode: (text, {String? ageSecretKey}) async => text,
      readNodes: (text) async => const [],
    );
    final service = SubscriptionService.forTesting(
      database: database,
      client: NetClient.forTesting(client),
      configurationReader: reader,
      schedulePing: (_) {},
    );

    // Empty HTTP 200 body with bare x-hwid-limit must reject without
    // prompting Remnawave format conversion.
    final emptyResult = await service.refreshSubscriptionResult(
      row.copyWith(panel: SubscriptionPanel.remnawave.name),
      confirmOrdinary: (_) async {
        confirmCalls++;
        return false;
      },
    );
    expect(emptyResult.status, SubscriptionUpdateResult.hwidRejected);
    expect(emptyResult.success, isFalse);
    expect(confirmCalls, 0);

    // Unparseable / zero-node body with bare x-hwid-limit also maps to
    // hwidRejected and keeps existing nodes intact.
    responseBody = 'Device limit reached';
    final zeroNodeResult = await service.refreshSubscriptionResult(row);
    expect(zeroNodeResult.status, SubscriptionUpdateResult.hwidRejected);
    expect(zeroNodeResult.success, isFalse);

    // Parse exception (e.g., malformed JSON text) with bare x-hwid-limit
    // also maps to hwidRejected rather than generic invalidContent.
    responseBody = '{not-valid-json';
    final parseFailureResult = await service.refreshSubscriptionResult(row);
    expect(parseFailureResult.status, SubscriptionUpdateResult.hwidRejected);
    expect(parseFailureResult.success, isFalse);
    expect(
      (await database.coreConfigDao.allOutboundRowsWithDataBySubId(id))
          .single
          .id,
      nodeId,
    );
  });

  test('HTTP 200 with X-Hwid-Limit on Remnawave plain-text rejection skips conversion prompt', () async {
    final id = await database.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: 'Remnawave Provider',
        url: 'https://remnawave.example/sub',
        panel: Value(SubscriptionPanel.remnawave.name),
        mode: Value(SubscriptionMode.providerManaged.name),
        timestamp: DateTime.utc(2025),
      ),
    );
    final row = (await database.subscriptionDao.searchRow(id))!;
    final nodeId = await database.coreConfigDao.insertRow(
      CoreConfigCompanion.insert(
        name: 'Saved profile',
        type: CoreConfigType.Remnawave.name,
        tags: '',
        delay: 0,
        subId: id,
        data: Value(
          base64Encode(
            utf8.encode('{"outbounds":[{"tag":"Saved","protocol":"socks"}]}'),
          ),
        ),
      ),
    );
    final client = Dio()
      ..httpClientAdapter = _ResponseAdapter((options) {
        return ResponseBody.fromString(
          'Device limit reached',
          200,
          headers: {
            'x-hwid-limit': ['true'],
          },
        );
      });
    addTearDown(client.close);
    var confirmCalls = 0;
    final reader = SubscriptionConfigurationReader(
      decode: (text, {String? ageSecretKey}) async => text,
      readNodes: (_) async => const [],
    );
    final service = SubscriptionService.forTesting(
      database: database,
      client: NetClient.forTesting(client),
      configurationReader: reader,
      schedulePing: (_) {},
    );

    final result = await service.refreshSubscriptionResult(
      row,
      confirmOrdinary: (_) async {
        confirmCalls++;
        return true;
      },
    );
    expect(result.status, SubscriptionUpdateResult.hwidRejected);
    expect(result.success, isFalse);
    expect(result.error, isNull);
    expect(confirmCalls, 0);
    expect(await database.coreConfigDao.searchRow(nodeId), isNotNull);
  });

  test('HTTP 200 with X-Hwid-Limit preserves non-format errors instead of reporting hwidRejected', () async {
    final id = await database.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: '3x-ui Provider',
        url: 'https://panel.example/geodata-fail',
        timestamp: DateTime.utc(2025),
      ),
    );
    final row = (await database.subscriptionDao.searchRow(id))!;
    final client = Dio()
      ..httpClientAdapter = _ResponseAdapter((options) {
        return ResponseBody.fromString(
          'valid body',
          200,
          headers: {
            'x-hwid-limit': ['true'],
          },
        );
      });
    addTearDown(client.close);
    final failure = const SocketException('geodata download failed');
    final reader = SubscriptionConfigurationReader(
      decode: (_, {String? ageSecretKey}) async => throw failure,
    );
    final service = SubscriptionService.forTesting(
      database: database,
      client: NetClient.forTesting(client),
      configurationReader: reader,
      schedulePing: (_) {},
    );

    final result = await service.refreshSubscriptionResult(row);
    expect(result.status, SubscriptionUpdateResult.invalidContent);
    expect(result.error, same(failure));
  });

  test('HTTP 200 with X-Hwid-Limit preserves GeoData and Xray validation FormatExceptions while rejecting non-config JSON', () async {
    final id = await database.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: '3x-ui Complete',
        url: 'https://panel.example/complete',
        mode: Value(SubscriptionMode.providerManaged.name),
        timestamp: DateTime.utc(2025),
      ),
    );
    final row = (await database.subscriptionDao.searchRow(id))!;
    final validConfigJson = jsonEncode({
      'remarks': 'Provider Node',
      'outbounds': [
        {'tag': 'proxy', 'protocol': 'freedom'},
      ],
    });
    var responseBody = validConfigJson;
    Map<String, List<String>> extraHeaders = const {};
    final client = Dio()
      ..httpClientAdapter = _ResponseAdapter((options) {
        return ResponseBody.fromString(
          responseBody,
          200,
          headers: {
            'x-hwid-limit': ['true'],
            ...extraHeaders,
          },
        );
      });
    addTearDown(client.close);
    final reader = SubscriptionConfigurationReader(
      decode: (text, {String? ageSecretKey}) async => text,
      withFiles: (action) => action(),
      validate: (_) async => 'xray core rejected config',
    );
    final service = SubscriptionService.forTesting(
      database: database,
      client: NetClient.forTesting(client),
      configurationReader: reader,
      schedulePing: (_) {},
    );

    // Valid Xray JSON failing testXray must not be misclassified as hwidRejected.
    final coreFailure = await service.refreshSubscriptionResult(row);
    expect(coreFailure.status, SubscriptionUpdateResult.invalidContent);
    expect(coreFailure.error, isA<FormatException>());

    // Invalid Happ routing header must not be misclassified as hwidRejected.
    extraHeaders = const {
      'routing': ['http://insecure.example/geoip.dat'],
    };
    final headerFailure = await service.refreshSubscriptionResult(row);
    expect(headerFailure.status, SubscriptionUpdateResult.invalidContent);
    expect(headerFailure.error, isA<FormatException>());

    // Non-config JSON error object with X-Hwid-Limit still maps to hwidRejected.
    extraHeaders = const {};
    responseBody = jsonEncode({'error': 'Device limit reached'});
    final hwidJsonFailure = await service.refreshSubscriptionResult(row);
    expect(hwidJsonFailure.status, SubscriptionUpdateResult.hwidRejected);
    expect(hwidJsonFailure.error, isNull);
  });

  test('insertSubscription prompts to enable HWID on hwidRequired, retries once on Allow, and cancels on Deny', () async {
    final sentHwids = <String?>[];
    var alwaysReject = false;
    final client = Dio()
      ..httpClientAdapter = _ResponseAdapter((options) {
        final hwid = options.headers['x-hwid'] as String?;
        sentHwids.add(hwid);
        if (alwaysReject || hwid == null) {
          return ResponseBody.fromString(
            '',
            403,
            headers: {
              'x-hwid-not-supported': ['true'],
            },
          );
        }
        return ResponseBody.fromString('ok', 200);
      });
    addTearDown(client.close);
    final reader = SubscriptionConfigurationReader(
      decode: (text, {String? ageSecretKey}) async => text,
      readNodes: (_) async => [
        outboundCompanion({'tag': 'Allowed Node', 'protocol': 'vless'}),
      ],
    );
    final service = SubscriptionService.forTesting(
      database: database,
      client: NetClient.forTesting(client),
      configurationReader: reader,
      schedulePing: (_) {},
    );

    // Deny leaves DB empty and returns cancelled without retrying.
    final promptNames = <String>[];
    final denied = await service.insertSubscription(
      const SubscriptionInput(
        name: 'Strict Provider',
        url: 'https://strict.example/sub',
      ),
      confirmHwid: (name) async {
        promptNames.add(name);
        return false;
      },
    );
    expect(denied.status, SubscriptionUpdateResult.hwidRequired);
    expect(failureCancelled(denied.error), isTrue);
    expect(promptNames, ['Strict Provider']);
    expect(sentHwids, [null]);
    expect(await database.subscriptionDao.allRows, isEmpty);

    // Allow enables HWID, generates UUID, retries once, and persists hwidEnabled + hwid.
    sentHwids.clear();
    promptNames.clear();
    final allowed = await service.insertSubscription(
      const SubscriptionInput(
        name: 'Strict Provider',
        url: 'https://strict.example/sub',
      ),
      confirmHwid: (name) async {
        promptNames.add(name);
        return true;
      },
    );
    expect(allowed.success, isTrue);
    expect(promptNames, ['Strict Provider']);
    expect(sentHwids, hasLength(2));
    expect(sentHwids[0], isNull);
    expect(sentHwids[1], isNotNull);
    final saved = (await database.subscriptionDao.searchRow(allowed.subId))!;
    expect(saved.hwidEnabled, isTrue);
    expect(saved.hwid, sentHwids[1]);

    // Retry that still returns hwidRequired does not prompt a second time.
    alwaysReject = true;
    sentHwids.clear();
    promptNames.clear();
    final stillRejected = await service.insertSubscription(
      const SubscriptionInput(
        name: 'Broken Provider',
        url: 'https://broken.example/sub',
      ),
      confirmHwid: (name) async {
        promptNames.add(name);
        return true;
      },
    );
    expect(stillRejected.status, SubscriptionUpdateResult.hwidRequired);
    expect(failureCancelled(stillRejected.error), isFalse);
    expect(stillRejected.enabledHwid, sentHwids[1]);
    expect(promptNames, ['Broken Provider']);
    expect(sentHwids, hasLength(2));
    expect(sentHwids[1], isNotNull);

    // Already enabled HWID never prompts.
    promptNames.clear();
    final preEnabled = await service.insertSubscription(
      const SubscriptionInput(
        name: 'Enabled Provider',
        url: 'https://enabled.example/sub',
        hwidEnabled: true,
      ),
      confirmHwid: (name) async {
        promptNames.add(name);
        return true;
      },
    );
    expect(preEnabled.status, SubscriptionUpdateResult.hwidRequired);
    expect(promptNames, isEmpty);
  });

  test('refreshSubscriptionResult and refreshAll respect HWID consent, reuse existing UUID, and keep generated UUID across failed retries', () async {
    final firstId = await database.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: 'First Sub',
        url: 'https://first.example/sub',
        timestamp: DateTime.utc(2025),
      ),
    );
    final secondId = await database.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: 'Second Sub',
        url: 'https://second.example/sub',
        hwidEnabled: const Value(false),
        hwid: const Value('existing-persisted-uuid'),
        timestamp: DateTime.utc(2025),
      ),
    );
    final thirdId = await database.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: 'Third Sub',
        url: 'https://third.example/sub',
        timestamp: DateTime.utc(2025),
        profileUpdateIntervalHours: const Value(12),
        uploadBytes: const Value(100),
        downloadBytes: const Value(200),
        totalBytes: const Value(1000),
        expireTimestamp: const Value(1800000000),
        userInfoUpdatedAt: Value(DateTime.utc(2025)),
      ),
    );
    for (final subId in [firstId, secondId, thirdId]) {
      await database.coreConfigDao.insertRow(
        outboundCompanion({'tag': 'Old $subId', 'protocol': 'socks'})
            .copyWith(subId: Value(subId)),
      );
    }

    var thirdShouldHitLimit = true;
    final sentByHost = <String, List<String?>>{};
    final client = Dio()
      ..httpClientAdapter = _ResponseAdapter((options) {
        final hwid = options.headers['x-hwid'] as String?;
        sentByHost.putIfAbsent(options.uri.host, () => []).add(hwid);
        if (hwid == null) {
          return ResponseBody.fromString(
            '',
            403,
            headers: {
              'x-hwid-not-supported': ['true'],
            },
          );
        }
        if (options.uri.host == 'third.example' && thirdShouldHitLimit) {
          return ResponseBody.fromString(
            '',
            403,
            headers: {
              'x-hwid-max-devices-reached': ['true'],
            },
          );
        }
        return ResponseBody.fromString('ok', 200);
      });
    addTearDown(client.close);
    final reader = SubscriptionConfigurationReader(
      decode: (text, {String? ageSecretKey}) async => text,
      readNodes: (_) async => [
        outboundCompanion({'tag': 'Fresh Node', 'protocol': 'vless'}),
      ],
    );
    final service = SubscriptionService.forTesting(
      database: database,
      client: NetClient.forTesting(client),
      configurationReader: reader,
      schedulePing: (_) {},
    );

    // Background refresh (no confirmHwid) never prompts or mutates DB.
    final firstRow = (await database.subscriptionDao.searchRow(firstId))!;
    final background = await service.refreshSubscriptionResult(firstRow);
    expect(background.status, SubscriptionUpdateResult.hwidRequired);
    expect(background.error, isNull);
    expect(
      (await database.subscriptionDao.searchRow(firstId))!.hwidEnabled,
      isFalse,
    );
    expect((await database.subscriptionDao.searchRow(firstId))!.hwid, isNull);

    // Refresh with Deny cancels cleanly and keeps DB untouched.
    final denied = await service.refreshSubscriptionResult(
      firstRow,
      confirmHwid: (_) async => false,
    );
    expect(denied.status, SubscriptionUpdateResult.hwidRequired);
    expect(failureCancelled(denied.error), isTrue);
    expect(
      (await database.subscriptionDao.searchRow(firstId))!.hwidEnabled,
      isFalse,
    );
    expect((await database.subscriptionDao.searchRow(firstId))!.hwid, isNull);

    // Refresh with Allow on subscription with existing disabled HWID reuses the exact same UUID.
    final secondRow = (await database.subscriptionDao.searchRow(secondId))!;
    final reused = await service.refreshSubscriptionResult(
      secondRow,
      confirmHwid: (_) async => true,
    );
    expect(reused.success, isTrue);
    expect(sentByHost['second.example'], [null, 'existing-persisted-uuid']);
    final updatedSecond = (await database.subscriptionDao.searchRow(secondId))!;
    expect(updatedSecond.hwidEnabled, isTrue);
    expect(updatedSecond.hwid, 'existing-persisted-uuid');

    // Refresh with Allow where retry fails persists hwidEnabled + generated UUID
    // and clears stale provider interval/package metadata, while preserving nodes.
    final thirdRow = (await database.subscriptionDao.searchRow(thirdId))!;
    final limitHit = await service.refreshSubscriptionResult(
      thirdRow,
      confirmHwid: (_) async => true,
    );
    expect(limitHit.status, SubscriptionUpdateResult.hwidLimitReached);
    expect(failureCancelled(limitHit.error), isFalse);
    final persistedThird = (await database.subscriptionDao.searchRow(thirdId))!;
    expect(persistedThird.hwidEnabled, isTrue);
    expect(persistedThird.hwid, isNotNull);
    expect(persistedThird.profileUpdateIntervalHours, isNull);
    expect(persistedThird.uploadBytes, isNull);
    expect(persistedThird.downloadBytes, isNull);
    expect(persistedThird.totalBytes, isNull);
    expect(persistedThird.expireTimestamp, isNull);
    expect(persistedThird.userInfoUpdatedAt, isNull);
    expect(sentByHost['third.example'], [null, persistedThird.hwid]);
    expect(
      (await database.coreConfigDao.allOutboundRowsWithDataBySubId(thirdId))
          .single
          .name,
      'Old $thirdId',
    );

    // Retrying after freeing a slot sends the exact saved HWID without prompting again.
    thirdShouldHitLimit = false;
    var promptedAgain = false;
    final recovered = await service.refreshSubscriptionResult(
      persistedThird,
      confirmHwid: (_) async {
        promptedAgain = true;
        return true;
      },
    );
    expect(recovered.success, isTrue);
    expect(promptedAgain, isFalse);
    expect(sentByHost['third.example']!.last, persistedThird.hwid);

    // refreshAll passes confirmHwid for the remaining disabled subscription.
    final prompted = <String>[];
    final allResults = await service.refreshAll(
      confirmHwid: (name) async {
        prompted.add(name);
        return true;
      },
    );
    expect(prompted, ['First Sub']);
    expect(allResults.values.every((r) => r.success), isTrue);
    final updatedFirst = (await database.subscriptionDao.searchRow(firstId))!;
    expect(updatedFirst.hwidEnabled, isTrue);
    expect(updatedFirst.hwid, isNotNull);
  });
}

class _ResponseAdapter implements HttpClientAdapter {
  _ResponseAdapter(this.respond);
  final ResponseBody Function(RequestOptions) respond;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => respond(options);

  @override
  void close({bool force = false}) {}
}
