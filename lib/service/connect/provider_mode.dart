import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/db/database/enum.dart';
import 'package:onexray/service/connect/runtime.dart';
import 'package:onexray/service/connect/settings.dart';

/// Returns true when [id] identifies a persisted provider-managed subscription.
Future<bool> isProviderSource(AppDatabase db, int? id) async {
  if (id == null || id <= 0) return false;
  final source = await db.subscriptionDao.searchRow(id);
  return source?.mode == SubscriptionMode.providerManaged.name;
}

/// App routing and LAN sharing remain stored preferences while the selected or
/// already running session is a complete provider graph.
Future<bool> usesProviderConfiguration(
  AppDatabase db,
  ConnectionSettings settings, {
  ConnectionRuntime? runtime,
}) async {
  if (runtime?.profile != null) return true;
  if (settings.expert) return false;
  if (settings.selection.kind == SelectionKind.server) {
    return (await db.coreConfigDao.searchActiveServerRow(
          settings.selection.id!,
        ))?.type ==
        CoreConfigType.Remnawave.name;
  }
  if (settings.selection.kind == SelectionKind.source) {
    return isProviderSource(db, settings.selection.id);
  }
  return false;
}
