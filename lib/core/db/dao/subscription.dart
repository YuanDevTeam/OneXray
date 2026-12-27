import 'package:drift/drift.dart';
import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/db/database/enum.dart';
import 'package:onexray/core/db/table/core_config.dart';
import 'package:onexray/core/db/table/subscription.dart';

part 'subscription.g.dart';

@DriftAccessor(tables: [Subscription, CoreConfig])
class SubscriptionDao extends DatabaseAccessor<AppDatabase>
    with _$SubscriptionDaoMixin {
  SubscriptionDao(super.db);

  Future<List<SubscriptionData>> get allRows async => (select(
    subscription,
  )..orderBy([(table) => OrderingTerm.asc(table.id)])).get();

  Stream<List<SubscriptionData>> get allRowsStream => (select(
    subscription,
  )..orderBy([(table) => OrderingTerm.asc(table.id)])).watch();

  Future<SubscriptionData?> searchRow(int id) async {
    return (select(
      subscription,
    )..where((tbl) => tbl.id.equals(id))).getSingleOrNull();
  }

  Future<bool> urlExists(String url, {int? excludingId}) async {
    final query = select(subscription)..where((tbl) => tbl.url.equals(url));
    if (excludingId != null) {
      query.where((tbl) => tbl.id.equals(excludingId).not());
    }
    final res = await query.getSingleOrNull();
    return res != null;
  }

  Future<bool> updateRow(SubscriptionData entry) async {
    final result = await update(subscription).replace(entry);
    return result;
  }

  Future<int> insertRow(SubscriptionCompanion entry) async {
    final result = await into(subscription).insert(entry);
    return result;
  }

  /// Explicit user deletion, after the connection layer resolves live references.
  /// Refreshes must use [deleteConfigs] instead; no orphan nodes are kept here.
  Future<int> deleteRow(int id) => attachedDatabase.transaction(() async {
    if (id <= 0) {
      return 0;
    }
    final result = await (delete(
      subscription,
    )..where((table) => table.id.equals(id))).go();
    if (result > 0) {
      await (delete(coreConfig)
            ..where((table) => table.subId.equals(id))
            ..where(
              (table) => table.type.isIn([
                CoreConfigType.outbound.name,
                CoreConfigType.Remnawave.name,
              ]),
            ))
          .go();
    }
    return result;
  });

  Future<Set<int>> configIds(int subId) async {
    final query = selectOnly(coreConfig)
      ..addColumns([coreConfig.id])
      ..where(coreConfig.subId.equals(subId))
      ..where(
        coreConfig.type.isIn([
          CoreConfigType.outbound.name,
          CoreConfigType.Remnawave.name,
        ]),
      );
    final rows = await query.get();
    return {for (final row in rows) ?row.read(coreConfig.id)};
  }

  Future<int> deleteConfigs(int subId) {
    final query = delete(coreConfig)
      ..where((table) => table.subId.equals(subId))
      ..where(
        (table) => table.type.isIn([
          CoreConfigType.outbound.name,
          CoreConfigType.Remnawave.name,
        ]),
      );
    return query.go();
  }

  Future<int> clear() async {
    final res = await delete(subscription).go();
    return res;
  }
}
