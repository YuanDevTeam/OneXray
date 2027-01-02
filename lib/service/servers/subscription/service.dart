import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:onexray/core/errors/failure.dart';
import 'package:flutter/foundation.dart';
import 'package:onexray/core/db/database/constants.dart';
import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/db/database/enum.dart';
import 'package:onexray/core/network/client.dart';
import 'package:onexray/core/network/model.dart';
import 'package:onexray/core/pigeon/model.dart';
import 'package:onexray/core/tools/logger.dart';
import 'package:onexray/service/advanced/xray/data_update/state.dart';
import 'package:onexray/service/connect/runtime.dart';
import 'package:onexray/service/connect/settings.dart';
import 'package:onexray/service/shared/db/config_writer.dart';
import 'package:onexray/service/shared/event_bus/service.dart';
import 'package:onexray/service/shared/in_flight_operations.dart';
import 'package:onexray/service/shared/ping/service.dart';
import 'package:onexray/service/servers/subscription/reader.dart';
import 'package:onexray/service/servers/subscription/model.dart';
import 'package:onexray/service/servers/subscription/user_info.dart';
import 'package:onexray/service/servers/subscription/validator.dart';
import 'package:onexray/service/servers/catalog.dart';
import 'package:uuid/uuid.dart';

final class SubscriptionLoadResult {
  const SubscriptionLoadResult({
    required this.status,
    this.rows = const [],
    this.error,
    this.userInfo,
    this.profileUpdateIntervalHours,
    this.mode = SubscriptionMode.appManaged,
    this.convertedToOrdinary = false,
    this.geoDataWarning,
  });

  final SubscriptionUpdateResult status;
  final List<CoreConfigCompanion> rows;
  final Object? error;
  final SubscriptionUserInfo? userInfo;
  final int? profileUpdateIntervalHours;
  final SubscriptionMode mode;
  final bool convertedToOrdinary;
  final FormatException? geoDataWarning;

  int get count => rows
      .where(
        (row) =>
            row.type.present &&
            row.type.value ==
                (mode == SubscriptionMode.appManaged
                    ? CoreConfigType.outbound.name
                    : CoreConfigType.Remnawave.name),
      )
      .length;

  bool get hasUsableRows =>
      status == SubscriptionUpdateResult.success &&
      count > 0 &&
      rows.every(
        (row) =>
            row.type.present &&
            (row.type.value == CoreConfigType.outbound.name ||
                row.type.value == CoreConfigType.Remnawave.name),
      );
}

typedef SubscriptionReferenceReader =
    FutureOr<SubscriptionNodeReferences> Function();

final class _SupersededSubscriptionUpdate implements Exception {
  const _SupersededSubscriptionUpdate();
}

enum _HwidPromptDecision { allow, deny, unavailable }

final class _PendingSubscriptionRefresh {
  _PendingSubscriptionRefresh(this.confirmOrdinary, this.confirmHwid);

  SubscriptionFormatConfirmation? confirmOrdinary;
  SubscriptionHwidConfirmation? confirmHwid;
  late final Future<SubscriptionRefreshResult> result;

  Future<bool> confirm(String name) {
    final confirmation = confirmOrdinary;
    if (confirmation == null) {
      throw const RemnawaveResponseFormatException();
    }
    return confirmation(name);
  }

  Future<_HwidPromptDecision> confirmEnableHwid(String name) async {
    final confirmation = confirmHwid;
    if (confirmation == null) return _HwidPromptDecision.unavailable;
    return await confirmation(name)
        ? _HwidPromptDecision.allow
        : _HwidPromptDecision.deny;
  }
}

class SubscriptionService {
  static final SubscriptionService _singleton = SubscriptionService._internal();

  factory SubscriptionService() => _singleton;

  static const _autoUpdateScheduleTolerance = Duration(minutes: 1);

  SubscriptionService._internal()
    : _databaseOverride = null,
      _loadRowsOverride = null,
      _configurationReaderOverride = null,
      _client = NetClient(),
      _pingOverride = null,
      _now = DateTime.now {
    referenceReader = _noRunningReferences;
  }

  @visibleForTesting
  SubscriptionService.forTesting({
    required AppDatabase database,
    Future<SubscriptionLoadResult> Function(SubscriptionInput)? loadRows,
    NetClient? client,
    SubscriptionConfigurationReader? configurationReader,
    required void Function(int) schedulePing,
    SubscriptionReferenceReader? readReferences,
    DateTime Function()? now,
  }) : _databaseOverride = database,
       _loadRowsOverride = loadRows,
       _configurationReaderOverride = configurationReader,
       _client = client ?? NetClient(),
       _pingOverride = schedulePing,
       _now = now ?? DateTime.now {
    referenceReader = readReferences ?? _noRunningReferences;
  }

  final AppDatabase? _databaseOverride;
  final NetClient _client;
  final Future<SubscriptionLoadResult> Function(SubscriptionInput)?
  _loadRowsOverride;
  final SubscriptionConfigurationReader? _configurationReaderOverride;
  final void Function(int)? _pingOverride;
  final DateTime Function() _now;
  final _generations = <int, int>{};
  final _refreshes = <int, _PendingSubscriptionRefresh>{};
  Future<Map<SubscriptionData, SubscriptionRefreshResult>>? _refreshAll;
  SubscriptionFormatConfirmation? _refreshAllConfirmation;
  SubscriptionHwidConfirmation? _refreshAllHwidConfirmation;
  var _nextGeneration = 0;
  final _downloads = InFlightOperations();

  Future<void> pauseForDataClear() => _downloads.pause();

  void resumeAfterDataClear() => _downloads.resume();

  /// Reads live running node and source IDs from the connection coordinator so
  /// refreshes can report whether the active VPN session uses updated nodes.
  late SubscriptionReferenceReader referenceReader;

  AppDatabase get _database => _databaseOverride ?? AppDatabase();

  /// An app-generated identity for one subscription, never a hardware ID.
  static String createHwid() => const Uuid().v4();

  static SubscriptionNodeReferences _noRunningReferences() =>
      const SubscriptionNodeReferences();

  void _schedulePing(int subId) {
    final schedule = _pingOverride;
    if (_downloads.isPaused) return;
    if (schedule != null) {
      schedule(subId);
    } else {
      PingService().schedulePingSubscription(subId);
    }
  }

  int _beginUpdate(int subId) {
    final generation = ++_nextGeneration;
    _generations[subId] = generation;
    return generation;
  }

  void _ensureCurrent(int subId, int generation) {
    if (_generations[subId] != generation) {
      throw const _SupersededSubscriptionUpdate();
    }
  }

  void _finishUpdate(int subId, int generation) {
    if (_generations[subId] == generation) {
      _generations.remove(subId);
    }
  }

  Future<SubscriptionInsertResult> insertSubscription(
    SubscriptionInput input, {
    SubscriptionFormatConfirmation? confirmOrdinary,
    SubscriptionHwidConfirmation? confirmHwid,
  }) => _downloads.track(
    () => _insertAndProbeSubscription(
      input,
      confirmOrdinary: confirmOrdinary,
      confirmHwid: confirmHwid,
    ),
  );

  Future<SubscriptionInsertResult> _insertAndProbeSubscription(
    SubscriptionInput input, {
    SubscriptionFormatConfirmation? confirmOrdinary,
    SubscriptionHwidConfirmation? confirmHwid,
  }) async {
    final result = await _insertSubscription(
      input,
      confirmOrdinary: confirmOrdinary,
      confirmHwid: confirmHwid,
    );

    if (result.success &&
        (await _database.subscriptionDao.searchRow(result.subId))?.mode ==
            SubscriptionMode.appManaged.name) {
      _schedulePing(result.subId);
    }

    return result;
  }

  Future<SubscriptionInsertResult> _insertSubscription(
    SubscriptionInput input, {
    SubscriptionFormatConfirmation? confirmOrdinary,
    SubscriptionHwidConfirmation? confirmHwid,
  }) async {
    final problem = SubscriptionValidator.validate(input);
    if (problem != null) return SubscriptionInsertResult(status: problem);
    String? enabledHwid;
    try {
      if (await _database.subscriptionDao.urlExists(input.url)) {
        return const SubscriptionInsertResult(
          status: SubscriptionUpdateResult.duplicateUrl,
        );
      }
      var currentInput = input;
      if (currentInput.hwidEnabled && currentInput.hwid == null) {
        currentInput = currentInput.withHwid(createHwid());
      }
      if (currentInput.hwidEnabled) {
        enabledHwid = currentInput.hwid;
      }
      var result = await _loadAndSave(
        currentInput,
        confirmOrdinary: confirmOrdinary,
        save: (loaded) => _saveNew(currentInput, loaded),
        committed: (result) => result.success,
      );
      if (!currentInput.hwidEnabled &&
          result.status == SubscriptionUpdateResult.hwidRequired &&
          confirmHwid != null) {
        final allowed = await confirmHwid(currentInput.name);
        if (!allowed) {
          return const SubscriptionInsertResult(
            status: SubscriptionUpdateResult.hwidRequired,
            error: AppFailure(FailureCategory.conflict, 'cancelled'),
          );
        }
        currentInput = currentInput.withHwidEnabled(
          true,
          hwid: currentInput.hwid ?? createHwid(),
        );
        enabledHwid = currentInput.hwid;
        result = await _loadAndSave(
          currentInput,
          confirmOrdinary: confirmOrdinary,
          save: (loaded) => _saveNew(currentInput, loaded),
          committed: (result) => result.success,
        );
      }
      return enabledHwid != null ? result.withEnabledHwid(enabledHwid) : result;
    } catch (error, stackTrace) {
      ygLogger(
        'insert subscription failed (${error.runtimeType})\n$stackTrace',
      );
      return SubscriptionInsertResult(
        status: SubscriptionUpdateResult.writeFailed,
        error: error,
        enabledHwid: enabledHwid,
      );
    }
  }

  Future<SubscriptionInsertResult> _saveNew(
    SubscriptionInput input,
    SubscriptionLoadResult loaded,
  ) async {
    if (!loaded.hasUsableRows ||
        (!loaded.convertedToOrdinary &&
            input.mode != null &&
            input.mode != loaded.mode)) {
      return SubscriptionInsertResult(
        error: loaded.error,
        status: loaded.status == SubscriptionUpdateResult.success
            ? SubscriptionUpdateResult.invalidContent
            : loaded.status,
      );
    }
    final db = _database;
    return db.transaction(() async {
      // A concurrent import may have completed while this source downloaded.
      if (await db.subscriptionDao.urlExists(input.url)) {
        return const SubscriptionInsertResult(
          status: SubscriptionUpdateResult.duplicateUrl,
        );
      }
      final row = SubscriptionCompanion.insert(
        name: input.name,
        url: input.url,
        userAgent: Value(input.normalizedUserAgent),
        panel: Value(
          loaded.convertedToOrdinary
              ? SubscriptionPanel.generic.name
              : input.panel.name,
        ),
        mode: Value(loaded.mode.name),
        ageSecretKey: Value(input.normalizedAgeSecretKey),
        agePublicKey: Value(input.normalizedAgePublicKey),
        hwidEnabled: Value(input.hwidEnabled),
        hwid: Value(input.hwid),
        timestamp: DateTime.now(),
        profileUpdateIntervalHours: Value(loaded.profileUpdateIntervalHours),
        uploadBytes: Value(loaded.userInfo?.uploadBytes),
        downloadBytes: Value(loaded.userInfo?.downloadBytes),
        totalBytes: Value(loaded.userInfo?.totalBytes),
        expireTimestamp: Value(loaded.userInfo?.expireTimestamp),
        userInfoUpdatedAt: Value(loaded.userInfo?.updatedAt),
      );
      final nextSubId = await db.subscriptionDao.insertRow(row);
      if (nextSubId <= DBConstants.defaultId) {
        throw StateError('insert subscription failed');
      }
      await ConfigWriter.writeRowsBatchInTransaction(
        db,
        loaded.rows,
        nextSubId,
      );
      return SubscriptionInsertResult(
        status: SubscriptionUpdateResult.success,
        subId: nextSubId,
        count: loaded.count,
        geoDataWarning: loaded.geoDataWarning,
      );
    });
  }

  /// Editing a source changes future downloads, not its current node assets.
  Future<SubscriptionUpdateResult> saveSubscriptionInput(
    int id,
    SubscriptionInput input,
  ) async {
    final problem = SubscriptionValidator.validate(input);
    if (problem != null) return problem;
    _refreshes.remove(id);
    final generation = _beginUpdate(id);
    try {
      return await _database.transaction(() async {
        final row = await _database.subscriptionDao.searchRow(id);
        _ensureCurrent(id, generation);
        if (row == null) return SubscriptionUpdateResult.notFound;
        if (await _database.subscriptionDao.urlExists(
          input.url,
          excludingId: id,
        )) {
          return SubscriptionUpdateResult.duplicateUrl;
        }
        // Once generated, the identity belongs to this subscription, not its URL.
        final hwid =
            row.hwid ?? input.hwid ?? (input.hwidEnabled ? createHwid() : null);
        var next = row.copyWith(
          name: input.name,
          url: input.url,
          userAgent: Value(input.normalizedUserAgent),
          panel: input.panel.name,
          mode: input.mode?.name ?? row.mode,
          ageSecretKey: Value(input.normalizedAgeSecretKey),
          agePublicKey: Value(input.normalizedAgePublicKey),
          hwidEnabled: input.hwidEnabled,
          hwid: Value(hwid),
        );
        if (!_sameRequestSource(next, row)) {
          next = _clearProviderMetadata(next);
        }
        final updated = await _database.subscriptionDao.updateRow(next);
        _ensureCurrent(id, generation);
        return updated
            ? SubscriptionUpdateResult.success
            : SubscriptionUpdateResult.writeFailed;
      });
    } on _SupersededSubscriptionUpdate {
      throw const AppFailure(
        FailureCategory.conflict,
        'changed',
        cause: 'The subscription changed during this operation. Reopen it and try again.',
      );
    } finally {
      _finishUpdate(id, generation);
    }
  }

  Future<SubscriptionModeAvailability> modeAvailability(int id) async {
    final source = await _database.subscriptionDao.searchRow(id);
    if (source == null) {
      throw const FormatException('Subscription no longer exists');
    }
    final rows = (await _database.coreConfigDao.allActiveServerRows())
        .where((row) => row.subId == id && ServerDisplay.fromRow(row).readable)
        .toList();
    final value = jsonDecode(
      (await _database.connectionConfigDao.read()).configurationJson,
    ) as Map<String, dynamic>;
    final settings = ConnectionSettings.fromJson(
      value['connection'] as Map<String, dynamic>? ?? {},
    );
    var selectedCompatible = true;
    if (settings.selection.kind == SelectionKind.server) {
      final selected = await _database.coreConfigDao.searchRow(
        settings.selection.id!,
      );
      if (selected == null) {
        selectedCompatible = false;
      } else if (selected.subId == id) {
        selectedCompatible = rows.any((row) => row.id == selected.id);
      }
    } else if (settings.selection.kind == SelectionKind.source &&
        settings.selection.id == id) {
      selectedCompatible = rows.isNotEmpty;
    }
    return SubscriptionModeAvailability(
      count: rows.length,
      selectedCompatible: selectedCompatible,
    );
  }

  /// The connection layer must confirm deletion and resolve affected running or
  /// persisted references before approving this destructive operation.
  Future<int> deleteSubscription(
    int id, {
    required Future<bool> Function(SubscriptionData) prepareDeletion,
  }) async {
    final db = _database;
    final source = await db.subscriptionDao.searchRow(id);
    if (source == null || !await prepareDeletion(source)) {
      return 0;
    }
    _refreshes.remove(id);
    final generation = _beginUpdate(id);
    try {
      return await db.transaction(() async {
        _ensureCurrent(id, generation);
        final current = await db.subscriptionDao.searchRow(id);
        if (current != source) {
          throw const _SupersededSubscriptionUpdate();
        }
        final deleted = await db.subscriptionDao.deleteRow(id);
        _ensureCurrent(id, generation);
        return deleted;
      });
    } on _SupersededSubscriptionUpdate {
      return 0;
    } finally {
      _finishUpdate(id, generation);
    }
  }

  /// Explicit refresh, independent of the automatic-update interval. Keep the
  /// whole batch visible to loading/clear-data without waiting for probes.
  Future<Map<SubscriptionData, SubscriptionRefreshResult>> refreshAll({
    SubscriptionFormatConfirmation? confirmOrdinary,
    SubscriptionHwidConfirmation? confirmHwid,
  }) {
    if (confirmOrdinary != null) {
      _refreshAllConfirmation = confirmOrdinary;
      if (_refreshAll != null) {
        for (final pending in _refreshes.values) {
          pending.confirmOrdinary = confirmOrdinary;
        }
      }
    }
    if (confirmHwid != null) {
      _refreshAllHwidConfirmation = confirmHwid;
      if (_refreshAll != null) {
        for (final pending in _refreshes.values) {
          pending.confirmHwid = confirmHwid;
        }
      }
    }
    return _refreshAll ??= _downloads
        .track(
          () => AppEventBus.instance.trackDownload(() async {
            final results = <SubscriptionData, SubscriptionRefreshResult>{};
            for (final source in await _database.subscriptionDao.allRows) {
              if (_downloads.isPaused) {
                throw const AppFailure(FailureCategory.conflict, 'cancelled');
              }
              results[source] = await refreshSubscriptionResult(
                source,
                confirmOrdinary: _refreshAllConfirmation,
                confirmHwid: _refreshAllHwidConfirmation,
              );
            }
            if (_downloads.isPaused) {
              throw const AppFailure(FailureCategory.conflict, 'cancelled');
            }
            return results;
          }),
        )
        .whenComplete(() {
          _refreshAll = null;
          _refreshAllConfirmation = null;
          _refreshAllHwidConfirmation = null;
        });
  }

  /// Prefer this result for reporting: an obsolete request is not a zero-node
  /// success, and unavailable parse statistics remain null.
  Future<SubscriptionRefreshResult> refreshSubscriptionResult(
    SubscriptionData subscription, {
    SubscriptionFormatConfirmation? confirmOrdinary,
    SubscriptionHwidConfirmation? confirmHwid,
  }) => _downloads.track(
    () => _refreshSubscriptionResult(
      subscription,
      confirmOrdinary: confirmOrdinary,
      confirmHwid: confirmHwid,
    ),
  );

  Future<SubscriptionRefreshResult> _refreshSubscriptionResult(
    SubscriptionData subscription, {
    SubscriptionFormatConfirmation? confirmOrdinary,
    SubscriptionHwidConfirmation? confirmHwid,
    DateTime? updatedAt,
  }) {
    final pending = _refreshes[subscription.id];
    if (pending != null) {
      if (confirmOrdinary != null) pending.confirmOrdinary = confirmOrdinary;
      if (confirmHwid != null) pending.confirmHwid = confirmHwid;
      return pending.result;
    }
    if (_generations.containsKey(subscription.id)) {
      // A background refresh must not cancel an in-flight user edit/deletion.
      return Future.value(
        const SubscriptionRefreshResult(
          status: SubscriptionUpdateResult.writeFailed,
          superseded: true,
        ),
      );
    }
    final generation = _beginUpdate(subscription.id);
    final refresh = _PendingSubscriptionRefresh(confirmOrdinary, confirmHwid);
    refresh.result =
        _refreshSubscription(
          subscription.id,
          generation,
          confirmOrdinary: refresh.confirm,
          confirmHwid: refresh.confirmEnableHwid,
          updatedAt: updatedAt,
        ).whenComplete(() {
          if (identical(_refreshes[subscription.id], refresh)) {
            _refreshes.remove(subscription.id);
          }
          _finishUpdate(subscription.id, generation);
        });
    _refreshes[subscription.id] = refresh;
    return refresh.result;
  }

  Future<SubscriptionRefreshResult> _refreshSubscription(
    int id,
    int generation, {
    required SubscriptionFormatConfirmation confirmOrdinary,
    required Future<_HwidPromptDecision> Function(String name) confirmHwid,
    DateTime? updatedAt,
  }) async {
    try {
      final initial = await _database.subscriptionDao.searchRow(id);
      _ensureCurrent(id, generation);
      if (initial == null) {
        return const SubscriptionRefreshResult(
          status: SubscriptionUpdateResult.notFound,
        );
      }
      var subscription = initial;
      var schedulePing = false;
      final baseInput = SubscriptionInput(
        name: subscription.name,
        url: subscription.url,
        userAgent: subscription.userAgent,
        ageSecretKey: subscription.ageSecretKey,
        agePublicKey: subscription.agePublicKey,
        hwidEnabled: subscription.hwidEnabled,
        hwid: subscription.hwid,
        panel:
            SubscriptionPanel.fromString(subscription.panel) ??
            (throw const FormatException('Unsupported subscription panel')),
        mode:
            SubscriptionMode.fromString(subscription.mode) ??
            (throw const FormatException('Unsupported subscription mode')),
      );
      Future<SubscriptionRefreshResult> attempt(
        SubscriptionInput attemptInput,
      ) => _loadAndSave(
        attemptInput,
        confirmOrdinary: confirmOrdinary,
        save: (loaded) async {
          _ensureCurrent(id, generation);
          if (!loaded.hasUsableRows ||
              (!loaded.convertedToOrdinary &&
                  loaded.mode.name != subscription.mode)) {
            return SubscriptionRefreshResult(
              error: loaded.error,
              status: loaded.status == SubscriptionUpdateResult.success
                  ? SubscriptionUpdateResult.invalidContent
                  : loaded.status,
            );
          }
          final result = await _replaceSubscription(
            subscription,
            loaded,
            generation,
            updatedAt: updatedAt,
          );
          schedulePing =
              result.success && loaded.mode == SubscriptionMode.appManaged;
          return result;
        },
        committed: (result) => result.success,
      );
      var result = await attempt(baseInput);
      if (!baseInput.hwidEnabled &&
          result.status == SubscriptionUpdateResult.hwidRequired) {
        _ensureCurrent(id, generation);
        final decision = await confirmHwid(subscription.name);
        _ensureCurrent(id, generation);
        switch (decision) {
          case _HwidPromptDecision.allow:
            final nextHwid = subscription.hwid ?? createHwid();
            subscription = await _persistEnabledHwid(
              subscription,
              nextHwid,
              generation,
            );
            result = await attempt(
              baseInput.withHwidEnabled(true, hwid: nextHwid),
            );
          case _HwidPromptDecision.deny:
            return const SubscriptionRefreshResult(
              status: SubscriptionUpdateResult.hwidRequired,
              error: AppFailure(FailureCategory.conflict, 'cancelled'),
            );
          case _HwidPromptDecision.unavailable:
            break;
        }
      }
      if (schedulePing) _schedulePing(id);
      return result;
    } on _SupersededSubscriptionUpdate {
      return const SubscriptionRefreshResult(
        status: SubscriptionUpdateResult.writeFailed,
        superseded: true,
      );
    } catch (error, stackTrace) {
      ygLogger(
        'refresh subscription failed (${error.runtimeType})\n$stackTrace',
      );
      return SubscriptionRefreshResult(
        status: SubscriptionUpdateResult.writeFailed,
        error: error,
      );
    }
  }

  Future<SubscriptionData> _persistEnabledHwid(
    SubscriptionData expected,
    String hwid,
    int generation,
  ) async {
    final db = _database;
    _ensureCurrent(expected.id, generation);
    return db.transaction(() async {
      _ensureCurrent(expected.id, generation);
      final current = await db.subscriptionDao.searchRow(expected.id);
      if (current == null || !_sameSource(current, expected)) {
        throw const _SupersededSubscriptionUpdate();
      }
      final updated = _clearProviderMetadata(
        current.copyWith(hwidEnabled: true, hwid: Value(hwid)),
      );
      if (!await db.subscriptionDao.updateRow(updated)) {
        throw StateError('update subscription failed');
      }
      _ensureCurrent(expected.id, generation);
      return updated;
    });
  }

  static SubscriptionData _clearProviderMetadata(SubscriptionData row) =>
      row.copyWith(
        profileUpdateIntervalHours: const Value(null),
        uploadBytes: const Value(null),
        downloadBytes: const Value(null),
        totalBytes: const Value(null),
        expireTimestamp: const Value(null),
        userInfoUpdatedAt: const Value(null),
      );

  Future<SubscriptionRefreshResult> _replaceSubscription(
    SubscriptionData expected,
    SubscriptionLoadResult loaded,
    int generation, {
    DateTime? updatedAt,
  }) async {
    final db = _database;
    _ensureCurrent(expected.id, generation);
    var references = const SubscriptionNodeReferences();
    try {
      references = await referenceReader();
    } catch (error) {
      ygLogger('Unable to read running VPN references during refresh: $error');
    }
    return db.transaction(() async {
      _ensureCurrent(expected.id, generation);
      final current = await db.subscriptionDao.searchRow(expected.id);
      if (current == null) {
        return const SubscriptionRefreshResult(
          status: SubscriptionUpdateResult.notFound,
        );
      }
      if (!_sameSource(current, expected)) {
        throw const _SupersededSubscriptionUpdate();
      }
      final deletedIds = await db.subscriptionDao.configIds(current.id);
      _ensureCurrent(expected.id, generation);
      await db.subscriptionDao.deleteConfigs(current.id);
      await ConfigWriter.writeRowsBatchInTransaction(
        db,
        loaded.rows,
        current.id,
      );
      await _clearDeletedReferencesInTransaction(
        db,
        sourceId: current.id,
        mode: loaded.mode,
        deletedIds: deletedIds,
      );
      final updated = current.copyWith(
        panel: loaded.convertedToOrdinary
            ? SubscriptionPanel.generic.name
            : current.panel,
        mode: loaded.mode.name,
        timestamp: updatedAt ?? _now(),
        profileUpdateIntervalHours: Value(loaded.profileUpdateIntervalHours),
        uploadBytes: Value(loaded.userInfo?.uploadBytes),
        downloadBytes: Value(loaded.userInfo?.downloadBytes),
        totalBytes: Value(loaded.userInfo?.totalBytes),
        expireTimestamp: Value(loaded.userInfo?.expireTimestamp),
        userInfoUpdatedAt: Value(loaded.userInfo?.updatedAt),
      );
      _ensureCurrent(expected.id, generation);
      if (!await db.subscriptionDao.updateRow(updated)) {
        throw StateError('update subscription failed');
      }
      _ensureCurrent(expected.id, generation);
      return SubscriptionRefreshResult(
        status: SubscriptionUpdateResult.success,
        count: loaded.count,
        geoDataWarning: loaded.geoDataWarning,
        affectedRunningVpn: references.affectsRunning(
          sourceId: current.id,
          deletedIds: deletedIds,
        ),
      );
    });
  }

  static Future<void> _clearDeletedReferencesInTransaction(
    AppDatabase db, {
    required int sourceId,
    required SubscriptionMode mode,
    required Set<int> deletedIds,
  }) async {
    if (deletedIds.isEmpty) return;
    final row = await db.connectionConfigDao.read();
    final raw = jsonDecode(row.configurationJson);
    if (raw is! Map<String, dynamic>) return;
    final current = ConnectionConfiguration.fromJson(raw);
    final connection = current.connection;
    var changed = false;

    var nextSelection = connection.selection;
    if (nextSelection.kind == SelectionKind.server &&
        deletedIds.contains(nextSelection.id)) {
      nextSelection = ServerSelection.source(sourceId);
      changed = true;
    }

    var nextRemembered = connection.rememberedOrdinarySelection;
    if (nextRemembered?.kind == SelectionKind.server &&
        deletedIds.contains(nextRemembered!.id)) {
      nextRemembered = mode == SubscriptionMode.appManaged
          ? ServerSelection.source(sourceId)
          : null;
      changed = true;
    }

    var nextFinalExitId = connection.configuredFinalExitId;
    if (nextFinalExitId != null && deletedIds.contains(nextFinalExitId)) {
      nextFinalExitId = null;
      changed = true;
    }

    if (!changed) return;
    final next = ConnectionConfiguration(
      policy: current.policy,
      connection: ConnectionSettings.fromJson({
        ...connection.toJson(),
        'selection': nextSelection.toJson(),
        'rememberedOrdinarySelection': nextRemembered?.toJson(),
        'finalExitId': nextFinalExitId,
      }),
    );
    await db.connectionConfigDao.commit(configurationJson: next.encode());
  }

  static bool _sameSource(
    SubscriptionData current,
    SubscriptionData expected,
  ) =>
      _sameRequestSource(current, expected) &&
      current.panel == expected.panel &&
      current.mode == expected.mode;

  static bool _sameRequestSource(
    SubscriptionData current,
    SubscriptionData expected,
  ) =>
      current.url == expected.url &&
      current.userAgent == expected.userAgent &&
      current.ageSecretKey == expected.ageSecretKey &&
      current.agePublicKey == expected.agePublicKey &&
      current.hwidEnabled == expected.hwidEnabled &&
      current.hwid == expected.hwid;

  Future<T> _loadAndSave<T>(
    SubscriptionInput input, {
    SubscriptionFormatConfirmation? confirmOrdinary,
    required Future<T> Function(SubscriptionLoadResult) save,
    required bool Function(T) committed,
  }) => AppEventBus.instance.trackDownload(
    () => _readSubscription(
      input,
      confirmOrdinary: confirmOrdinary,
      save: save,
      committed: committed,
    ),
  );

  Future<T> _readSubscription<T>(
    SubscriptionInput input, {
    SubscriptionFormatConfirmation? confirmOrdinary,
    required Future<T> Function(SubscriptionLoadResult) save,
    required bool Function(T) committed,
  }) async {
    Future<T> fail(SubscriptionUpdateResult status, {Object? error}) =>
        save(SubscriptionLoadResult(status: status, error: error));

    if (input.hasIncompleteAgeKeyPair) {
      return fail(SubscriptionUpdateResult.invalidAgeSecretKey);
    }
    final loadRows = _loadRowsOverride;
    if (loadRows != null) {
      return save(await loadRows(input));
    }
    final ageContext = input.normalizedAgeContext;

    final Response<String> response;
    try {
      response = await _client.getTextResponse(
        input.url,
        httpsOnly: true,
        requestHeaders: DownloadRequestHeaders(
          userAgent: input.normalizedUserAgent,
          agePublicKey: ageContext?.publicKey,
          hwid: input.hwidEnabled ? input.hwid : null,
        ),
      );
    } catch (error) {
      if (error is DioException) {
        final denied = _hwidErrorStatus(
          error.response?.headers,
          allowLimitHeaderAsRejection: true,
        );
        if (denied != null) return fail(denied);
      }
      return fail(SubscriptionUpdateResult.downloadFailed, error: error);
    }
    final denied = _hwidErrorStatus(
      response.headers,
      allowLimitHeaderAsRejection: false,
    );
    if (denied != null) return fail(denied);
    // Panels such as 3x-ui send X-Hwid-Limit: true on HTTP 200 responses for
    // authorized devices whenever all slots are occupied; only treat a bare
    // x-hwid-limit header as rejection on HTTP 200 when no usable config exists.
    final hwidLimitHint = _headerEnabled(response.headers, 'x-hwid-limit');
    final body = response.data ?? '';
    if (hwidLimitHint && body.trim().isEmpty) {
      return fail(SubscriptionUpdateResult.hwidRejected);
    }
    final userInfo = SubscriptionUserInfo.parse(
      response.headers['subscription-userinfo']?.join(';'),
      updatedAt: DateTime.now(),
    );
    var saving = false;
    try {
      final reader =
          _configurationReaderOverride ?? SubscriptionConfigurationReader();
      return await reader.readAndSave(
        body,
        input,
        routingHeaders: response.headers['routing'],
        confirmOrdinary: hwidLimitHint ? null : confirmOrdinary,
        save: (result) {
          saving = true;
          if (result.count == 0 && hwidLimitHint) {
            return save(
              const SubscriptionLoadResult(
                status: SubscriptionUpdateResult.hwidRejected,
              ),
            );
          }
          return save(
            SubscriptionLoadResult(
              status: result.count == 0
                  ? SubscriptionUpdateResult.invalidContent
                  : SubscriptionUpdateResult.success,
              rows: result.rows,
              mode: result.mode,
              convertedToOrdinary: result.convertedToOrdinary,
              userInfo: userInfo,
              profileUpdateIntervalHours: _profileUpdateIntervalHours(
                response.headers,
              ),
              geoDataWarning: result.geoDataWarning,
            ),
          );
        },
        committed: committed,
      );
    } catch (error, stackTrace) {
      if (saving) rethrow;
      if (error is RemnawaveResponseFormatException) {
        return fail(
          hwidLimitHint
              ? SubscriptionUpdateResult.hwidRejected
              : SubscriptionUpdateResult.remnawaveFormatMismatch,
        );
      }
      if (error is LibXrayInvokeException) {
        final ageStatus = _ageErrorStatus(error.message);
        if (ageStatus == SubscriptionUpdateResult.invalidContent &&
            hwidLimitHint) {
          return fail(SubscriptionUpdateResult.hwidRejected);
        }
        return fail(ageStatus, error: error);
      }
      if (error is SubscriptionEmptyContentException) {
        ygLogger(
          'parse subscription failed (${error.runtimeType})\n$stackTrace',
        );
        return fail(
          hwidLimitHint
              ? SubscriptionUpdateResult.hwidRejected
              : SubscriptionUpdateResult.invalidContent,
          error: hwidLimitHint ? null : error,
        );
      }
      if (!failureCancelled(error)) {
        ygLogger(
          'parse subscription failed (${error.runtimeType})\n$stackTrace',
        );
      }
      return fail(SubscriptionUpdateResult.invalidContent, error: error);
    }
  }

  static int? _profileUpdateIntervalHours(Headers headers) {
    final values = headers['profile-update-interval'];
    if (values == null || values.length != 1) return null;
    final raw = values.single.trim();
    if (!RegExp(r'^[0-9]+$').hasMatch(raw)) return null;
    final hours = int.tryParse(raw);
    return hours != null && hours > 0 ? hours : null;
  }

  static bool _headerEnabled(Headers? headers, String name) =>
      headers?[name]?.any((value) => value.trim().toLowerCase() == 'true') ??
      false;

  static SubscriptionUpdateResult? _hwidErrorStatus(
    Headers? headers, {
    required bool allowLimitHeaderAsRejection,
  }) {
    if (_headerEnabled(headers, 'x-hwid-not-supported')) {
      return SubscriptionUpdateResult.hwidRequired;
    }
    if (_headerEnabled(headers, 'x-hwid-max-devices-reached')) {
      return SubscriptionUpdateResult.hwidLimitReached;
    }
    if (_headerEnabled(headers, 'x-hwid-blocked')) {
      return SubscriptionUpdateResult.hwidRejected;
    }
    // Older providers use bare x-hwid-limit on rejection responses without
    // more specific headers, whereas 3x-ui also sends it on HTTP 200 when all
    // slots are occupied by authorized devices.
    if (allowLimitHeaderAsRejection &&
        _headerEnabled(headers, 'x-hwid-limit')) {
      return SubscriptionUpdateResult.hwidRejected;
    }
    return null;
  }

  SubscriptionUpdateResult _ageErrorStatus(String error) {
    return switch (error) {
      LibXrayErrorMessage.invalidAgeSecretKey =>
        SubscriptionUpdateResult.invalidAgeSecretKey,
      LibXrayErrorMessage.missingAgeSecretKey =>
        SubscriptionUpdateResult.missingAgeSecretKey,
      LibXrayErrorMessage.ageDecryptFailed ||
      LibXrayErrorMessage.malformedAgeArmor =>
        SubscriptionUpdateResult.decryptFailed,
      LibXrayErrorMessage.agePlaintextTooLarge =>
        SubscriptionUpdateResult.contentTooLarge,
      LibXrayErrorMessage.agePlaintextUnsupported =>
        SubscriptionUpdateResult.invalidContent,
      _ => SubscriptionUpdateResult.invalidContent,
    };
  }

  Future<void> refreshOutdatedSubscription({
    AutoUpdateState? autoUpdateState,
    bool Function()? isCancelled,
  }) async {
    final updateState = autoUpdateState ?? AutoUpdateState();
    if (autoUpdateState == null) {
      await updateState.readFromPreferences();
    }
    if (!updateState.subscriptionEnabled) {
      return;
    }
    final defaultHours = updateState.subscriptionInterval.value;
    final subs = await _database.subscriptionDao.allRows;
    final checkTime = _now();
    for (final sub in subs) {
      if (_downloads.isPaused || (isCancelled?.call() ?? false)) break;
      final hours = updateState.useServerSubscriptionInterval
          ? sub.profileUpdateIntervalHours ?? defaultHours
          : defaultHours;
      if (checkTime.difference(sub.timestamp) + _autoUpdateScheduleTolerance >=
          Duration(hours: hours)) {
        final startedAt = _now();
        await _downloads.track(
          () => _refreshSubscriptionResult(sub, updatedAt: startedAt),
        );
      }
    }
  }
}
