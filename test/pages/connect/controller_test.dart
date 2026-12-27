import 'dart:async';
import 'dart:convert';

import 'package:onexray/service/servers/catalog.dart';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:onexray/core/db/database/constants.dart';
import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/db/database/enum.dart';
import 'package:onexray/core/pigeon/flutter_api.dart';
import 'package:onexray/core/pigeon/model.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/service/settings/language/locale.dart';
import 'package:onexray/pages/connect/controller.dart';
import 'package:onexray/pages/connect/provider_picker.dart';
import 'package:onexray/pages/connect/view.dart';
import 'package:onexray/pages/connect/target_picker.dart';
import 'package:onexray/pages/main/navigation.dart';
import 'package:onexray/pages/servers/controller.dart';
import 'package:onexray/pages/connect/routing/smart/exit_picker_controller.dart';
import 'package:onexray/pages/theme/theme.dart';
import 'package:onexray/service/connect/compiler.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/connect/resolver.dart';
import 'package:onexray/service/shared/share/configuration_transfer.dart';
import 'package:onexray/service/connect/runtime.dart';
import 'package:onexray/service/connect/runtime_host.dart';
import 'package:onexray/service/connect/settings.dart';
import 'package:onexray/service/servers/sort.dart';
import 'package:onexray/service/shared/event_bus/service.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

void main() {
  final preferences = InMemorySharedPreferencesAsync.empty();
  setUpAll(() => SharedPreferencesAsyncPlatform.instance = preferences);
  setUp(() async {
    await SharedPreferencesAsync().clear();
    final bus = AppEventBus();
    addTearDown(bus.close);
  });

  testWidgets(
    'Provider shortcut saves offline and confirms only a changed running target',
    (tester) async {
      final coordinator = _Coordinator();
      final db = coordinator.db;
      addTearDown(db.close);
      addTearDown(coordinator.dispose);
      final sourceId = await db.subscriptionDao.insertRow(
        SubscriptionCompanion.insert(
          name: 'Provider subscription',
          url: 'https://example.com/sub',
          timestamp: DateTime(2026),
          mode: Value(SubscriptionMode.providerManaged.name),
        ),
      );
      final id = await db.coreConfigDao.insertAssetRow(
        CoreConfigCompanion.insert(
          name: 'Provider profile',
          tags: '',
          type: CoreConfigType.Remnawave.name,
          delay: PingDelayConstants.unknown,
          subId: sourceId,
          data: Value(
            base64Encode(utf8.encode('{"outbounds":[{"protocol":"freedom"}]}')),
          ),
        ),
      );
      coordinator.saved = ConnectionConfiguration();
      coordinator.state.value = const ConnectionView();
      await tester.pumpWidget(
        _testApp(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => chooseProviderConfiguration(
                  context,
                  sourceId: sourceId,
                  database: db,
                  coordinator: coordinator,
                ),
                child: const Text('Open Provider list'),
              ),
            ),
          ),
        ),
      );

      Future<void> choose() async {
        await tester.tap(find.text('Open Provider list'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Provider profile'));
        await tester.pumpAndSettle();
      }

      final reconnect = find.text('Apply and reconnect');
      await choose();
      expect(coordinator.applied?.connection.selection.toJson(), {
        'kind': 'server',
        'id': id,
      });
      expect(coordinator.reconnectAllowed, isFalse);
      expect(coordinator.connectCount, 0);

      coordinator.saved = coordinator.applied!;
      await choose();
      expect(reconnect, findsNothing);
      expect(coordinator.applyCount, 1);

      coordinator.saved = ConnectionConfiguration();
      await choose();
      expect(reconnect, findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(coordinator.applyCount, 1);

      await choose();
      await tester.tap(reconnect);
      await tester.pumpAndSettle();
      expect(coordinator.applyCount, 2);
      expect(coordinator.reconnectAllowed, isTrue);
    },
  );

  testWidgets(
    'provider selection and runtime snapshot preserve provider routing without traffic changes',
    (tester) async {
      final coordinator = _Coordinator();
      final db = coordinator.db;
      final sourceId = await db.subscriptionDao.insertRow(
        SubscriptionCompanion.insert(
          name: 'Provider source',
          url: 'https://example.com/sub',
          timestamp: DateTime(2026, 10, 12),
          mode: Value(SubscriptionMode.providerManaged.name),
        ),
      );
      final id = await db.coreConfigDao.insertAssetRow(
        CoreConfigCompanion.insert(
          name: 'Provider profile',
          type: CoreConfigType.Remnawave.name,
          tags: '',
          delay: PingDelayConstants.unknown,
          subId: sourceId,
          data: Value(
            base64Encode(
              utf8.encode(
                '{"outbounds":[{"tag":"first","protocol":"freedom"}]}',
              ),
            ),
          ),
        ),
      );
      final row = (await db.coreConfigDao.searchRow(id))!;
      final settings = ConnectionConfiguration(
        connection: ConnectionSettings(
          selection: ServerSelection.server(id),
          finalExitId: 900,
          smart: SmartRoutingSettings(entryCount: 3),
        ),
      );
      coordinator.saved = settings;
      coordinator.state.value = const ConnectionView();
      final controller =
          ConnectController(database: db, coordinator: coordinator)
            ..configuration = settings
            ..servers = [row]
            ..sources = await db.subscriptionDao.allRows;
      addTearDown(controller.close);
      addTearDown(coordinator.dispose);
      addTearDown(db.close);
      bool? changed;
      await tester.pumpWidget(
        _testApp(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  changed = await controller.change(context, {
                    'trafficMode': 'allVpn',
                  });
                },
                child: const Text('change-method'),
              ),
            ),
          ),
        ),
      );
      final l = AppLocalizations.of(tester.element(find.byType(Scaffold)))!;
      expect(controller.providerConfiguration, isTrue);
      expect(controller.selectionTitle(l), row.name);
      expect(controller.homeMethodTitle(l), l.providerConfigurationTitle);
      expect(controller.methodDescription(l), l.providerRoutingNotice);
      expect(controller.selectionHealth(l), isNull);
      expect(controller.runningRoute, isNull);
      await tester.tap(find.text('change-method'));
      await tester.pumpAndSettle();
      expect(changed, isFalse);
      expect(coordinator.applyCount, 0);
      expect(controller.configuration.connection.smart.entryCount, 3);
      final runtime = _runtime(profile: ResolvedProfile.fromRow(row));
      coordinator.state.value = ConnectionView(
        phase: ConnectionPhase.connected,
        runtime: runtime,
      );
      await db.subscriptionDao.updateRow(
        (await db.subscriptionDao.searchRow(sourceId))!
            .copyWith(mode: SubscriptionMode.appManaged.name),
      );
      controller.sources = await db.subscriptionDao.allRows;
      controller.servers = [];
      expect(controller.selectionTitle(l), l.prototypeTemporarilyUnavailable);
      expect(controller.runningProfile?.name, 'Provider profile');
      expect(controller.providerConfiguration, isTrue);
      expect(controller.runningRoute, isNull);
      for (final selection in [
        const ServerSelection.automatic(),
        ServerSelection.source(sourceId),
      ]) {
        final automatic = ConnectionConfiguration(
          connection: ConnectionSettings(
            selection: selection,
            smart: settings.connection.smart,
          ),
        );
        coordinator.saved = automatic;
        controller.configuration = automatic;
        coordinator.state.value = ConnectionView(
          phase: ConnectionPhase.connected,
          runtime: _runtime(
            profile: ResolvedProfile.fromRow(row),
            selection: selection,
          ),
        );
        expect(controller.selectedProvider, isNull);
        expect(controller.providerConfiguration, isTrue);
        expect(
          controller.selectionTitle(l),
          selection.kind == SelectionKind.automatic
              ? l.prototypeAutomaticSelection
              : 'Provider source',
        );
        expect(
          controller.selectionDetail(l),
          '${l.connectionCandidates(0)} · ${l.connectionRequiredEntries(3)}',
        );
        expect(controller.runningProfile?.name, row.name);
        expect(controller.homeMethodTitle(l), l.providerConfigurationTitle);
        expect(controller.selectionHealth(l), isNull);
        expect(controller.runningRoute, isNull);
        expect(
          controller.configuration.connection.selection.toJson(),
          selection.toJson(),
        );
        expect(controller.configuration.connection.smart.entryCount, 3);
        expect(coordinator.applyCount, 0);
      }
    },
  );

  testWidgets(
    'disconnected provider source fallback renders provider labels instead of ordinary candidates',
    (tester) async {
      final coordinator = _Coordinator();
      final db = coordinator.db;
      final sourceId = await db.subscriptionDao.insertRow(
        SubscriptionCompanion.insert(
          name: 'Provider source',
          url: 'https://example.com/provider-fallback',
          timestamp: DateTime(2026),
          mode: Value(SubscriptionMode.providerManaged.name),
        ),
      );
      await db.coreConfigDao.insertAssetRow(
        CoreConfigCompanion.insert(
          name: 'Provider profile',
          type: CoreConfigType.Remnawave.name,
          tags: '',
          delay: PingDelayConstants.unknown,
          subId: sourceId,
          data: Value(
            base64Encode(utf8.encode('{"outbounds":[{"protocol":"freedom"}]}')),
          ),
        ),
      );
      final config = ConnectionConfiguration(
        connection: ConnectionSettings(
          selection: ServerSelection.source(sourceId),
          smart: SmartRoutingSettings(entryCount: 3),
        ),
      );
      coordinator.saved = config;
      coordinator.state.value = const ConnectionView();
      final controller =
          ConnectController(database: db, coordinator: coordinator)
            ..configuration = config
            ..servers = await db.coreConfigDao.allActiveServerRows()
            ..sources = await db.subscriptionDao.allRows;
      addTearDown(controller.close);
      addTearDown(coordinator.dispose);
      addTearDown(db.close);
      await tester.pumpWidget(_testApp(const Scaffold(body: SizedBox())));
      final l = AppLocalizations.of(tester.element(find.byType(Scaffold)))!;

      expect(controller.selectedProvider, isNull);
      expect(controller.selectedProviderSource, isTrue);
      expect(controller.providerConfiguration, isTrue);
      expect(controller.selectionTitle(l), 'Provider source');
      expect(
        controller.selectionKindLabel(l),
        l.serverCompleteConfigurationsTab,
      );
      expect(controller.selectionDetail(l), l.providerConfigurationTitle);
      expect(controller.homeMethodTitle(l), l.providerConfigurationTitle);
      expect(controller.methodDescription(l), l.providerRoutingNotice);
      expect(controller.selectionHealth(l), isNull);
    },
  );

  test('updated failure counts rebuild the connection status', () {
    final before = ConnectPageState(
      connectionView: const ConnectionView(
        issue: 'insufficientCandidates',
        error: ConnectionResolutionException(
          ConnectionResolutionFailure.insufficientCandidates,
          requiredCount: 3,
          availableCount: 0,
        ),
      ),
    );
    final after = before.copyWith(
      connectionView: const ConnectionView(
        issue: 'insufficientCandidates',
        error: ConnectionResolutionException(
          ConnectionResolutionFailure.insufficientCandidates,
          requiredCount: 3,
          availableCount: 1,
        ),
      ),
    );
    expect(before.sameContentAs(after), isFalse);
  });

  testWidgets('Raw routing labels preserve ordinary preferences', (
    tester,
  ) async {
    final coordinator = _Coordinator();
    coordinator.state.value = ConnectionView(
      phase: ConnectionPhase.connected,
      runtime: _runtime(expert: true),
    );
    final configuration = ConnectionConfiguration(
      connection: ConnectionSettings(
        expert: true,
        rawId: 9,
        trafficMode: TrafficMode.allVpn,
        selection: const ServerSelection.source(17),
        finalExitId: 900,
        smart: SmartRoutingSettings(entryCount: 3),
      ),
    );
    coordinator.saved = configuration;
    final controller = ConnectController(
      database: coordinator.db,
      coordinator: coordinator,
    )..configuration = configuration;
    addTearDown(controller.close);
    addTearDown(coordinator.dispose);
    addTearDown(coordinator.db.close);
    await tester.pumpWidget(_testApp(const Scaffold(body: SizedBox())));
    final l = AppLocalizations.of(tester.element(find.byType(Scaffold)))!;
    final before = configuration.encode();
    expect(controller.homeMethodTitle(l), l.completeConfigurationRoutingTitle);
    expect(
      controller.methodDescription(l),
      l.completeConfigurationRoutingNotice,
    );
    expect(controller.selectionDetail(l), l.xrayRawPageTitle);
    expect(controller.configuration.encode(), before);
    expect(coordinator.saved.encode(), before);
    expect(coordinator.applyCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'chooseFinalExit updates and clears connection-level final exit in All VPN',
    (tester) async {
      final coordinator = _Coordinator();
      final db = coordinator.db;
      final entryId = await db.coreConfigDao.insertAssetRow(
        CoreConfigCompanion.insert(
          name: 'Entry 01',
          type: 'outbound',
          tags: 'vless,tcp,reality',
          delay: 30,
          subId: 0,
          data: Value(
            base64Encode(
              utf8.encode(
                '{"outbounds":[{"tag":"Entry 01","protocol":"freedom"}]}',
              ),
            ),
          ),
        ),
      );
      final exitId = await db.coreConfigDao.insertAssetRow(
        CoreConfigCompanion.insert(
          name: 'Exit US',
          type: 'outbound',
          tags: 'vless,tcp,reality',
          delay: 60,
          subId: 0,
          data: Value(
            base64Encode(
              utf8.encode(
                '{"outbounds":[{"tag":"Exit US","protocol":"freedom"}]}',
              ),
            ),
          ),
        ),
      );
      final initial = ConnectionConfiguration(
        connection: ConnectionSettings(
          trafficMode: TrafficMode.allVpn,
          selection: ServerSelection.server(entryId),
        ),
      );
      coordinator.saved = initial;
      coordinator.state.value = const ConnectionView();
      ServerExitPickerParams? seenParams;
      ServerExitChoice? nextChoice = ServerExitChoice(exitId);
      final controller =
          ConnectController(
              database: db,
              coordinator: coordinator,
              openFinalExit: (_, params) async {
                seenParams = params;
                return nextChoice;
              },
            )
            ..configuration = initial
            ..servers = await db.coreConfigDao.allActiveServerRows();
      addTearDown(controller.close);
      addTearDown(coordinator.dispose);
      addTearDown(db.close);

      await tester.pumpWidget(
        _testApp(
          ShadToaster(
            child: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => controller.chooseFinalExit(context),
                  child: const Text('pick-exit'),
                ),
              ),
            ),
          ),
        ),
      );
      final l = AppLocalizations.of(tester.element(find.byType(Scaffold)))!;
      expect(controller.finalExitTitle(l), isNull);

      await tester.tap(find.text('pick-exit'));
      await tester.pumpAndSettle();
      expect(seenParams?.selectedId, isNull);
      expect(seenParams?.excludedIds, {entryId});
      expect(coordinator.applyCount, 1);
      expect(coordinator.applied?.connection.configuredFinalExitId, exitId);
      expect(controller.finalExitTitle(l), 'Exit US');
      expect(controller.finalExitDetail(l), 'FREEDOM');

      // Clearing while connected confirms reconnect with the cleared-exit label.
      nextChoice = const ServerExitChoice(null);
      await tester.tap(find.text('pick-exit'));
      await tester.pumpAndSettle();
      expect(
        find.text(l.prototypeWillUseName(l.prototypeNoAdditionalExit)),
        findsOneWidget,
      );
      expect(find.text(l.prototypeApplyAndReconnect), findsOneWidget);
      await tester.tap(find.text(l.prototypeApplyAndReconnect));
      await tester.pumpAndSettle();
      expect(seenParams?.selectedId, exitId);
      expect(coordinator.applyCount, 2);
      expect(coordinator.reconnectAllowed, isTrue);
      expect(coordinator.applied?.connection.configuredFinalExitId, isNull);
      expect(controller.finalExitTitle(l), isNull);

      // Self-reference (picking the current fixed entry) is rejected before apply.
      coordinator.saved = initial;
      controller.configuration = initial;
      nextChoice = ServerExitChoice(entryId);
      await tester.tap(find.text('pick-exit'));
      await tester.pumpAndSettle();
      expect(find.text(l.prototypeFinalExitEntryConflict), findsOneWidget);
      expect(coordinator.applyCount, 2);
      expect(controller.configuration.connection.configuredFinalExitId, isNull);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'chooseFinalExit aborts without reconnect when mode switches to Raw or provider while open',
    (tester) async {
      final coordinator = _Coordinator();
      final db = coordinator.db;
      final entryId = await db.coreConfigDao.insertAssetRow(
        CoreConfigCompanion.insert(
          name: 'Entry JP',
          type: 'outbound',
          tags: 'vless,tcp,reality',
          delay: 30,
          subId: 0,
          data: Value(
            base64Encode(
              utf8.encode(
                '{"outbounds":[{"tag":"Entry JP","protocol":"freedom"}]}',
              ),
            ),
          ),
        ),
      );
      final exitId = await db.coreConfigDao.insertAssetRow(
        CoreConfigCompanion.insert(
          name: 'Exit US',
          type: 'outbound',
          tags: 'vless,tcp,reality',
          delay: 60,
          subId: 0,
          data: Value(
            base64Encode(
              utf8.encode(
                '{"outbounds":[{"tag":"Exit US","protocol":"freedom"}]}',
              ),
            ),
          ),
        ),
      );
      final providerSourceId = await db.subscriptionDao.insertRow(
        SubscriptionCompanion.insert(
          name: 'Provider',
          url: 'https://example.com/provider',
          timestamp: DateTime(2026),
          mode: Value(SubscriptionMode.providerManaged.name),
        ),
      );
      final providerId = await db.coreConfigDao.insertAssetRow(
        CoreConfigCompanion.insert(
          name: 'Provider Profile',
          type: CoreConfigType.Remnawave.name,
          tags: '',
          delay: PingDelayConstants.unknown,
          subId: providerSourceId,
          data: Value(
            base64Encode(utf8.encode('{"outbounds":[{"protocol":"freedom"}]}')),
          ),
        ),
      );
      final initial = ConnectionConfiguration(
        connection: ConnectionSettings(
          trafficMode: TrafficMode.allVpn,
          selection: ServerSelection.server(entryId),
        ),
      );
      late ConnectionConfiguration switched;
      final controller =
          ConnectController(
              database: db,
              coordinator: coordinator,
              openFinalExit: (_, _) async {
                coordinator.saved = switched;
                return ServerExitChoice(exitId);
              },
            )
            ..configuration = initial
            ..servers = await db.coreConfigDao.allActiveServerRows();
      addTearDown(controller.close);
      addTearDown(coordinator.dispose);
      addTearDown(db.close);

      await tester.pumpWidget(
        _testApp(
          ShadToaster(
            child: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => controller.chooseFinalExit(context),
                  child: const Text('pick-exit'),
                ),
              ),
            ),
          ),
        ),
      );
      final l = AppLocalizations.of(tester.element(find.byType(Scaffold)))!;

      // Switch to Raw JSON while connected and picker is open.
      coordinator.saved = initial;
      coordinator.state.value = const ConnectionView(
        phase: ConnectionPhase.connected,
      );
      switched = ConnectionConfiguration(
        connection: ConnectionSettings(expert: true, rawId: 1),
      );
      await tester.tap(find.text('pick-exit'));
      await tester.pumpAndSettle();
      expect(find.text(l.prototypeApplyAndReconnect), findsNothing);
      expect(coordinator.applyCount, 0);
      expect(controller.configuration.connection.expert, isTrue);

      // Switch to a provider configuration while connected and picker is open.
      coordinator.saved = initial;
      controller.configuration = initial;
      switched = ConnectionConfiguration(
        connection: ConnectionSettings(
          selection: ServerSelection.server(providerId),
        ),
      );
      await tester.tap(find.text('pick-exit'));
      await tester.pumpAndSettle();
      expect(find.text(l.prototypeApplyAndReconnect), findsNothing);
      expect(coordinator.applyCount, 0);
      expect(
        controller.configuration.connection.selection.toJson(),
        ServerSelection.server(providerId).toJson(),
      );
    },
  );

  testWidgets(
    'scope fallback uses frozen source and runtime identities only after connection',
    (tester) async {
      final coordinator = _Coordinator();
      final controller = ConnectController(
        database: coordinator.db,
        coordinator: coordinator,
      )..configuration = ConnectionConfiguration();
      addTearDown(controller.close);
      addTearDown(coordinator.dispose);
      addTearDown(coordinator.db.close);
      await tester.pumpWidget(_testApp(const Scaffold(body: SizedBox())));
      final l = AppLocalizations.of(tester.element(find.byType(Scaffold)))!;
      final runtime = _runtime(
        selectionFallback: const RuntimeSelectionFallback(
          originalSelection: ServerSelection.source(7),
          reason: 'selectionUnavailable',
          sourceName: 'Source when connected',
        ),
      );
      coordinator.state.value = ConnectionView(
        phase: ConnectionPhase.preparing,
        runtime: runtime,
      );
      expect(controller.fallbackMessage(l), isNull);
      coordinator.state.value = ConnectionView(
        phase: ConnectionPhase.connected,
        runtime: runtime,
      );
      controller.sources = const [];
      expect(
        controller.fallbackMessage(l),
        l.connectionScopeFallback(
          'Source when connected',
          'Singapore 03 + Japan 02',
        ),
      );
      expect(
        controller.configuration.connection.selection.kind,
        SelectionKind.automatic,
      );
      coordinator.state.value = ConnectionView(
        phase: ConnectionPhase.disconnected,
        runtime: runtime,
      );
      expect(controller.fallbackMessage(l), isNull);
      expect(coordinator.applyCount, 0);
    },
  );

  test('metrics updates leave non-traffic connection content unchanged', () {
    final before = ConnectPageState(
      connectionView: const ConnectionView(phase: ConnectionPhase.connected),
    );
    final sample = before.copyWith(
      connectionView: const ConnectionView(
        phase: ConnectionPhase.connected,
        uploadSpeed: 1000,
        downloadSpeed: 2000,
      ),
    );
    expect(before.sameContentAs(sample), isTrue);
    expect(before.sameContentAs(sample.copyWith(connectedMinutes: 1)), isFalse);
    expect(
      before.sameContentAs(
        sample.copyWith(
          connectionView: const ConnectionView(
            phase: ConnectionPhase.disconnected,
          ),
        ),
      ),
      isFalse,
    );
  });

  test(
    'all node-list controllers share stable defaults and explicit delay order',
    () async {
      final coordinator = _Coordinator();
      final db = coordinator.db;
      final controllers = _catalogControllers(db, coordinator);
      addTearDown(() async {
        for (final controller in controllers) {
          await controller.close();
        }
        coordinator.dispose();
        await db.close();
      });
      for (final controller in controllers) {
        await controller.initialize();
      }
      final inserted = Future.wait([
        for (final controller in controllers)
          controller.stream.firstWhere((state) => state.servers.length == 2),
      ]);
      await db.transaction(() async {
        for (final delay in [300, 10]) {
          await db.coreConfigDao.insertAssetRow(
            CoreConfigCompanion.insert(
              name: 'Node $delay',
              type: 'outbound',
              tags: '',
              delay: delay,
              subId: 0,
            ),
          );
        }
      });
      await inserted;
      for (final controller in controllers) {
        expect(controller.servers.map((row) => row.delay), [300, 10]);
      }
      final sorted = Future.wait([
        for (final controller in controllers)
          controller.stream.firstWhere(
            (state) =>
                state.sortOrder == ServerSortOrder.delay &&
                state.servers.first.delay == 10,
          ),
      ]);
      await AppEventBus.instance.setServerSort(ServerSortOrder.delay);
      await sorted;
      for (final controller in controllers) {
        expect(controller.servers.map((row) => row.delay), [10, 300]);
      }
      final slow = controllers.first.servers.last;
      final reordered = Future.wait([
        for (final controller in controllers)
          controller.stream.firstWhere(
            (state) => state.servers.first.delay == 0,
          ),
      ]);
      await db.coreConfigDao.updateRow(slow.copyWith(delay: 0, favorite: true));
      await reordered;
      for (final controller in controllers) {
        expect(controller.servers.map((row) => row.delay), [0, 10]);
        expect(controller.servers.first.favorite, isTrue);
      }
      final deleted = Future.wait([
        for (final controller in controllers)
          controller.stream.firstWhere((state) => state.servers.length == 1),
      ]);
      await db.coreConfigDao.deleteRow(slow);
      await deleted;
      expect(
        controllers.every(
          (controller) => controller.servers.single.delay == 10,
        ),
        isTrue,
      );

      final rawInserted = db.coreConfigDao.allRawRowsWithDataStream.firstWhere(
        (rows) => rows.length == 1,
      );
      await db.coreConfigDao.insertAssetRow(
        CoreConfigCompanion.insert(
          name: 'Raw',
          type: 'raw',
          tags: '',
          delay: 0,
          subId: 0,
          data: const Value('e30='),
        ),
      );
      await rawInserted;
      expect(
        controllers.every((controller) => controller.servers.length == 1),
        isTrue,
      );
    },
  );

  test(
    'subscription lists stream inserts, edits and deletes in ID order',
    () async {
      final coordinator = _Coordinator();
      final db = coordinator.db;
      final controllers = _catalogControllers(db, coordinator);
      addTearDown(() async {
        for (final controller in controllers) {
          await controller.close();
        }
        coordinator.dispose();
        await db.close();
      });
      for (final controller in controllers) {
        await controller.initialize();
      }
      final inserted = Future.wait([
        for (final controller in controllers)
          controller.stream.firstWhere((state) => state.sources.length == 3),
      ]);
      await db.transaction(() async {
        for (final id in [20, 3, 10]) {
          await db.subscriptionDao.insertRow(
            SubscriptionCompanion.insert(
              id: Value(id),
              name: 'Source $id',
              url: 'https://example.test/subscription/$id',
              timestamp: DateTime(2026, 9, 8),
            ),
          );
        }
      });
      await inserted;
      for (final controller in controllers) {
        expect(controller.sources.map((source) => source.id), [3, 10, 20]);
      }
      expect((await db.subscriptionDao.allRows).map((source) => source.id), [
        3,
        10,
        20,
      ]);

      final edited = Future.wait([
        for (final controller in controllers)
          controller.stream.firstWhere(
            (state) => state.sources.first.name == 'Renamed source',
          ),
      ]);
      final source = (await db.subscriptionDao.searchRow(3))!;
      await db.subscriptionDao.updateRow(
        source.copyWith(name: 'Renamed source'),
      );
      await edited;
      for (final controller in controllers) {
        expect(controller.sources.map((source) => source.id), [3, 10, 20]);
        expect(controller.sources.first.name, 'Renamed source');
      }

      final deleted = Future.wait([
        for (final controller in controllers)
          controller.stream.firstWhere((state) => state.sources.length == 2),
      ]);
      await db.subscriptionDao.deleteRow(10);
      await deleted;
      for (final controller in controllers) {
        expect(controller.sources.map((source) => source.id), [3, 20]);
      }

      final cleared = Future.wait([
        for (final controller in controllers)
          controller.stream.firstWhere((state) => state.sources.isEmpty),
      ]);
      await db.subscriptionDao.clear();
      await cleared;
      expect(
        controllers.every((controller) => controller.sources.isEmpty),
        isTrue,
      );
    },
  );

  testWidgets(
    'connection labels use configured counts and only the running node probe',
    (tester) async {
      final coordinator = _Coordinator();
      final controller =
          ConnectController(database: coordinator.db, coordinator: coordinator)
            ..configuration = ConnectionConfiguration(
              connection: ConnectionSettings(
                smart: SmartRoutingSettings(entryCount: 3),
              ),
            );
      addTearDown(controller.close);
      addTearDown(coordinator.dispose);
      addTearDown(coordinator.db.close);
      await tester.pumpWidget(_testApp(const Scaffold(body: SizedBox())));
      final l = AppLocalizations.of(tester.element(find.byType(Scaffold)))!;
      coordinator.state.value = const ConnectionView();
      expect(controller.selectionTitle(l), l.prototypeAutomaticSelection);
      expect(
        controller.selectionDetail(l),
        '${l.connectionCandidates(0)} · ${l.connectionRequiredEntries(3)}',
      );
      expect(controller.homeMethodTitle(l), 'Smart Routing (recommended)');
      expect(controller.selectionHealth(l), isNull);
      coordinator.state.value = ConnectionView(
        phase: ConnectionPhase.connected,
        runtime: _runtime(),
      );
      controller.servers = [
        CoreConfigData(
          manualSortOrder: 0,
          id: 1,
          name: 'new name',
          type: 'outbound',
          tags: '',
          delay: 42,
          subId: 0,
          favorite: false,
          data: base64Encode(
            utf8.encode(
              '{"outbounds":[{"protocol":"socks","settings":{"servers":[{"address":"one.example","port":1080}]}}]}',
            ),
          ),
        ),
        CoreConfigData(
          manualSortOrder: 0,
          id: 99,
          name: 'unrelated fastest',
          type: 'outbound',
          tags: '',
          delay: 1,
          subId: 0,
          favorite: false,
          data: base64Encode(
            utf8.encode(
              '{"outbounds":[{"protocol":"socks","settings":{"servers":[{"address":"two.example","port":1080}]}}]}',
            ),
          ),
        ),
      ];
      expect(controller.selectionTitle(l), l.prototypeAutomaticSelection);
      expect(controller.selectionHealth(l), 'Fast · 42 ms');
      final running = controller.servers.first;
      for (final (delay, label) in [
        (0, 'Fast · 0 ms'),
        (500, 'Fast · 500 ms'),
        (501, 'Slow · 501 ms'),
        (1000, 'Slow · 1000 ms'),
        (1001, 'Available · 1001 ms'),
        (-1, null),
        (PingDelayConstants.unknown, null),
        (PingDelayConstants.error, null),
        (PingDelayConstants.timeout, null),
      ]) {
        controller.servers = [
          running.copyWith(delay: delay),
          controller.servers.last,
        ];
        expect(controller.selectionHealth(l), label);
      }
      expect(
        controller.runningRoute?.path,
        'Singapore 03 + Japan 02 → United States 01',
      );
      expect(
        controller.selectionDetail(l),
        '${l.connectionCandidates(2)} · ${l.connectionRequiredEntries(3)}',
      );
      controller.servers = controller.servers.sublist(1);
      expect(controller.selectionHealth(l), isNull);
    },
  );

  testWidgets(
    'routing uses its page and target picker cancellation does not commit; management stays scoped',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final coordinator = _Coordinator()..saved = ConnectionConfiguration();
      coordinator.state.value = const ConnectionView();
      final controller = ConnectController(
        database: coordinator.db,
        coordinator: coordinator,
      )..configuration = coordinator.saved;
      final servers = ServersController(
        database: coordinator.db,
        coordinator: coordinator,
      );
      final router = GoRouter(
        initialLocation: '/connect',
        routes: [
          GoRoute(
            path: '/connect',
            builder: (context, _) => Scaffold(
              body: Column(
                children: [
                  const Text('connection-home'),
                  TextButton(
                    onPressed: () => controller.chooseTrafficMethod(context),
                    child: const Text('methods-action'),
                  ),
                  TextButton(
                    onPressed: () => controller.chooseServer(context),
                    child: const Text('location-action'),
                  ),
                ],
              ),
            ),
            routes: [
              GoRoute(
                path: 'routing',
                builder: (context, _) => Scaffold(
                  body: Column(
                    children: [
                      const Text('routing-home'),
                      TextButton(
                        onPressed: () =>
                            context.pushScoped(AppPageDestination.smartRouting),
                        child: const Text('edit-smart'),
                      ),
                    ],
                  ),
                ),
              ),
              GoRoute(
                path: 'smart-routing',
                builder: (_, _) => const Scaffold(body: Text('smart-editor')),
              ),
              GoRoute(
                path: 'servers',
                builder: (context, _) => Scaffold(
                  body: TextButton(
                    onPressed: () =>
                        context.pushScoped(AppPageDestination.serverGroup),
                    child: const Text('servers-browser'),
                  ),
                ),
              ),
              GoRoute(
                path: 'server-group',
                builder: (context, _) => Scaffold(
                  body: TextButton(
                    onPressed: () => servers.choose(
                      context,
                      const ServerSelection.source(0),
                    ),
                    child: const Text('use-group'),
                  ),
                ),
              ),
            ],
          ),
        ],
      );
      addTearDown(controller.close);
      addTearDown(servers.close);
      addTearDown(coordinator.dispose);
      addTearDown(coordinator.db.close);
      addTearDown(router.dispose);
      await tester.pumpWidget(
        MaterialApp.router(
          routerConfig: router,
          theme: AppTheme.material(Brightness.light, mobile: true),
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalePolicy.localizationsDelegates,
          builder: (_, child) => ShadTheme(
            data: AppTheme.shad(Brightness.light, mobile: true),
            child: ShadToaster(child: child!),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('methods-action'));
      await tester.pumpAndSettle();
      expect(find.text('routing-home'), findsOneWidget);
      expect(
        GoRouterState.of(tester.element(find.text('routing-home'))).uri.path,
        '/connect/routing',
      );
      await tester.tap(find.text('edit-smart'));
      await tester.pumpAndSettle();
      expect(find.text('smart-editor'), findsOneWidget);
      router.pop();
      await tester.pumpAndSettle();
      expect(find.text('routing-home'), findsOneWidget);
      router.pop();
      await tester.pumpAndSettle();
      expect(find.text('connection-home'), findsOneWidget);
      final before = coordinator.saved.encode();
      await tester.tap(find.text('location-action'));
      await tester.pumpAndSettle();
      expect(find.byType(ConnectionTargetPicker), findsOneWidget);
      await tester.tap(find.widgetWithText(ShadButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(coordinator.saved.encode(), before);
      expect(coordinator.applyCount, 0);
      expect(router.canPop(), isFalse);
      await tester.tap(find.text('location-action'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(OutlinedButton, 'Servers'));
      await tester.pumpAndSettle();
      expect(
        GoRouterState.of(tester.element(find.text('servers-browser'))).uri.path,
        '/connect/servers',
      );
      expect(router.canPop(), true);
      await tester.tap(find.text('servers-browser'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('use-group'));
      await tester.pumpAndSettle();
      expect(
        GoRouterState.of(tester.element(find.text('use-group'))).uri.path,
        '/connect/server-group',
      );
      expect(find.text('use-group'), findsOneWidget);
      expect(coordinator.saved.connection.expert, false);
      router.pop();
      await tester.pumpAndSettle();
      expect(find.text('servers-browser'), findsOneWidget);
      router.pop();
      await tester.pumpAndSettle();
      expect(find.text('connection-home'), findsOneWidget);
      expect(router.canPop(), false);
      expect(tester.takeException(), isNull);
    },
  );

  for (final fail in [false, true]) {
    testWidgets(
      'choosing ordinary scope from Raw follows the committed result; failure=$fail',
      (tester) async {
        final coordinator = _Coordinator(fail: fail);
        final controller = ConnectController(
          database: coordinator.db,
          coordinator: coordinator,
        )..configuration = coordinator.saved;
        addTearDown(controller.close);
        addTearDown(coordinator.dispose);
        addTearDown(coordinator.db.close);
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalePolicy.localizationsDelegates,
            builder: (_, child) => ShadTheme(
              data: AppTheme.shad(Brightness.light),
              child: ShadToaster(child: child!),
            ),
            home: const Scaffold(body: SizedBox()),
          ),
        );
        final context = tester.element(find.byType(Scaffold));
        final changing = controller.chooseServer(context);
        await tester.pumpAndSettle();
        final l = AppLocalizations.of(context)!;
        await tester.tap(
          find.widgetWithText(ChoiceChip, l.serverSelectionAutomaticScope),
        );
        await tester.pumpAndSettle();
        final manualScope = find.widgetWithText(
          ListTile,
          l.prototypeManualAdditions,
        );
        await tester.ensureVisible(manualScope);
        await tester.pumpAndSettle();
        expect(manualScope.hitTestable(), findsOneWidget);
        await tester.tap(manualScope);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Apply and reconnect'));
        await tester.pumpAndSettle();
        await changing;
        expect(controller.configuration.connection.expert, fail);
        expect(coordinator.saved.connection.expert, fail);
        if (!fail) {
          expect(controller.configuration.encode(), coordinator.saved.encode());
          expect(
            controller.configuration.connection.selection.kind,
            SelectionKind.automatic,
          );
          expect(coordinator.state.value.issue, 'selectionReset');
        }
      },
    );
  }

  testWidgets(
    'cancelling target reconnection keeps the saved plan and running snapshot',
    (tester) async {
      final coordinator = _Coordinator();
      final runtime = _runtime(expert: true);
      coordinator.state.value = ConnectionView(
        phase: ConnectionPhase.connected,
        runtime: runtime,
      );
      final controller = ConnectController(
        database: coordinator.db,
        coordinator: coordinator,
      )..configuration = coordinator.saved;
      addTearDown(controller.close);
      addTearDown(coordinator.dispose);
      addTearDown(coordinator.db.close);
      await tester.pumpWidget(
        _testApp(ShadToaster(child: const Scaffold(body: SizedBox()))),
      );
      final context = tester.element(find.byType(Scaffold));
      final l = AppLocalizations.of(context)!;
      final before = coordinator.saved.encode();
      final choosing = controller.chooseServer(context);
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(ChoiceChip, l.serverSelectionAutomaticScope),
      );
      await tester.pumpAndSettle();
      final manualScope = find.widgetWithText(
        ListTile,
        l.prototypeManualAdditions,
      );
      await tester.ensureVisible(manualScope);
      await tester.pumpAndSettle();
      expect(manualScope.hitTestable(), findsOneWidget);
      await tester.tap(manualScope);
      await tester.pumpAndSettle();
      expect(coordinator.applyCount, 0);
      await tester.tap(find.widgetWithText(OutlinedButton, l.prototypeCancel));
      await tester.pumpAndSettle();
      await choosing;
      expect(coordinator.saved.encode(), before);
      expect(controller.configuration.encode(), before);
      expect(coordinator.state.value.phase, ConnectionPhase.connected);
      expect(coordinator.state.value.runtime, same(runtime));
      expect(controller.pendingChange, isNull);
      expect(coordinator.applyCount, 0);
      expect(tester.takeException(), isNull);
    },
  );

  test('running path keeps all frozen names and is absent for Raw or stopped sessions', () async {
    final coordinator = _Coordinator();
    final controller = ConnectController(
      database: coordinator.db,
      coordinator: coordinator,
    );
    addTearDown(controller.close);
    addTearDown(coordinator.dispose);
    addTearDown(coordinator.db.close);
    final runtime = _runtime();
    coordinator.state.value = ConnectionView(
      phase: ConnectionPhase.connected,
      runtime: runtime,
    );
    controller.servers = [
      CoreConfigData(
        manualSortOrder: 0,
        id: 1,
        name: 'Renamed after connection',
        type: 'outbound',
        tags: '',
        delay: 10,
        subId: 0,
        favorite: false,
      ),
    ];
    expect(controller.runningRoute, (
      entryCount: 2,
      path: 'Singapore 03 + Japan 02 → United States 01',
    ));
    coordinator.state.value = ConnectionView(
      phase: ConnectionPhase.disconnected,
      runtime: runtime,
    );
    expect(controller.runningRoute, isNull);
    coordinator.state.value = ConnectionView(
      phase: ConnectionPhase.connected,
      runtime: _runtime(expert: true),
    );
    expect(controller.runningRoute, isNull);
  });

  for (final stop in [false, true]) {
    for (final width in [390.0, 1160.0]) {
      testWidgets(
        'immediate connection action feedback: stop=$stop width=$width',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 900);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          final gate = Completer<void>();
          final coordinator = _Coordinator(actionGate: gate);
          final phase = stop
              ? ConnectionPhase.connected
              : ConnectionPhase.disconnected;
          coordinator.state.value = ConnectionView(phase: phase);
          final controller = ConnectController(
            database: coordinator.db,
            coordinator: coordinator,
          );
          addTearDown(controller.close);
          addTearDown(coordinator.dispose);
          addTearDown(coordinator.db.close);
          await tester.pumpWidget(_testApp(_connectionScreen(controller)));
          final action = find.widgetWithText(
            FilledButton,
            stop ? 'Disconnect' : 'Connect',
          );
          try {
            // A second tap before rebuilding must not enqueue another command.
            await tester.tap(action);
            await tester.tap(action);
            await tester.pump();
            expect(find.byType(CircularProgressIndicator), findsWidgets);
            expect(coordinator.state.value.phase, phase);
            expect(
              tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
              isNull,
            );
            expect(
              stop ? coordinator.disconnectCount : coordinator.connectCount,
              1,
            );
          } finally {
            gate.complete();
            await tester.pumpAndSettle();
          }
          expect(find.byType(CircularProgressIndicator), findsNothing);
          expect(
            tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
            isNotNull,
          );
        },
      );
    }
  }

  for (final stop in [false, true]) {
    testWidgets('a rejected connection action clears loading: stop=$stop', (
      tester,
    ) async {
      final gate = Completer<void>();
      final coordinator = _Coordinator(actionGate: gate);
      final phase = stop
          ? ConnectionPhase.connected
          : ConnectionPhase.disconnected;
      coordinator.state.value = ConnectionView(phase: phase);
      final controller = ConnectController(
        database: coordinator.db,
        coordinator: coordinator,
      );
      addTearDown(controller.close);
      addTearDown(coordinator.dispose);
      addTearDown(coordinator.db.close);
      await tester.pumpWidget(_testApp(_connectionScreen(controller)));
      await tester.tap(
        find.widgetWithText(FilledButton, stop ? 'Disconnect' : 'Connect'),
      );
      await tester.pump();
      gate.completeError(const ConnectionHostException('runtimeUnavailable'));
      await tester.pumpAndSettle();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(coordinator.state.value.phase, phase);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('an acknowledged connecting phase still allows cancellation', (
    tester,
  ) async {
    final gate = Completer<void>();
    final coordinator = _Coordinator(actionGate: gate);
    coordinator.state.value = const ConnectionView();
    final controller = ConnectController(
      database: coordinator.db,
      coordinator: coordinator,
    );
    addTearDown(controller.close);
    addTearDown(coordinator.dispose);
    addTearDown(coordinator.db.close);
    await tester.pumpWidget(_testApp(_connectionScreen(controller)));
    try {
      await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
      await tester.pump();
      coordinator.state.value = const ConnectionView(
        phase: ConnectionPhase.preparing,
      );
      await tester.pump();
      final cancel = find.widgetWithText(FilledButton, 'Cancel');
      expect(tester.widget<FilledButton>(cancel).onPressed, isNotNull);
      await tester.tap(cancel);
      expect(coordinator.cancelCount, 1);
      expect(coordinator.connectCount, 1);
      expect(coordinator.disconnectCount, 0);
    } finally {
      coordinator.state.value = const ConnectionView();
      gate.complete();
      await tester.pumpAndSettle();
    }
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  for (final settingsAction in ['cancel', 'open', 'failed', 'throws']) {
    testWidgets(
      'pending system approval retry gives actionable guidance: $settingsAction',
      (tester) async {
        final permission = PlatformPermissionResult(
          kind: PlatformPermissionKind.macosSystemExtension,
          state: PlatformPermissionState.awaitingUserApproval,
        );
        final coordinator = _Coordinator();
        coordinator.state.value = ConnectionView(
          issue: 'permissionRequired',
          permission: permission,
        );
        var requests = 0;
        final controller = ConnectController(
          database: coordinator.db,
          coordinator: coordinator,
          requestPermission: () async {
            requests++;
            return permission;
          },
        );
        addTearDown(controller.close);
        addTearDown(coordinator.dispose);
        addTearDown(coordinator.db.close);
        const channel = MethodChannel('plugins.flutter.io/url_launcher');
        final messenger = tester.binding.defaultBinaryMessenger;
        final opened = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          opened.add((call.arguments as Map)['url'] as String);
          if (settingsAction == 'throws') {
            throw PlatformException(
              code: 'open_failed',
              message: 'Settings launch failed',
            );
          }
          return settingsAction == 'open';
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await tester.pumpWidget(_testApp(_connectionScreen(controller)));

        await tester.tap(find.widgetWithText(FilledButton, 'Try again'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(requests, 1);
        expect(coordinator.connectCount, 0);
        expect(find.byType(ShadDialog), findsOneWidget);
        expect(find.text('Open system settings'), findsOneWidget);
        final l = AppLocalizations.of(tester.element(find.byType(ShadDialog)))!;
        expect(find.text(l.systemExtensionApprovalHint), findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
        expect(find.byType(ShadDialog), findsOneWidget);

        await tester.tap(
          find.text(
            settingsAction == 'cancel' ? 'Cancel' : 'Open system settings',
          ),
        );
        await tester.pumpAndSettle();
        expect(controller.pendingChange, isNull);
        expect(coordinator.connectCount, 0);
        expect(
          opened,
          settingsAction == 'cancel' ? isEmpty : ['x-apple.systempreferences:'],
        );
        if (settingsAction == 'failed') {
          expect(
            find.textContaining(
              'The system settings page could not be opened.',
            ),
            findsOneWidget,
          );
        } else if (settingsAction == 'throws') {
          expect(find.textContaining('Settings launch failed'), findsOneWidget);
        } else {
          expect(find.byType(ShadToast), findsNothing);
        }
        expect(tester.takeException(), isNull);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets('approved permission retry continues connecting', (tester) async {
    final coordinator = _Coordinator();
    coordinator.state.value = ConnectionView(
      issue: 'permissionRequired',
      permission: PlatformPermissionResult(
        kind: PlatformPermissionKind.macosSystemExtension,
        state: PlatformPermissionState.awaitingUserApproval,
      ),
    );
    var requests = 0;
    final controller = ConnectController(
      database: coordinator.db,
      coordinator: coordinator,
      requestPermission: () async {
        requests++;
        return PlatformPermissionResult(
          kind: PlatformPermissionKind.appleVpn,
          state: PlatformPermissionState.granted,
        );
      },
    );
    addTearDown(controller.close);
    addTearDown(coordinator.dispose);
    addTearDown(coordinator.db.close);
    await tester.pumpWidget(_testApp(_connectionScreen(controller)));
    await tester.tap(find.widgetWithText(FilledButton, 'Try again'));
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(coordinator.connectCount, 1);
    expect(controller.pendingChange, isNull);
    expect(find.byType(ShadDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed activation preserves its diagnostic without connecting', (
    tester,
  ) async {
    final coordinator = _Coordinator();
    coordinator.state.value = ConnectionView(
      issue: 'permissionRequired',
      permission: PlatformPermissionResult(
        kind: PlatformPermissionKind.macosSystemExtension,
        state: PlatformPermissionState.awaitingUserApproval,
      ),
    );
    final controller = ConnectController(
      database: coordinator.db,
      coordinator: coordinator,
      requestPermission: () async => PlatformPermissionResult(
        kind: PlatformPermissionKind.macosSystemExtension,
        state: PlatformPermissionState.failed,
        message: 'Activation failed: fixture diagnostic',
      ),
    );
    addTearDown(controller.close);
    addTearDown(coordinator.dispose);
    addTearDown(coordinator.db.close);
    await tester.pumpWidget(_testApp(_connectionScreen(controller)));
    await tester.tap(find.widgetWithText(FilledButton, 'Try again'));
    await tester.pumpAndSettle();
    expect(coordinator.connectCount, 0);
    expect(controller.pendingChange, isNull);
    expect(find.byType(ShadDialog), findsNothing);
    expect(
      find.textContaining('Activation failed: fixture diagnostic'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets('a native stop failure still uses the disconnect action', (
    tester,
  ) async {
    final coordinator = _Coordinator();
    final controller = ConnectController(
      database: coordinator.db,
      coordinator: coordinator,
    );
    addTearDown(controller.close);
    addTearDown(coordinator.dispose);
    addTearDown(coordinator.db.close);
    coordinator.state.value = ConnectionView(
      phase: ConnectionPhase.failed,
      issue: 'stopFailed',
    );
    await tester.pumpWidget(
      _testApp(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => controller.connectionAction(context),
            child: const Text('connection-action'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('connection-action'));
    await tester.pumpAndSettle();

    expect(coordinator.disconnectCount, 1);
    expect(coordinator.connectCount, 0);
  });
}

/// Exercises the controller's result handling; native transaction
/// behavior is covered by service/connect/coordinator_test.dart.
class _Coordinator extends ConnectionCoordinator {
  _Coordinator({this.fail = false, this.actionGate})
    : super(database: AppDatabase.forTesting(NativeDatabase.memory())) {
    state.value = const ConnectionView(phase: ConnectionPhase.connected);
  }
  final bool fail;
  final Completer<void>? actionGate;
  int applyCount = 0;
  int connectCount = 0;
  int disconnectCount = 0;
  int cancelCount = 0;
  ConnectionConfiguration? applied;
  bool? reconnectAllowed;

  @override
  void cancel() {
    cancelCount++;
    super.cancel();
  }

  @override
  Future<void> connect() async {
    connectCount++;
    await actionGate?.future;
  }

  @override
  Future<void> disconnect() async {
    disconnectCount++;
    await actionGate?.future;
  }

  ConnectionConfiguration saved = ConnectionConfiguration(
    connection: ConnectionSettings(
      expert: true,
      rawId: 9,
      selection: const ServerSelection.server(99),
    ),
  );

  @override
  Future<ConnectionConfiguration> get configuration async => saved;

  @override
  Future<void> apply(
    ConnectionConfiguration next, {
    bool connect = false,
    bool disconnect = false,
    bool affectsRuntime = true,
    bool allowReconnect = true,
    String? expectedConfiguration,
    WindowsUplinkChange? windowsUplinkChange,
    Future<void> Function()? writeAssets,
    Future<void> Function()? validateAssets,
    ConfigurationImportDraft? imported,
    PrepareConnection? prepare,
  }) async {
    applyCount++;
    applied = next;
    reconnectAllowed = allowReconnect;
    if (fail) {
      state.value = const ConnectionView(
        phase: ConnectionPhase.connected,
        issue: 'changeFailed',
      );
      throw StateError('Previous settings restored');
    }
    saved = ConnectionConfiguration(
      connection: ConnectionSettings.fromJson({
        ...next.connection.toJson(),
        'selection': const ServerSelection.automatic().toJson(),
      }),
      policy: next.policy,
    );
    state.value = const ConnectionView(
      phase: ConnectionPhase.connected,
      issue: 'selectionReset',
    );
  }
}

Widget _connectionScreen(ConnectController controller) => ShadTheme(
  data: AppTheme.shad(Brightness.light),
  child: ShadToaster(
    child: Scaffold(
      body: BlocBuilder<ConnectController, ConnectPageState>(
        bloc: controller,
        buildWhen: (previous, next) => !previous.sameContentAs(next),
        builder: (context, state) => ConnectView(
          view: state.connectionView,
          pendingChange: state.pendingChange,
          hasServers: true,
          expert: false,
          raws: const [],
          activeRawId: null,
          location: 'Automatic selection',
          method: 'Smart Routing',
          onConnection: () => controller.connectionAction(context),
          onAddServers: () {},
          onServer: () {},
          onMethod: () {},
        ),
      ),
    ),
  ),
);

Widget _testApp(Widget home) => MaterialApp(
  theme: AppTheme.light,
  locale: const Locale('en'),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: AppLocalePolicy.localizationsDelegates,
  builder: (context, child) =>
      ShadTheme(data: AppTheme.shad(Brightness.light), child: child!),
  home: home,
);

ConnectionRuntime _runtime({
  bool expert = false,
  ResolvedProfile? profile,
  ServerSelection? selection,
  RuntimeSelectionFallback? selectionFallback,
}) {
  final configuration = ConnectionConfiguration(
    connection: ConnectionSettings(
      expert: expert,
      selection:
          selection ??
          (profile == null
              ? const ServerSelection.automatic()
              : ServerSelection.server(profile.id)),
    ),
  );
  ResolvedServer server(int id, String name) => ResolvedServer(
    id: id,
    sourceId: 0,
    outbound: {'protocol': 'freedom', 'tag': name},
  );
  final invoke = LibXrayInvokeRequest(
    method: LibXrayMethod.runXray,
    payload: RunXrayRequest('{}').toJson(),
  );
  return ConnectionRuntime.create(
    configuration: configuration,
    selectionFallback: selectionFallback,
    compiled: CompiledConnection(
      xrayJson: '{}',
      entries: profile == null
          ? [server(1, 'Singapore 03'), server(2, 'Japan 02')]
          : const [],
      finalExit: profile == null ? server(3, 'United States 01') : null,
      profile: profile,
      nodeTags: {},
    ),
    platform: ConnectionPlatform.android,
    request: StartVpnRequest(
      configuration.policy.toTun(ConnectionPlatform.android),
      null,
      '18003',
      jsonEncode(invoke.toJson()),
    ),
  );
}

class _CatalogController {
  final Future<void> Function() initialize;
  final Future<void> Function() close;
  final Stream<ServerCatalog> stream;
  final ServerCatalog Function() read;
  const _CatalogController(this.initialize, this.close, this.stream, this.read);
  List<CoreConfigData> get servers => read().servers;
  List<SubscriptionData> get sources => read().sources;
}

List<_CatalogController> _catalogControllers(
  AppDatabase db,
  ConnectionCoordinator coordinator,
) {
  final connect = ConnectController(database: db, coordinator: coordinator);
  final servers = ServersController(database: db, coordinator: coordinator);
  final exit = ServerExitPickerController(
    const ServerExitPickerParams(),
    database: db,
    coordinator: coordinator,
  );
  return [
    _CatalogController(
      connect.initialize,
      connect.close,
      connect.stream.map((state) => state.catalog),
      () => connect.catalog,
    ),
    _CatalogController(
      servers.initialize,
      servers.close,
      servers.stream.map((state) => state.catalog),
      () => servers.catalog,
    ),
    _CatalogController(
      exit.initialize,
      exit.close,
      exit.stream.map((state) => state.catalog),
      () => exit.catalog,
    ),
  ];
}
