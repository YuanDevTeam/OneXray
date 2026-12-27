import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/db/database/constants.dart';
import 'package:onexray/core/db/database/enum.dart';
import 'package:onexray/service/advanced/xray/data_update/state.dart';
import 'package:onexray/service/shared/event_bus/service.dart';
import 'package:onexray/service/servers/subscription/model.dart';
import 'package:onexray/service/servers/subscription/service.dart';
import 'package:onexray/service/servers/subscription/failure.dart';
import 'package:onexray/service/servers/outbound/state_db.dart';
import 'package:onexray/l10n/localizations/app_localizations_en.dart';
import 'package:onexray/core/errors/failure.dart';
import 'package:onexray/service/connect/runtime.dart';
import 'package:onexray/service/connect/settings.dart';

void main() {
  late AppDatabase database;

  setUp(() {
    final bus = AppEventBus();
    addTearDown(bus.close);
    database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
  });

  test(
    'insert and edit share input checks before any download or write',
    () async {
      var downloads = 0;
      final service = _service(database, (_) async {
        downloads++;
        throw StateError('Invalid input must not download');
      });
      final source = await _source(database);
      for (final (input, status) in [
        (
          const SubscriptionInput(name: ' ', url: 'https://example.com'),
          SubscriptionUpdateResult.nameRequired,
        ),
        (
          const SubscriptionInput(name: 'Name', url: ''),
          SubscriptionUpdateResult.urlRequired,
        ),
        (
          const SubscriptionInput(name: 'Name', url: 'http://example.com'),
          SubscriptionUpdateResult.urlInvalid,
        ),
        (
          const SubscriptionInput(
            name: 'Name',
            url: 'https://example.com',
            ageSecretKey: 'secret',
          ),
          SubscriptionUpdateResult.incompleteAgeKeys,
        ),
      ]) {
        expect((await service.insertSubscription(input)).status, status);
        expect(await service.saveSubscriptionInput(source.id, input), status);
      }
      expect(downloads, 0);
      expect(await database.subscriptionDao.searchRow(source.id), source);
    },
  );

  test('concurrent imports of one URL commit only one subscription', () async {
    final completed = Completer<SubscriptionLoadResult>();
    final bothStarted = Completer<void>();
    var downloads = 0;
    final service = _service(database, (_) {
      if (++downloads == 2) bothStarted.complete();
      return completed.future;
    });
    const input = SubscriptionInput(name: 'Name', url: 'https://example.com');
    final first = service.insertSubscription(input);
    final second = service.insertSubscription(input);
    await bothStarted.future;
    completed.complete(
      SubscriptionLoadResult(
        status: SubscriptionUpdateResult.success,
        rows: [_node('Node')],
      ),
    );
    final results = await Future.wait([first, second]);
    expect(results.where((r) => r.success), hasLength(1));
    expect(
      results.where((r) => r.status == SubscriptionUpdateResult.duplicateUrl),
      hasLength(1),
    );
    expect(
      (await database.subscriptionDao.allRows).where((r) => r.url == input.url),
      hasLength(1),
    );
    expect(
      (await service.insertSubscription(input)).status,
      SubscriptionUpdateResult.duplicateUrl,
    );
    expect(downloads, 2);
  });

  test('new subscriptions default to no HWID and opted-in sources get distinct IDs', () async {
    final inputs = <SubscriptionInput>[];
    final service = _service(database, (input) async {
      inputs.add(input);
      return SubscriptionLoadResult(
        status: SubscriptionUpdateResult.success,
        rows: [_node('Node')],
      );
    });
    for (final enabled in [false, true, true]) {
      final result = await service.insertSubscription(
        SubscriptionInput(
          name: 'Source ${inputs.length}',
          url: 'https://example.com/${inputs.length}',
          hwidEnabled: enabled,
        ),
      );
      expect(result.success, isTrue);
      final row = (await database.subscriptionDao.searchRow(result.subId))!;
      expect(row.hwidEnabled, enabled);
      expect(row.hwid, inputs.last.hwid);
      if (enabled) {
        expect(
          row.hwid,
          matches(
            RegExp(
              r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
            ),
          ),
        );
      } else {
        expect(row.hwid, isNull);
      }
    }
    expect(inputs[1].hwid, isNot(inputs[2].hwid));
  });

  test(
    'refresh, toggles and provider edits retain the original HWID',
    () async {
      final inputs = <SubscriptionInput>[];
      Future<SubscriptionLoadResult> load(SubscriptionInput input) async {
        inputs.add(input);
        return SubscriptionLoadResult(
          status: SubscriptionUpdateResult.success,
          rows: [_node('Node')],
        );
      }

      final service = _service(database, load);
      final result = await service.insertSubscription(
        const SubscriptionInput(
          name: 'Provider',
          url: 'https://example.com/one',
          hwidEnabled: true,
          hwid: 'draft-device-identity',
        ),
      );
      final row = (await database.subscriptionDao.searchRow(result.subId))!;
      expect(row.hwid, 'draft-device-identity');

      // A fresh service reads identity/consent from storage, not an in-memory map.
      final restarted = _service(database, load);
      for (final enabled in [false, true]) {
        expect(
          await restarted.saveSubscriptionInput(
            row.id,
            SubscriptionInput(
              name: 'Renamed',
              url: 'https://example.com/two',
              hwidEnabled: enabled,
            ),
          ),
          SubscriptionUpdateResult.success,
        );
        expect(
          (await restarted.refreshSubscriptionResult(row)).success,
          isTrue,
        );
        expect(inputs.last.hwid, row.hwid);
        expect(inputs.last.hwidEnabled, enabled);
      }
      await restarted.saveSubscriptionInput(
        row.id,
        const SubscriptionInput(
          name: 'Another provider',
          url: 'https://another.example/one',
        ),
      );
      final changed = (await database.subscriptionDao.searchRow(row.id))!;
      expect(changed.hwidEnabled, isFalse);
      expect(changed.hwid, row.hwid);
      await restarted.saveSubscriptionInput(
        row.id,
        SubscriptionInput(
          name: changed.name,
          url: changed.url,
          hwidEnabled: true,
          hwid: 'must-not-replace-the-saved-identity',
        ),
      );
      expect(
        (await restarted.refreshSubscriptionResult(changed)).success,
        isTrue,
      );
      expect(inputs.last.hwid, row.hwid);
    },
  );

  for (final enabled in [false, true]) {
    test(
      'first edit saves the generated draft HWID (enabled: $enabled)',
      () async {
        final source = await _source(database);
        final service = _service(
          database,
          (_) async =>
              throw StateError('Saving must not download the subscription'),
        );
        await service.saveSubscriptionInput(
          source.id,
          SubscriptionInput(
            name: source.name,
            url: source.url,
            hwidEnabled: enabled,
            hwid: 'first-draft-identity',
          ),
        );
        final saved = (await database.subscriptionDao.searchRow(source.id))!;
        expect(saved.hwid, 'first-draft-identity');
        expect(saved.hwidEnabled, enabled);
      },
    );
  }

  test('changing HWID consent rejects in-flight content', () async {
    final source = await _source(database);
    final keptId = await database.coreConfigDao.insertRow(
      _node('Keep', subId: source.id),
    );
    final started = Completer<void>();
    final pending = Completer<SubscriptionLoadResult>();
    final service = _service(database, (_) {
      started.complete();
      return pending.future;
    });
    final refresh = service.refreshSubscriptionResult(source);
    await started.future;
    await service.saveSubscriptionInput(
      source.id,
      SubscriptionInput(
        name: source.name,
        url: source.url,
        ageSecretKey: source.ageSecretKey,
        agePublicKey: source.agePublicKey,
        hwidEnabled: true,
      ),
    );
    pending.complete(
      SubscriptionLoadResult(
        status: SubscriptionUpdateResult.success,
        rows: [_node('Obsolete')],
      ),
    );
    expect((await refresh).superseded, isTrue);
    final nodes = await database.coreConfigDao.allOutboundRowsWithDataBySubId(
      source.id,
    );
    expect(nodes.single.id, keptId);
    expect(
      (await database.subscriptionDao.searchRow(source.id))!.timestamp,
      source.timestamp,
    );
  });

  test(
    'manual refresh-all joins repeats and continues after a failed source',
    () async {
      final first = await _source(database);
      final secondId = await database.subscriptionDao.insertRow(
        SubscriptionCompanion.insert(
          name: 'Second',
          url: 'https://example.com/second',
          timestamp: DateTime.now(),
        ),
      );
      final existing = await database.coreConfigDao.insertRow(
        _node('Keep', subId: first.id),
      );
      final started = Completer<void>();
      final release = Completer<void>();
      var calls = 0;
      final pings = <int>[];
      final service = _service(database, (input) async {
        expect(AppEventBus.instance.state.downloading, isTrue);
        calls++;
        if (input.name == first.name) {
          started.complete();
          await release.future;
          return const SubscriptionLoadResult(
            status: SubscriptionUpdateResult.invalidContent,
          );
        }
        return SubscriptionLoadResult(
          status: SubscriptionUpdateResult.success,
          rows: [_node('New')],
        );
      }, pings: pings);
      final refreshing = service.refreshAll();
      await started.future;
      expect(identical(refreshing, service.refreshAll()), isTrue);
      release.complete();
      final results = await refreshing;
      expect(results.values.map((row) => row.success), [false, true]);
      expect(calls, 2);
      expect(pings, [secondId]);
      expect(await database.coreConfigDao.searchRow(existing), isNotNull);
      expect(AppEventBus.instance.state.downloading, isFalse);
      final message = subscriptionRefreshMessage(AppLocalizationsEn(), results);
      expect(message, contains('Source:'));
      expect(message, contains('Second:'));
      expect(message, contains(AppLocalizationsEn().prototypeUsableNodes(1)));
    },
  );

  test('clear-data stops the refresh-all batch and releases loading', () async {
    await _source(database);
    await database.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: 'Later',
        url: 'https://example.com/later',
        timestamp: DateTime.now(),
      ),
    );
    final started = Completer<void>();
    final release = Completer<void>();
    var calls = 0;
    final service = _service(database, (_) async {
      calls++;
      started.complete();
      await release.future;
      return SubscriptionLoadResult(
        status: SubscriptionUpdateResult.success,
        rows: [_node('New')],
      );
    });
    final refreshing = service.refreshAll();
    final cancelled = expectLater(
      refreshing,
      throwsA(isA<AppFailure>().having((e) => e.code, 'code', 'cancelled')),
    );
    await started.future;
    final paused = service.pauseForDataClear();
    release.complete();
    await cancelled;
    await paused;
    expect(calls, 1);
    expect(AppEventBus.instance.state.downloading, isFalse);
    service.resumeAfterDataClear();
  });

  test('source edits do not download, and global automatic opt-out still allows manual refresh', () async {
    final source = await _source(database);
    final nodeId = await database.coreConfigDao.insertRow(
      _node('Existing', subId: source.id),
    );
    final original = await database.coreConfigDao.searchRow(nodeId);
    var downloads = 0;
    final service = _service(database, (input) async {
      downloads++;
      expect(input.url, 'https://example.com/new');
      expect(input.ageSecretKey, 'new-secret');
      return SubscriptionLoadResult(
        status: SubscriptionUpdateResult.success,
        rows: [_node('Refreshed')],
      );
    });
    expect(
      await service.saveSubscriptionInput(
        source.id,
        const SubscriptionInput(
          name: 'Renamed',
          url: 'https://example.com/new',
          ageSecretKey: 'new-secret',
          agePublicKey: 'new-public',
        ),
      ),
      SubscriptionUpdateResult.success,
    );
    expect(downloads, 0);
    expect(await database.coreConfigDao.searchRow(nodeId), original);
    final saved = (await database.subscriptionDao.searchRow(source.id))!;
    expect(saved.timestamp, source.timestamp);
    await service.refreshOutdatedSubscription(
      autoUpdateState: AutoUpdateState()..subscriptionEnabled = false,
    );
    expect(downloads, 0);
    expect(await database.subscriptionDao.searchRow(source.id), saved);
    final result = await service.refreshSubscriptionResult(saved);
    expect(result.success, isTrue);
    expect(downloads, 1);
  });

  for (final useProvider in [true, false]) {
    test(
      'automatic updates with provider intervals ${useProvider ? "on" : "off"}',
      () async {
        final now = DateTime.now();
        for (final (name, age, hours) in [
          ('Due', const Duration(hours: 25), null),
          ('Fresh', const Duration(hours: 1), null),
          ('Hourly', const Duration(hours: 1), 1),
          ('Not yet', const Duration(minutes: 58), 1),
          ('Twice daily', const Duration(hours: 13), 12),
          ('Weekly', const Duration(days: 2), 168),
        ]) {
          await database.subscriptionDao.insertRow(
            SubscriptionCompanion.insert(
              name: name,
              url: 'https://example.com/${Uri.encodeComponent(name)}',
              timestamp: now.subtract(age),
              profileUpdateIntervalHours: Value(hours),
            ),
          );
        }
        final downloads = <String>[];
        final service = _service(database, (input) async {
          downloads.add(input.name);
          return SubscriptionLoadResult(
            status: SubscriptionUpdateResult.success,
            rows: [_node(input.name)],
          );
        });
        final settings = AutoUpdateState()
          ..subscriptionEnabled = false
          ..useServerSubscriptionInterval = useProvider
          ..subscriptionInterval = AutoUpdateInterval.oneDay;

        await service.refreshOutdatedSubscription(autoUpdateState: settings);
        expect(downloads, isEmpty);

        settings.subscriptionEnabled = true;
        await service.refreshOutdatedSubscription(autoUpdateState: settings);
        expect(
          downloads,
          unorderedEquals(
            useProvider ? ['Due', 'Hourly', 'Twice daily'] : ['Due', 'Weekly'],
          ),
        );

        downloads.clear();
        await service.refreshOutdatedSubscription(autoUpdateState: settings);
        expect(downloads, isEmpty);
      },
    );
  }

  test('hourly provider interval stays on schedule across slow downloads and timer jitter', () async {
    var clock = DateTime(2026, 12, 23, 10, 0, 0);
    final id = await database.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: 'Hourly',
        url: 'https://example.com/hourly',
        timestamp: clock.subtract(const Duration(hours: 1)),
        profileUpdateIntervalHours: const Value(1),
      ),
    );
    var downloads = 0;
    final service = _service(database, (input) async {
      downloads++;
      clock = clock.add(const Duration(seconds: 90));
      return SubscriptionLoadResult(
        status: SubscriptionUpdateResult.success,
        rows: [_node(input.name)],
        profileUpdateIntervalHours: 1,
      );
    }, now: () => clock);
    final settings = AutoUpdateState()
      ..subscriptionEnabled = true
      ..useServerSubscriptionInterval = true
      ..subscriptionInterval = AutoUpdateInterval.oneDay;

    await service.refreshOutdatedSubscription(autoUpdateState: settings);
    expect(downloads, 1);
    expect(
      (await database.subscriptionDao.searchRow(id))!.timestamp,
      DateTime(2026, 12, 23, 10, 0, 0),
    );

    // Next hourly timer fires 5 seconds early relative to the first check.
    clock = DateTime(2026, 12, 23, 10, 59, 55);
    await service.refreshOutdatedSubscription(autoUpdateState: settings);
    expect(downloads, 2);
    expect(
      (await database.subscriptionDao.searchRow(id))!.timestamp,
      DateTime(2026, 12, 23, 10, 59, 55),
    );

    // 58 minutes later is still not due.
    clock = DateTime(2026, 12, 23, 11, 57, 55);
    await service.refreshOutdatedSubscription(autoUpdateState: settings);
    expect(downloads, 2);
  });

  test('sequential automatic refreshes record each subscription start time independently', () async {
    var clock = DateTime(2026, 12, 23, 10, 0, 0);
    final firstId = await database.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: 'Slow First',
        url: 'https://example.com/first',
        timestamp: clock.subtract(const Duration(hours: 1)),
        profileUpdateIntervalHours: const Value(1),
      ),
    );
    final secondId = await database.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: 'Second',
        url: 'https://example.com/second',
        timestamp: clock.subtract(const Duration(hours: 1)),
        profileUpdateIntervalHours: const Value(1),
      ),
    );
    final downloads = <String>[];
    final service = _service(database, (input) async {
      downloads.add(input.name);
      clock = clock.add(
        input.name == 'Slow First'
            ? const Duration(minutes: 3)
            : const Duration(seconds: 20),
      );
      return SubscriptionLoadResult(
        status: SubscriptionUpdateResult.success,
        rows: [_node(input.name)],
        profileUpdateIntervalHours: 1,
      );
    }, now: () => clock);
    final settings = AutoUpdateState()
      ..subscriptionEnabled = true
      ..useServerSubscriptionInterval = true
      ..subscriptionInterval = AutoUpdateInterval.oneDay;

    await service.refreshOutdatedSubscription(autoUpdateState: settings);
    expect(downloads, ['Slow First', 'Second']);
    expect(
      (await database.subscriptionDao.searchRow(firstId))!.timestamp,
      DateTime(2026, 12, 23, 10, 0, 0),
    );
    expect(
      (await database.subscriptionDao.searchRow(secondId))!.timestamp,
      DateTime(2026, 12, 23, 10, 3, 0),
    );

    // At 11:00, Slow First is due again, while Second (started at 10:03) is not.
    downloads.clear();
    clock = DateTime(2026, 12, 23, 11, 0, 0);
    await service.refreshOutdatedSubscription(autoUpdateState: settings);
    expect(downloads, ['Slow First']);

    // At 11:03, Second reaches its 1-hour interval and refreshes.
    downloads.clear();
    clock = DateTime(2026, 12, 23, 11, 3, 0);
    await service.refreshOutdatedSubscription(autoUpdateState: settings);
    expect(downloads, ['Second']);
  });

  test('saving source form invalidates an earlier in-flight refresh', () async {
    final source = await _source(database);
    final started = Completer<void>();
    final release = Completer<void>();
    final service = _service(database, (_) async {
      started.complete();
      await release.future;
      return SubscriptionLoadResult(
        status: SubscriptionUpdateResult.success,
        rows: [_node('Obsolete')],
      );
    });
    final refresh = service.refreshSubscriptionResult(source);
    await started.future;
    expect(AppEventBus.instance.state.downloading, isTrue);
    expect(
      await service.saveSubscriptionInput(
        source.id,
        const SubscriptionInput(name: 'New', url: 'https://example.com/new'),
      ),
      SubscriptionUpdateResult.success,
    );
    release.complete();
    expect((await refresh).superseded, isTrue);
    expect(AppEventBus.instance.state.downloading, isFalse);
    expect((await database.subscriptionDao.searchRow(source.id))!.name, 'New');
    expect(
      await database.coreConfigDao.allOutboundRowsWithDataBySubId(source.id),
      isEmpty,
    );
  });

  test('nonempty import reports the number of saved nodes without persisting counts', () async {
    final imported = _node('Imported');
    final pings = <int>[];
    final service = _service(
      database,
      (_) async => SubscriptionLoadResult(
        status: SubscriptionUpdateResult.success,
        rows: [imported],
      ),
      pings: pings,
    );
    final result = await service.insertSubscription(
      const SubscriptionInput(name: 'Source', url: 'https://example.com/sub'),
    );

    expect(result.success, isTrue);
    expect(result.count, 1);
    final source = (await database.subscriptionDao.allRows).single;
    final row = (await database.coreConfigDao.allOutboundRowsWithDataBySubId(
      source.id,
    )).single;
    expect(row.data, imported.data.value);
    expect(readOutboundFromDbData(row)['tag'], 'Imported');
    expect(pings, [source.id]);
  });

  test('refresh replaces all source rows, cleans stale references, and flags active VPN', () async {
    final source = await _source(database);
    final originals = <CoreConfigData>[];
    for (final name in [
      'Run A',
      'Run B',
      'Fixed',
      'Exit',
      'Favorite',
      'Replace',
    ]) {
      final id = await database.coreConfigDao.insertRow(
        _node(
          name,
          subId: source.id,
        ).copyWith(favorite: Value(name == 'Favorite')),
      );
      originals.add((await database.coreConfigDao.searchRow(id))!);
    }
    final otherSource = await database.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: 'Other',
        url: 'https://example.com/other',
        timestamp: DateTime.utc(2024),
      ),
    );
    final otherFavId = await database.coreConfigDao.insertRow(
      _node(
        'Other fav',
        subId: otherSource,
      ).copyWith(favorite: const Value(true)),
    );
    final manualFavId = await database.coreConfigDao.insertRow(
      _node('Manual fav', subId: 0).copyWith(favorite: const Value(true)),
    );
    await database.connectionConfigDao.commit(
      configurationJson: ConnectionConfiguration(
        connection: ConnectionSettings(
          selection: ServerSelection.server(originals[2].id),
          rememberedOrdinarySelection: ServerSelection.server(originals[2].id),
          finalExitId: originals[3].id,
        ),
      ).encode(),
    );
    var references = SubscriptionNodeReferences(
      runningIds: {originals[0].id, originals[1].id},
      runningSourceIds: {source.id},
    );
    final service = _service(
      database,
      (_) async => SubscriptionLoadResult(
        status: SubscriptionUpdateResult.success,
        rows: [_node('Run A'), _node('New')],
      ),
      readReferences: () => references,
    );

    final result = await service.refreshSubscriptionResult(source);
    expect(result.success, isTrue);
    expect(result.count, 2);
    expect(result.affectedRunningVpn, isTrue);
    for (final row in originals) {
      expect(await database.coreConfigDao.searchRow(row.id), isNull);
    }
    expect(
      await database.coreConfigDao.allOutboundRowsWithDataBySubId(source.id),
      hasLength(2),
    );
    // Unrelated subscriptions and manual favorites remain untouched.
    expect(await database.coreConfigDao.searchRow(otherFavId), isNotNull);
    expect(await database.coreConfigDao.searchRow(manualFavId), isNotNull);

    final savedConfig = ConnectionConfiguration.fromJson(
      jsonDecode((await database.connectionConfigDao.read()).configurationJson)
          as Map<String, dynamic>,
    );
    expect(savedConfig.connection.selection.kind, SelectionKind.source);
    expect(savedConfig.connection.selection.id, source.id);
    expect(
      savedConfig.connection.rememberedOrdinarySelection?.kind,
      SelectionKind.source,
    );
    expect(savedConfig.connection.rememberedOrdinarySelection?.id, source.id);
    expect(savedConfig.connection.configuredFinalExitId, isNull);

    final updated = (await database.subscriptionDao.searchRow(source.id))!;
    expect(updated.timestamp.isAfter(source.timestamp), isTrue);
    expect(updated.ageSecretKey, source.ageSecretKey);
    expect(updated.agePublicKey, source.agePublicKey);

    // A second refresh while the user kept the old VPN running still detects
    // the active subscription via runningSourceIds and creates no duplicates.
    final second = await service.refreshSubscriptionResult(updated);
    expect(second.success, isTrue);
    expect(second.affectedRunningVpn, isTrue);
    expect(
      await database.coreConfigDao.allOutboundRowsWithDataBySubId(source.id),
      hasLength(2),
    );

    // Once disconnected or running another subscription, refresh reports false.
    references = SubscriptionNodeReferences(
      runningIds: {otherFavId},
      runningSourceIds: {otherSource},
    );
    final third = await service.refreshSubscriptionResult(updated);
    expect(third.success, isTrue);
    expect(third.affectedRunningVpn, isFalse);
    expect(
      await database.coreConfigDao.allOutboundRowsWithDataBySubId(source.id),
      hasLength(2),
    );
  });

  test(
    'empty or failed results leave nodes and source metadata intact',
    () async {
      final source = await _source(database);
      final nodeId = await database.coreConfigDao.insertRow(
        _node('Existing', subId: source.id),
      );
      final before = await database.coreConfigDao.searchRow(nodeId);
      var loaded = const SubscriptionLoadResult(
        status: SubscriptionUpdateResult.success,
      );
      final service = _service(database, (_) async => loaded);
      final inserted = await service.insertSubscription(
        const SubscriptionInput(
          name: 'Empty',
          url: 'https://example.com/empty',
        ),
      );
      expect(inserted.success, isFalse);
      expect(inserted.status, SubscriptionUpdateResult.invalidContent);
      expect(await database.subscriptionDao.allRows, hasLength(1));
      final empty = await service.refreshSubscriptionResult(source);
      expect(empty.success, isFalse);
      expect(empty.status, SubscriptionUpdateResult.invalidContent);
      loaded = const SubscriptionLoadResult(
        status: SubscriptionUpdateResult.downloadFailed,
      );
      final failed = await service.refreshSubscriptionResult(source);
      expect(failed.status, SubscriptionUpdateResult.downloadFailed);
      expect(await database.subscriptionDao.searchRow(source.id), source);
      expect(await database.coreConfigDao.searchRow(nodeId), before);
    },
  );

  test(
    'an insert failure rolls back deletion and source metadata together',
    () async {
      final localId = await database.coreConfigDao.insertRow(_node('Local'));
      final source = await _source(database);
      final oldId = await database.coreConfigDao.insertRow(
        _node('Existing', subId: source.id),
      );
      final before = await database.coreConfigDao.searchRow(oldId);
      await database.customStatement('''
        CREATE TRIGGER fail_subscription_import BEFORE INSERT ON core_config
        WHEN NEW.name = 'Replacement'
        BEGIN SELECT RAISE(FAIL, 'fixture write failure'); END
      ''');
      final service = _service(
        database,
        (_) async => SubscriptionLoadResult(
          status: SubscriptionUpdateResult.success,
          rows: [_node('Replacement')],
        ),
      );
      final result = await service.refreshSubscriptionResult(source);
      expect(result.status, SubscriptionUpdateResult.writeFailed);
      expect(await database.coreConfigDao.searchRow(oldId), before);
      expect(await database.subscriptionDao.searchRow(source.id), source);
      expect((await database.coreConfigDao.searchRow(localId))!.name, 'Local');
    },
  );

  test(
    'duplicate refresh shares work and an edit supersedes its old response',
    () async {
      final source = await _source(database);
      final oldResponse = Completer<SubscriptionLoadResult>();
      final started = Completer<void>();
      var oldLoads = 0;
      final service = _service(database, (input) async {
        if (input.url == source.url) {
          oldLoads += 1;
          started.complete();
          return oldResponse.future;
        }
        return SubscriptionLoadResult(
          status: SubscriptionUpdateResult.success,
          rows: [_node('New URL')],
        );
      });
      final first = service.refreshSubscriptionResult(source);
      final duplicate = service.refreshSubscriptionResult(source);
      await started.future;
      expect(
        await service.saveSubscriptionInput(
          source.id,
          const SubscriptionInput(
            name: 'Edited source',
            url: 'https://example.com/new',
            ageSecretKey: 'new-secret',
            agePublicKey: 'new-public',
          ),
        ),
        SubscriptionUpdateResult.success,
      );
      oldResponse.complete(
        SubscriptionLoadResult(
          status: SubscriptionUpdateResult.success,
          rows: [_node('Obsolete')],
        ),
      );
      final obsolete = await first;
      expect(await duplicate, same(obsolete));
      expect(obsolete.superseded, isTrue);
      expect(obsolete.success, isFalse);
      expect(obsolete.count, 0);
      expect(oldLoads, 1);
      final current = (await database.subscriptionDao.searchRow(source.id))!;
      expect(current.url, 'https://example.com/new');
      expect(current.ageSecretKey, 'new-secret');
      // Editing the source no longer downloads; its next refresh uses the edit.
      expect(
        (await service.refreshSubscriptionResult(current)).success,
        isTrue,
      );
      expect(
        (await database.coreConfigDao.allOutboundRowsWithDataBySubId(source.id))
            .single
            .name,
        'New URL',
      );
    },
  );

  test(
    'clear-data waits for in-flight downloads before replacing their rows',
    () async {
      final source = await _source(database);
      final oldNodeId = await database.coreConfigDao.insertRow(
        _node('Before restore', subId: source.id),
      );
      final response = Completer<SubscriptionLoadResult>();
      final started = Completer<void>();
      final service = _service(database, (_) {
        started.complete();
        return response.future;
      });
      final oldRequest = service.refreshSubscriptionResult(source);
      await started.future;
      var restoreStarted = false;
      final restoring = service.pauseForDataClear().then((_) async {
        restoreStarted = true;
        await database.transaction(() async {
          await database.coreConfigDao.clear();
          await database.subscriptionDao.clear();
          await database.subscriptionDao.insertRow(source.toCompanion(false));
          await database.coreConfigDao.insertRow(
            _node('Restored', subId: source.id).copyWith(id: Value(oldNodeId)),
          );
        });
      });
      addTearDown(() async {
        if (!response.isCompleted) {
          response.complete(
            const SubscriptionLoadResult(
              status: SubscriptionUpdateResult.downloadFailed,
            ),
          );
        }
        await oldRequest;
        await restoring;
      });
      expect(restoreStarted, isFalse);
      await expectLater(
        service.refreshSubscriptionResult(source),
        throwsStateError,
      );
      response.complete(
        SubscriptionLoadResult(
          status: SubscriptionUpdateResult.success,
          rows: [_node('Old downloaded data')],
        ),
      );
      await oldRequest;
      await restoring;
      expect(restoreStarted, isTrue);
      final restoredRows = await database.coreConfigDao
          .allOutboundRowsWithDataBySubId(source.id);
      expect(restoredRows, hasLength(1));
      expect(restoredRows.single.id, oldNodeId);
      expect(restoredRows.single.name, 'Restored');
      expect(await database.subscriptionDao.searchRow(source.id), source);
    },
  );

  test(
    'explicit source deletion removes referenced rows without orphaning them',
    () async {
      final source = await _source(database);
      final rawId = await database.coreConfigDao.insertRow(
        _node(
          'Legacy Raw',
          subId: source.id,
        ).copyWith(type: const Value('raw')),
      );
      final originalRaw = await database.coreConfigDao.searchRow(rawId);
      final fullId = await database.coreConfigDao.insertRow(
        _provider(
          'Full',
          subId: source.id,
        ).copyWith(favorite: const Value(true)),
      );
      await database.coreConfigDao.insertRow(
        _node(
          'Favorite',
          subId: source.id,
        ).copyWith(favorite: const Value(true)),
      );
      final localId = await database.coreConfigDao.insertRow(_node('Local'));
      final service = _service(
        database,
        (_) async => const SubscriptionLoadResult(
          status: SubscriptionUpdateResult.invalidContent,
        ),
      );
      expect(await database.subscriptionDao.deleteRow(0), 0);
      expect(
        await service.deleteSubscription(
          source.id,
          prepareDeletion: (_) async => false,
        ),
        0,
      );
      expect(
        await database.coreConfigDao.allOutboundRowsWithDataBySubId(source.id),
        hasLength(1),
      );
      expect(
        await service.deleteSubscription(
          source.id,
          prepareDeletion: (_) async => true,
        ),
        1,
      );
      expect(await database.subscriptionDao.searchRow(source.id), isNull);
      expect(
        await database.coreConfigDao.allOutboundRowsWithDataBySubId(source.id),
        isEmpty,
      );
      expect(await database.coreConfigDao.searchRow(localId), isNotNull);
      expect(await database.coreConfigDao.searchRow(rawId), originalRaw);
      expect(await database.coreConfigDao.searchRow(fullId), isNull);
    },
  );

  for (final mode in SubscriptionMode.values) {
    test(
      'new dual cache source persists $mode and reports only active imports',
      () async {
        final pings = <int>[];
        final service = _service(database, (input) async {
          expect(
            input.mode,
            mode == SubscriptionMode.providerManaged ? isNull : mode,
          );
          return SubscriptionLoadResult(
            status: SubscriptionUpdateResult.success,
            mode: mode,
            rows: [
              _provider('One'),
              _provider('Two'),
              _node('A'),
              _node('B'),
              _node('C'),
            ],
          );
        }, pings: pings);
        final result = await service.insertSubscription(
          SubscriptionInput(
            name: 'Full source',
            url: 'https://example.com/full',
            mode: mode == SubscriptionMode.appManaged ? mode : null,
          ),
        );
        expect(result.success, isTrue);
        expect(result.count, mode == SubscriptionMode.providerManaged ? 2 : 3);
        final source = (await database.subscriptionDao.searchRow(
          result.subId,
        ))!;
        expect(source.mode, mode.name);
        final rows = await database.select(database.coreConfig).get();
        expect(rows, hasLength(5));
        expect(rows.every((row) => row.subId == source.id), isTrue);
        expect(
          await database.coreConfigDao.allActiveServerRows(),
          hasLength(result.count),
        );
        expect(
          pings,
          mode == SubscriptionMode.appManaged ? [source.id] : isEmpty,
        );
      },
    );
  }

  test('provider refresh replaces all old rows without duplicates and clears references', () async {
    final source = (await _source(database)).copyWith(mode: 'providerManaged');
    await database.subscriptionDao.updateRow(source);
    final old = <CoreConfigData>[];
    for (var index = 0; index < 4; index++) {
      final id = await database.coreConfigDao.insertRow(
        _provider(
          index == 0 ? 'Same' : 'Old $index',
          subId: source.id,
        ).copyWith(favorite: Value(index == 2)),
      );
      old.add((await database.coreConfigDao.searchRow(id))!);
    }
    final exitId = await database.coreConfigDao.insertRow(
      _node('Old exit', subId: source.id),
    );
    await database.connectionConfigDao.commit(
      configurationJson: ConnectionConfiguration(
        connection: ConnectionSettings(
          selection: ServerSelection.server(old[1].id),
          rememberedOrdinarySelection: ServerSelection.server(exitId),
          finalExitId: exitId,
        ),
      ).encode(),
    );
    var references = SubscriptionNodeReferences(
      runningIds: {old[0].id},
      runningSourceIds: {source.id},
    );
    final pings = <int>[];
    final service = _service(
      database,
      (_) async => SubscriptionLoadResult(
        status: SubscriptionUpdateResult.success,
        mode: SubscriptionMode.providerManaged,
        rows: [
          _provider('Same'),
          _provider('New'),
          _node('A'),
          _node('B'),
          _node('C'),
        ],
      ),
      readReferences: () => references,
      pings: pings,
    );
    final result = await service.refreshSubscriptionResult(source);
    expect(result.success, isTrue);
    expect(result.count, 2);
    expect(result.affectedRunningVpn, isTrue);
    for (final row in old) {
      expect(await database.coreConfigDao.searchRow(row.id), isNull);
    }
    expect(await database.coreConfigDao.searchRow(exitId), isNull);
    final rows = await database.select(database.coreConfig).get();
    expect(rows, hasLength(5));
    expect(rows.where((row) => row.name == 'Same'), hasLength(1));
    expect(pings, isEmpty);

    final savedConfig = ConnectionConfiguration.fromJson(
      jsonDecode((await database.connectionConfigDao.read()).configurationJson)
          as Map<String, dynamic>,
    );
    expect(savedConfig.connection.selection.kind, SelectionKind.source);
    expect(savedConfig.connection.selection.id, source.id);
    // Provider mode does not restore source(id) as an ordinary remembered plan.
    expect(savedConfig.connection.rememberedOrdinarySelection, isNull);
    expect(savedConfig.connection.configuredFinalExitId, isNull);

    references = const SubscriptionNodeReferences();
    final second = await service.refreshSubscriptionResult(source);
    expect(second.count, 2);
    expect(second.affectedRunningVpn, isFalse);
    expect(await database.select(database.coreConfig).get(), hasLength(5));
  });

  test('zero active provider imports and mode mismatch preserve the complete old source', () async {
    final source = (await _source(database)).copyWith(mode: 'providerManaged');
    await database.subscriptionDao.updateRow(source);
    final id = await database.coreConfigDao.insertRow(
      _provider('Saved', subId: source.id),
    );
    final saved = await database.coreConfigDao.searchRow(id);
    for (final mode in SubscriptionMode.values) {
      final service = _service(
        database,
        (_) async => SubscriptionLoadResult(
          status: SubscriptionUpdateResult.success,
          mode: mode,
          rows: [_node('Only derived')],
        ),
      );
      final result = await service.refreshSubscriptionResult(source);
      expect(result.status, SubscriptionUpdateResult.invalidContent);
      expect(await database.subscriptionDao.searchRow(source.id), source);
      expect(await database.coreConfigDao.searchRow(id), saved);
    }
  });

  test(
    'source selection remains compatible with either active cache type',
    () async {
      final source = await _source(database);
      final ordinaryId = await database.coreConfigDao.insertRow(
        _node('Derived', subId: source.id),
      );
      final providerId = await database.coreConfigDao.insertRow(
        _provider('Complete', subId: source.id),
      );
      final configuration = ConnectionConfiguration(
        connection: ConnectionSettings(
          selection: ServerSelection.source(source.id),
        ),
      );
      await database.connectionConfigDao.commit(
        configurationJson: configuration.encode(),
      );
      final service = _service(
        database,
        (_) async => throw StateError('Availability must not download'),
      );
      for (final mode in SubscriptionMode.values) {
        await database.subscriptionDao.updateRow(
          source.copyWith(mode: mode.name),
        );
        final availability = await service.modeAvailability(source.id);
        expect(availability.count, 1);
        expect(availability.hasActiveCache, isTrue);
        expect(availability.selectedCompatible, isTrue);
        expect(
          (await database.connectionConfigDao.read()).configurationJson,
          configuration.encode(),
        );
      }
      await database.subscriptionDao.updateRow(
        source.copyWith(mode: SubscriptionMode.providerManaged.name),
      );
      final provider = (await database.coreConfigDao.searchRow(providerId))!;
      await database.coreConfigDao.deleteRow(provider);
      final unavailable = await service.modeAvailability(source.id);
      expect(unavailable.count, 0);
      expect(unavailable.selectedCompatible, isFalse);
      expect(await database.coreConfigDao.searchRow(ordinaryId), isNotNull);
    },
  );

  test('local mode switches preserve both caches and report refresh or reselect warnings', () async {
    final source = (await _source(database)).copyWith(
      uploadBytes: const Value(100),
      downloadBytes: const Value(200),
      totalBytes: const Value(500),
      userInfoUpdatedAt: Value(DateTime(2026)),
    );
    await database.subscriptionDao.updateRow(source);
    final ordinaryId = await database.coreConfigDao.insertRow(
      _node('Derived', subId: source.id),
    );
    final providerId = await database.coreConfigDao.insertRow(
      _provider('Complete', subId: source.id),
    );
    final caches = await database.select(database.coreConfig).get();
    final configuration = ConnectionConfiguration(
      connection: ConnectionSettings(
        selection: ServerSelection.server(ordinaryId),
      ),
    );
    await database.connectionConfigDao.commit(
      configurationJson: configuration.encode(),
    );
    final pings = <int>[];
    final service = _service(
      database,
      (_) async => throw StateError('Mode edits must not download'),
      pings: pings,
    );
    Future<void> save(SubscriptionMode mode) async {
      expect(
        await service.saveSubscriptionInput(
          source.id,
          SubscriptionInput(
            name: source.name,
            url: source.url,
            ageSecretKey: source.ageSecretKey,
            agePublicKey: source.agePublicKey,
            panel: SubscriptionPanel.generic,
            mode: mode,
          ),
        ),
        SubscriptionUpdateResult.success,
      );
      expect(
        (await database.connectionConfigDao.read()).configurationJson,
        configuration.encode(),
      );
      final saved = (await database.subscriptionDao.searchRow(source.id))!;
      expect(saved, source.copyWith(mode: mode.name));
      expect(pings, isEmpty);
    }

    await save(SubscriptionMode.providerManaged);
    var availability = await service.modeAvailability(source.id);
    expect(availability.count, 1);
    expect(availability.hasActiveCache, isTrue);
    expect(availability.selectedCompatible, isFalse);
    expect(await database.select(database.coreConfig).get(), caches);
    await save(SubscriptionMode.appManaged);
    availability = await service.modeAvailability(source.id);
    expect(availability.count, 1);
    expect(availability.hasActiveCache, isTrue);
    expect(availability.selectedCompatible, isTrue);
    expect(await database.select(database.coreConfig).get(), caches);

    final provider = (await database.coreConfigDao.searchRow(providerId))!;
    await database.coreConfigDao.deleteRow(provider);
    await save(SubscriptionMode.providerManaged);
    availability = await service.modeAvailability(source.id);
    expect(availability.count, 0);
    expect(availability.hasActiveCache, isFalse);
    expect(availability.selectedCompatible, isFalse);
    expect(await database.coreConfigDao.searchRow(ordinaryId), isNotNull);
  });
}

SubscriptionService _service(
  AppDatabase database,
  Future<SubscriptionLoadResult> Function(SubscriptionInput) loadRows, {
  SubscriptionReferenceReader? readReferences,
  List<int>? pings,
  DateTime Function()? now,
}) => SubscriptionService.forTesting(
  database: database,
  loadRows: loadRows,
  schedulePing: (id) {
    pings?.add(id);
  },
  readReferences: readReferences ?? () => const SubscriptionNodeReferences(),
  now: now,
);

Future<SubscriptionData> _source(AppDatabase database) async {
  final id = await database.subscriptionDao.insertRow(
    SubscriptionCompanion.insert(
      name: 'Source',
      url: 'https://example.com/sub',
      ageSecretKey: const Value('old-secret'),
      agePublicKey: const Value('old-public'),
      timestamp: DateTime.utc(2024),
    ),
  );
  return (await database.subscriptionDao.searchRow(id))!;
}

CoreConfigCompanion _node(String name, {int subId = 0}) =>
    outboundCompanion({'protocol': 'socks', 'tag': name})
        .copyWith(subId: Value(subId));

CoreConfigCompanion _provider(String name, {int subId = 0}) =>
    CoreConfigCompanion.insert(
      name: name,
      type: CoreConfigType.Remnawave.name,
      tags: 'socks',
      data: Value(
        base64Encode(
          utf8.encode(
            jsonEncode({
              'remarks': name,
              'dns': {
                'servers': ['1.1.1.1'],
              },
              'outbounds': [
                {
                  'tag': 'proxy',
                  'protocol': 'socks',
                  'settings': {
                    'servers': [
                      {'address': 'example.com', 'port': 1080},
                    ],
                  },
                },
              ],
              'routing': {
                'rules': [
                  {
                    'domain': ['domain:example.com'],
                    'outboundTag': 'proxy',
                  },
                ],
              },
            }),
          ),
        ),
      ),
      delay: PingDelayConstants.unknown,
      subId: subId,
    );
