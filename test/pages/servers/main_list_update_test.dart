import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/db/database/constants.dart';
import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/db/database/enum.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/core/pigeon/model.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/servers/controller.dart';
import 'package:onexray/pages/servers/view.dart';
import 'package:onexray/pages/theme/theme.dart';
import 'package:onexray/service/connect/compiler.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/connect/runtime.dart';
import 'package:onexray/service/connect/runtime_host.dart';
import 'package:onexray/service/connect/settings.dart';
import 'package:onexray/service/servers/outbound/state_db.dart';
import 'package:onexray/service/servers/subscription/model.dart';
import 'package:onexray/service/servers/subscription/service.dart';
import 'package:onexray/service/settings/language/locale.dart';
import 'package:onexray/service/shared/event_bus/service.dart';
import 'package:onexray/service/shared/ping/service.dart';
import 'package:shadcn_ui/shadcn_ui.dart'
    show ShadButton, ShadOption, ShadTheme, ShadToaster;
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'fixtures/server_test_router.dart';

void main() {
  late AppDatabase db;
  late ConnectionCoordinator coordinator;
  late SubscriptionService subscriptions;
  late ServersController controller;
  late ScrollController scroll;
  GoRouter? router;
  late int firstSourceId;
  late int secondSourceId;
  late int firstNodeId;
  late List<String> loadedUrls;
  bool requireHwidOnAlpha = false;
  Completer<void>? gate;
  var vpnStatus = VpnStatus.disconnected;
  ConnectionRuntime? activeRuntime;
  var vpnStarts = 0;
  var vpnStops = 0;

  ConnectionRuntime makeRuntime(int nodeId, int sourceId, String name) =>
      ConnectionRuntime.create(
        configuration: ConnectionConfiguration(
          connection: ConnectionSettings(
            selection: ServerSelection.source(sourceId),
          ),
        ),
        compiled: CompiledConnection(
          xrayJson: '{}',
          entries: [
            ResolvedServer(
              id: nodeId,
              sourceId: sourceId,
              outbound: {'tag': name, 'protocol': 'vless'},
            ),
          ],
          finalExit: null,
          nodeTags: const {},
        ),
        platform: ConnectionPlatform.windows,
        request: StartVpnRequest(
          null,
          null,
          null,
          jsonEncode({'xrayJson': '{}'}),
        ),
      );

  setUp(() async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    final bus = AppEventBus();
    addTearDown(bus.close);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    vpnStatus = VpnStatus.disconnected;
    activeRuntime = null;
    vpnStarts = 0;
    vpnStops = 0;
    coordinator = ConnectionCoordinator(
      database: db,
      readRuntime: () async => activeRuntime,
      inspect: (runtime, {observedStatus}) async =>
          HostConnection(vpnStatus, runtime: activeRuntime ?? runtime),
      probe: (_) async => null,
      startupProbeDelay: Duration.zero,
      disposeStatus: () {},
      prepare: (config, _) async =>
          makeRuntime(999, firstSourceId, 'Restarted node'),
      start: (runtime) async {
        vpnStarts++;
        vpnStatus = VpnStatus.connected;
        activeRuntime = runtime;
        return HostConnection(vpnStatus, runtime: activeRuntime);
      },
      stop: () async {
        vpnStops++;
        vpnStatus = VpnStatus.disconnected;
        activeRuntime = null;
        return const HostConnection(VpnStatus.disconnected);
      },
    );
    await coordinator.initialize(observe: false, registerReferences: false);

    firstSourceId = await db.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: 'Alpha sub',
        url: 'https://example.test/alpha',
        timestamp: DateTime(2026, 12, 1),
      ),
    );
    secondSourceId = await db.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: 'Beta sub',
        url: 'https://example.test/beta',
        timestamp: DateTime(2026, 12, 1),
      ),
    );
    firstNodeId = await db.coreConfigDao.insertAssetRow(
      outboundCompanion({'tag': 'Alpha node', 'protocol': 'vless'})
          .copyWith(subId: Value(firstSourceId)),
    );
    await db.coreConfigDao.insertAssetRow(
      outboundCompanion({'tag': 'Beta node', 'protocol': 'vless'})
          .copyWith(subId: Value(secondSourceId)),
    );
    await db.coreConfigDao.insertAssetRow(
      outboundCompanion({'tag': 'Manual node', 'protocol': 'vless'})
          .copyWith(subId: const Value(0)),
    );
    final graph = base64Encode(
      utf8.encode('{"outbounds":[{"tag":"direct","protocol":"freedom"}]}'),
    );
    await db.coreConfigDao.insertAssetRow(
      CoreConfigCompanion.insert(
        name: 'Raw config',
        type: CoreConfigType.raw.name,
        tags: '',
        data: Value(graph),
        delay: PingDelayConstants.unknown,
        subId: 0,
      ),
    );

    loadedUrls = [];
    requireHwidOnAlpha = false;
    gate = null;
    subscriptions = SubscriptionService.forTesting(
      database: db,
      schedulePing: (_) {},
      readReferences: coordinator.readReferences,
      loadRows: (input) async {
        loadedUrls.add(input.url);
        if (gate != null) await gate!.future;
        if (requireHwidOnAlpha &&
            input.url == 'https://example.test/alpha' &&
            !input.hwidEnabled) {
          return const SubscriptionLoadResult(
            status: SubscriptionUpdateResult.hwidRequired,
          );
        }
        return SubscriptionLoadResult(
          status: SubscriptionUpdateResult.success,
          rows: [
            outboundCompanion({
              'tag': '${input.name} refreshed',
              'protocol': 'vless',
            }),
          ],
        );
      },
    );
    controller = ServersController(
      database: db,
      coordinator: coordinator,
      ping: PingService.forTesting(
        database: db,
        automaticEnabled: false,
        runBatch: (_, _) async => [],
      ),
      subscriptions: subscriptions,
    );
    scroll = ScrollController();
  });

  tearDown(() async {
    router?.dispose();
    scroll.dispose();
    await controller.close();
    coordinator.dispose();
    await db.close();
  });

  Future<AppLocalizations> open(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1160, 1000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    router = serverTestRouter(
      home: (_) => Scaffold(
        body: BlocBuilder<ServersController, ServersPageState>(
          bloc: controller,
          builder: (_, _) =>
              ServerBrowser(controller: controller, scroll: scroll),
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: router,
        theme: AppTheme.light,
        locale: const Locale('en'),
        localizationsDelegates: AppLocalePolicy.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (_, child) => ShadTheme(
          data: AppTheme.shad(Brightness.light),
          child: ShadToaster(child: child!),
        ),
      ),
    );
    await controller.initialize();
    await tester.pumpAndSettle();
    return AppLocalizations.of(tester.element(find.byType(ServerBrowser)))!;
  }

  Future<void> selectSourceFilter(
    WidgetTester tester,
    int currentValue,
    int nextValue,
  ) async {
    await tester.tap(
      find.byKey(ValueKey(('server-source-filter', currentValue))),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is ShadOption<int> && widget.value == nextValue,
      ),
    );
    await tester.pumpAndSettle();
  }

  final updateButton = find.byKey(const ValueKey('server-update-source'));
  final testButton = find.byKey(const ValueKey('server-test-visible'));
  final subsUpdateAll = find.byKey(const ValueKey('subscriptions-update-all'));

  testWidgets(
    'Nodes toolbar updates all sources, a filtered subscription, and hides for manual additions',
    (tester) async {
      final l = await open(tester);

      // Default "All sources" shows Update all next to Test servers.
      expect(updateButton, findsOneWidget);
      expect(testButton, findsOneWidget);
      expect(
        find.descendant(
          of: updateButton,
          matching: find.text(l.prototypeUpdateAll),
        ),
        findsOneWidget,
      );

      // Tapping Update all refreshes both subscriptions without switching tabs.
      gate = Completer<void>();
      await tester.tap(updateButton);
      await tester.pump();
      expect(controller.refreshingAllSources, isTrue);
      expect(tester.widget<OutlinedButton>(updateButton).onPressed, isNull);
      gate!.complete();
      gate = null;
      await tester.pumpAndSettle();
      expect(loadedUrls, [
        'https://example.test/alpha',
        'https://example.test/beta',
      ]);
      expect(find.text('Alpha sub refreshed'), findsOneWidget);
      expect(find.text('Beta sub refreshed'), findsOneWidget);

      // Filtering to a single subscription switches button to Check for updates.
      loadedUrls.clear();
      await selectSourceFilter(tester, -1, firstSourceId);
      expect(
        find.descendant(
          of: updateButton,
          matching: find.text(l.prototypeCheckForUpdates),
        ),
        findsOneWidget,
      );
      await tester.tap(updateButton);
      await tester.pumpAndSettle();
      expect(loadedUrls, ['https://example.test/alpha']);

      // Filtering to Manual additions hides the subscription update button.
      await selectSourceFilter(tester, firstSourceId, 0);
      expect(updateButton, findsNothing);

      // Switching back to All sources restores Update all.
      await selectSourceFilter(tester, 0, -1);
      expect(updateButton, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Subscriptions tab exposes Update all at the top', (
    tester,
  ) async {
    final l = await open(tester);
    await tester.tap(find.text(l.prototypeSubscriptions));
    await tester.pumpAndSettle();

    expect(subsUpdateAll, findsOneWidget);
    await tester.tap(subsUpdateAll);
    await tester.pumpAndSettle();
    expect(loadedUrls, [
      'https://example.test/alpha',
      'https://example.test/beta',
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'prompts to restart VPN once when refreshed subscription owns the running node',
    (tester) async {
      vpnStatus = VpnStatus.connected;
      activeRuntime = makeRuntime(firstNodeId, firstSourceId, 'Alpha node');
      await coordinator.refresh();
      final l = await open(tester);

      // Refreshing an unrelated subscription does not prompt.
      await selectSourceFilter(tester, -1, secondSourceId);
      await tester.tap(updateButton);
      await tester.pumpAndSettle();
      expect(find.text(l.subscriptionRefreshRestartTitle), findsNothing);
      expect(vpnStops, 0);
      expect(vpnStarts, 0);

      // Refreshing the running subscription prompts; choosing "Not now" keeps VPN running.
      await selectSourceFilter(tester, secondSourceId, firstSourceId);
      await tester.tap(updateButton);
      await tester.pumpAndSettle();
      expect(find.text(l.subscriptionRefreshRestartTitle), findsOneWidget);
      await tester.tap(find.text(l.subscriptionRefreshRestartLater));
      await tester.pumpAndSettle();
      expect(vpnStops, 0);
      expect(vpnStarts, 0);

      // Batch "Update all" shows one prompt and restarts VPN when confirmed.
      await selectSourceFilter(tester, firstSourceId, -1);
      await tester.tap(updateButton);
      await tester.pumpAndSettle();
      expect(find.text(l.subscriptionRefreshRestartTitle), findsOneWidget);
      final restarted = Completer<void>();
      void onConnectionChanged() {
        if (!restarted.isCompleted &&
            coordinator.state.value.phase == ConnectionPhase.connected &&
            coordinator.state.value.runtime?.entries.any(
                  (entry) => entry.id == 999,
                ) ==
                true) {
          restarted.complete();
        }
      }

      coordinator.state.addListener(onConnectionChanged);
      addTearDown(() => coordinator.state.removeListener(onConnectionChanged));
      await tester.tap(find.text(l.subscriptionRefreshRestartConfirm));
      for (var i = 0; i < 50 && !restarted.isCompleted; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
      await tester.pumpAndSettle();
      expect(restarted.isCompleted, isTrue);
      expect(find.text(l.subscriptionRefreshRestartTitle), findsNothing);
      expect(coordinator.state.value.error, isNull);
      expect(coordinator.state.value.issue, isNull);
      expect(vpnStops, 1);
      expect(vpnStarts, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'single and batch subscription refresh prompt to enable HWID and handle Deny vs Allow',
    (tester) async {
      requireHwidOnAlpha = true;
      final l = await open(tester);

      // Single-source update shows HWID prompt; denying cancels cleanly without an error dialog.
      await selectSourceFilter(tester, -1, firstSourceId);
      await tester.tap(updateButton);
      // The toolbar update button shows a spinner while the dialog is open.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(l.subscriptionHwidPromptTitle), findsOneWidget);
      expect(
        find.text(l.subscriptionHwidPromptMessage('Alpha sub')),
        findsOneWidget,
      );
      await tester.tap(
        find.widgetWithText(ShadButton, l.subscriptionHwidPromptDeny),
      );
      await tester.pumpAndSettle();
      expect(find.text(l.subscriptionHwidRequired), findsNothing);
      expect(
        (await db.subscriptionDao.searchRow(firstSourceId))!.hwidEnabled,
        isFalse,
      );

      // Batch "Update all" prompts for Alpha sub; allowing enables HWID and refreshes both.
      await selectSourceFilter(tester, firstSourceId, -1);
      await tester.tap(updateButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(l.subscriptionHwidPromptTitle), findsOneWidget);
      await tester.tap(
        find.widgetWithText(ShadButton, l.subscriptionHwidPromptAllow),
      );
      await tester.pumpAndSettle();
      final savedAlpha = (await db.subscriptionDao.searchRow(firstSourceId))!;
      expect(savedAlpha.hwidEnabled, isTrue);
      expect(savedAlpha.hwid, isNotNull);
      expect(find.text('Alpha sub refreshed'), findsOneWidget);
      expect(find.text('Beta sub refreshed'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
