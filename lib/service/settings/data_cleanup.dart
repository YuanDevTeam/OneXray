import 'dart:io';

import 'package:onexray/core/errors/failure.dart';

import 'package:flutter/foundation.dart';
import 'package:onexray/core/constants/preferences.dart';
import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/pigeon/constants.dart';
import 'package:onexray/core/tools/logger.dart';
import 'package:onexray/service/launch/app_startup.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/connect/runtime.dart';
import 'package:onexray/service/connect/settings.dart';
import 'package:onexray/service/advanced/xray/geodata/service.dart';
import 'package:onexray/service/advanced/local_api/service.dart';
import 'package:onexray/service/advanced/xray/data_update/service.dart';
import 'package:onexray/service/servers/import.dart';
import 'package:onexray/service/servers/manual_groups.dart';
import 'package:onexray/service/servers/subscription/service.dart';
import 'package:onexray/service/shared/ping/service.dart';
import 'package:onexray/service/shared/event_bus/service.dart';
import 'package:onexray/service/settings/backup/service.dart';
import 'package:onexray/service/advanced/tunnel/android/automation/service.dart';
import 'package:path_provider/path_provider.dart';

final class AppDataCleanupService {
  static final AppDataCleanupService _singleton = AppDataCleanupService._(
    ConnectionCoordinator.instance,
    GeoDataService(),
    SubscriptionService(),
    PingService(),
    null,
    BackupService(),
    AndroidAutomationService(),
  );

  factory AppDataCleanupService() => _singleton;

  static const _walCheckpointMaxAttempts = 3;
  static const _defaultWalCheckpointRetryDelay = Duration(milliseconds: 50);

  AppDataCleanupService._(
    this._coordinator,
    this._geodata,
    this._subscriptions,
    this._ping,
    this._clearOverride,
    this._backup,
    this._automation, {
    String? runtimeDirectory,
    Future<void> Function()? unregisterStartup,
    Future<void> Function()? clearCache,
    Duration walCheckpointRetryDelay = _defaultWalCheckpointRetryDelay,
  }) : _runtimeDirectoryOverride = runtimeDirectory,
       _unregisterStartupOverride = unregisterStartup,
       _clearCacheOverride = clearCache,
       _walCheckpointRetryDelay = walCheckpointRetryDelay;

  @visibleForTesting
  factory AppDataCleanupService.forTesting({
    required ConnectionCoordinator coordinator,
    required GeoDataService geodata,
    required SubscriptionService subscriptions,
    required PingService ping,
    Future<void> Function()? clear,
    BackupService? backup,
    AndroidAutomationService? automation,
    String? runtimeDirectory,
    Future<void> Function()? unregisterStartup,
    Future<void> Function()? clearCache,
    Duration walCheckpointRetryDelay = _defaultWalCheckpointRetryDelay,
  }) => AppDataCleanupService._(
    coordinator,
    geodata,
    subscriptions,
    ping,
    clear,
    backup,
    automation ?? AndroidAutomationService(),
    runtimeDirectory: runtimeDirectory,
    unregisterStartup: unregisterStartup,
    clearCache: clearCache,
    walCheckpointRetryDelay: walCheckpointRetryDelay,
  );

  final ConnectionCoordinator _coordinator;
  final GeoDataService _geodata;
  final SubscriptionService _subscriptions;
  final PingService _ping;
  final Future<void> Function()? _clearOverride;
  final BackupService? _backup;
  final AndroidAutomationService _automation;
  final String? _runtimeDirectoryOverride;
  final Future<void> Function()? _unregisterStartupOverride;
  final Future<void> Function()? _clearCacheOverride;
  final Duration _walCheckpointRetryDelay;
  bool _clearing = false;
  bool _walCheckpointPending = false;

  /// True when the last database scrub saw a busy or incomplete WAL checkpoint.
  bool get hasPendingWalCheckpoint => _walCheckpointPending;

  /// Retries a previously busy WAL truncation after concurrent readers close.
  Future<bool> retryPendingWalCheckpoint() async {
    if (!_walCheckpointPending) {
      return true;
    }
    final completed = await _truncateWal(_coordinator.db, maxAttempts: 1);
    if (completed) {
      _walCheckpointPending = false;
    }
    return completed;
  }

  /// Removes connection assets while keeping this device's settings and grants.
  /// The caller owns confirmation; no download, startup action or reconnect runs.
  Future<bool> clearConnectionResources() async {
    if (_clearing) {
      return false;
    }
    _clearing = true;
    var blocked = false;
    var deleting = false;
    try {
      await Future.wait([
        _automation.setStartBlocked(true).then((_) => blocked = true),
        _pauseProducers(pauseBackup: true),
      ]);
      await _geodata.withFiles(() async {
        await _coordinator.stopForMaintenance();
        deleting = true;
        final original = await _coordinator.configuration;
        final preview = await _geodata.previewRestore([]);
        await _withClearedRuntime(
          () => _geodata.restoreSources(preview, (writeMetadata) async {
            final db = _coordinator.db;
            await db.connectionConfigDao.commit(
              configurationJson: ConnectionConfiguration(
                connection: ConnectionSettings(),
                policy: original.policy,
              ).encode(),
              writeAssets: () async {
                await writeMetadata();
                await db.coreConfigDao.clear();
                await db.manualServerGroupDao.clear();
                await db.subscriptionDao.clear();
                await db.routingProfileDao.clear();
              },
            );
          }),
        );
        await _scrubDeletedPages(_coordinator.db);
        _coordinator.clearTrafficView();
        AppEventBus.instance.clearPingFailures();
      });
      return true;
    } catch (error, stack) {
      ygLogger('clear connection resources error: $error\n$stack');
      throw AppFailure(
        failureCategory(error),
        deleting ? 'cleanup' : 'cleanupBeforeDelete',
        cause: error,
      );
    } finally {
      await _finishDataChange(blocked: blocked, resumeBackup: true);
    }
  }

  /// Keep the stopped runtime files until the entire asset transaction commits.
  /// As with the Geodata journal, post-commit journal removal is best effort.
  Future<T> _withClearedRuntime<T>(Future<T> Function() action) async {
    final directory = Directory(
      _runtimeDirectoryOverride ?? VpnConstants.runDir,
    );
    final type = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      return action();
    }
    if (type != FileSystemEntityType.directory) {
      throw FileSystemException(
        'Runtime directory must be a directory',
        directory.path,
      );
    }
    final journal = await directory.parent.createTemp(
      '.onexray-runtime-clear-',
    );
    final saved = Directory('${journal.path}/run');
    var moved = false;
    var committed = false;
    try {
      await directory.rename(saved.path);
      moved = true;
      await directory.create();
      final result = await action();
      committed = true;
      return result;
    } finally {
      if (!committed && moved) {
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
        await saved.rename(directory.path);
      }
      try {
        await journal.delete(recursive: true);
      } catch (error) {
        ygLogger('remove runtime cleanup journal error: $error');
      }
    }
  }

  Future<bool> clearFromSettings() async {
    if (_clearing) return false;
    _clearing = true;
    var deleting = false;
    var blocked = false;
    try {
      // Pause every producer before awaiting any one of them. In-flight imports
      // may finish their current write, but cannot start another source/probe.
      await Future.wait([
        _automation.setStartBlocked(true).then((_) => blocked = true),
        _pauseProducers(pauseBackup: true),
      ]);
      await _geodata.withFiles(() async {
        await _coordinator.stopForMaintenance();
        deleting = true;
        await _automation.clear();
        await (_clearOverride ?? _clear)();
      });
      return true;
    } catch (e, stackTrace) {
      ygLogger("clear app data error: $e\n$stackTrace");
      throw AppFailure(
        failureCategory(e),
        deleting ? 'cleanup' : 'cleanupBeforeDelete',
        cause: e,
      );
    } finally {
      await _finishDataChange(blocked: blocked, resumeBackup: true);
    }
  }

  /// Same admission/drain boundary as clear, without deleting preferences,
  /// default resources, runtime permissions or startup setup. The backup
  /// transaction may restore VPN settings for the current platform.
  Future<void> runForRestore(Future<void> Function() commit) async {
    if (_clearing) throw StateError('App data is being cleared or restored.');
    _clearing = true;
    var blocked = false;
    try {
      // The caller already owns the backup operation. Waiting for it here
      // would wait for this very restore; clear claims _clearing first instead.
      await Future.wait([
        _automation.setStartBlocked(true).then((_) => blocked = true),
        _pauseProducers(pauseBackup: false),
      ]);
      await _geodata.withFiles(() async {
        await _coordinator.stopForMaintenance();
        await commit();
      });
    } finally {
      await _finishDataChange(blocked: blocked, resumeBackup: false);
    }
  }

  Future<void> _finishDataChange({
    required bool blocked,
    required bool resumeBackup,
  }) async {
    try {
      if (blocked) await _automation.setStartBlocked(false);
    } finally {
      _resumeProducers(resumeBackup: resumeBackup);
      _clearing = false;
    }
  }

  Future<void> _pauseProducers({required bool pauseBackup}) => Future.wait([
    LocalApiService.instance.pauseForDataClear(),
    if (pauseBackup && _backup != null) _backup.pauseForDataClear(),
    DataUpdateService().pauseForDataClear(),
    ServerImportService.pauseForDataClear(),
    ManualServerGroupService.pauseForDataClear(),
    _subscriptions.pauseForDataClear(),
    _ping.pauseForDataClear(),
    _coordinator.pauseForDataClear(),
    _geodata.pauseForDataClear(),
  ]);

  void _resumeProducers({required bool resumeBackup}) {
    LocalApiService.instance.resumeAfterDataClear();
    _geodata.resumeAfterDataClear();
    _coordinator.resumeAfterDataClear();
    _ping.resumeAfterDataClear();
    _subscriptions.resumeAfterDataClear();
    ServerImportService.resumeAfterDataClear();
    ManualServerGroupService.resumeAfterDataClear();
    DataUpdateService().resumeAfterDataClear();
    if (resumeBackup) _backup?.resumeAfterDataClear();
  }

  Future<void> _clear() async {
    await (_unregisterStartupOverride ??
        AppStartupService().unregisterForDataCleanup)();
    await PreferencesKey().clearUserDataPreferences();
    AppEventBus.instance.resetServerSort();
    await LocalApiService.instance.clearAfterDataClear();
    await _clearDatabase();
    await _clearRuntimeFiles();
    _coordinator.clearTrafficView();
    AppEventBus.instance.clearPingFailures();
    await _geodata.resetAfterDataClear();
    await (_clearCacheOverride ?? _clearCache)();
  }

  Future<void> _clearDatabase() async {
    final db = _coordinator.db;
    await db.transaction(() async {
      await db.geoDataDao.clear();
      await db.coreConfigDao.clear();
      await db.manualServerGroupDao.clear();
      await db.subscriptionDao.clear();
      await db.routingProfileDao.clear();
      await db.connectionConfigDao.reset();
    });
    await _scrubDeletedPages(db);
  }

  Future<void> _scrubDeletedPages(AppDatabase db) async {
    try {
      await db.customStatement('VACUUM');
    } catch (error) {
      ygLogger('vacuum cleared database error: $error');
    }
    final completed = await _truncateWal(
      db,
      maxAttempts: _walCheckpointMaxAttempts,
    );
    _walCheckpointPending = !completed;
  }

  Future<bool> _truncateWal(AppDatabase db, {required int maxAttempts}) async {
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        final rows = await db
            .customSelect('PRAGMA wal_checkpoint(TRUNCATE)')
            .get();
        if (rows.isEmpty) {
          return false;
        }
        final row = rows.single;
        final busy = row.read<int>('busy');
        final log = row.read<int>('log');
        final checkpointed = row.read<int>('checkpointed');
        final complete =
            busy == 0 &&
            ((log == -1 && checkpointed == -1) ||
                (log == 0 && checkpointed == 0));
        if (complete) {
          return true;
        }
        ygLogger(
          'checkpoint cleared database incomplete '
          '(busy=$busy, log=$log, checkpointed=$checkpointed)',
        );
      } catch (error) {
        ygLogger('checkpoint cleared database error: $error');
        return false;
      }
      if (attempt + 1 < maxAttempts) {
        await Future<void>.delayed(_walCheckpointRetryDelay);
      }
    }
    return false;
  }

  Future<void> _clearRuntimeFiles() async {
    final directory = Directory(
      _runtimeDirectoryOverride ?? VpnConstants.runDir,
    );
    if (!await directory.exists()) return;
    await for (final entry in directory.list(followLinks: false)) {
      await entry.delete(recursive: true);
    }
  }

  Future<void> _clearCache() async {
    final cacheDir = await getApplicationCacheDirectory();
    if (!await cacheDir.exists()) {
      return;
    }
    await for (final entity in cacheDir.list()) {
      try {
        await entity.delete(recursive: true);
      } catch (e) {
        ygLogger("delete cache failed: ${entity.path}, $e");
      }
    }
  }
}
