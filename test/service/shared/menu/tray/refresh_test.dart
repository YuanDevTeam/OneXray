import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/ffi/windows/mode.dart';
import 'package:onexray/core/tools/platform.dart';
import 'package:onexray/core/pigeon/model.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/connect/compiler.dart';
import 'package:onexray/service/connect/runtime.dart';
import 'package:onexray/service/connect/settings.dart';
import 'package:onexray/service/advanced/platform_policy.dart';
import 'package:onexray/service/servers/outbound/state_db.dart';
import 'package:onexray/service/servers/subscription/model.dart';
import 'package:onexray/service/servers/subscription/service.dart';
import 'package:onexray/service/settings/language/service.dart';
import 'package:onexray/service/shared/event_bus/service.dart';
import 'package:onexray/service/shared/menu/tray/service.dart';
import 'package:onexray/service/shared/menu/tray/entry.dart';
import 'package:onexray/service/shared/menu/tray/platform.dart';

Iterable<TrayMenuEntry> _items(List<TrayMenuEntry> entries) sync* {
  for (final entry in entries) {
    yield entry;
    if (entry.children case final children?) yield* _items(children);
  }
}

final class _FakeTrayPlatform implements TrayPlatform {
  _FakeTrayPlatform({
    required this.calls,
    required this.menus,
    required this.beforeIcon,
    required this.popup,
  });

  final List<MethodCall> calls;
  final List<List<TrayMenuEntry>> menus;
  final Future<void> Function() beforeIcon;
  final Future<void> Function() popup;
  late void Function() _onClick;
  late void Function(bool) _onMenuVisibility;
  late void Function(TrayMenuEntry) _onSelect;

  @override
  void init({
    required void Function() onClick,
    required void Function(bool) onMenuVisibility,
  }) {
    _onClick = onClick;
    _onMenuVisibility = onMenuVisibility;
    calls.add(const MethodCall('setToolTip', {'toolTip': 'OneXray'}));
    if (AppPlatform.isMacOS) {
      calls.add(const MethodCall('setTitle', {'title': ''}));
    }
  }

  void click() => _onClick();
  void select(TrayMenuEntry entry) => _onSelect(entry);

  @override
  Future<void> setIcon(String path) async {
    calls.add(MethodCall('setIcon', {'path': path}));
    await beforeIcon();
  }

  @override
  void setMenu(
    List<TrayMenuEntry> entries,
    void Function(TrayMenuEntry) onSelect,
  ) {
    calls.add(const MethodCall('setContextMenu'));
    menus.add(List.unmodifiable(entries));
    _onSelect = onSelect;
  }

  @override
  Future<void> openMenu() async {
    _onMenuVisibility(true);
    try {
      await popup();
    } finally {
      _onMenuVisibility(false);
    }
  }

  @override
  void dispose() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _FakeTrayPlatform platform;
  late AppDatabase db;
  late TrayService tray;
  late ConnectionCoordinator coordinator;
  late Completer<void> popupClosed;
  Completer<void>? iconReady;
  final menus = <List<TrayMenuEntry>>[];
  final calls = <MethodCall>[];
  final choices = <Map<String, dynamic>>[];
  var popups = 0;
  var connections = 0;

  Future<void> click(TrayMenuEntry entry) async {
    platform.select(entry);
    await pumpEventQueue();
  }

  setUp(() async {
    menus.clear();
    calls.clear();
    choices.clear();
    popups = 0;
    connections = 0;
    iconReady = null;
    popupClosed = Completer<void>();
    final bus = AppEventBus();
    addTearDown(bus.close);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    coordinator = ConnectionCoordinator(database: db, disposeStatus: () {});
    addTearDown(coordinator.dispose);
    platform = _FakeTrayPlatform(
      calls: calls,
      menus: menus,
      beforeIcon: () async => await iconReady?.future,
      popup: () async {
        popups++;
        await popupClosed.future;
      },
    );
    tray =
        TrayService.forTesting(
            database: db,
            coordinator: coordinator,
            platform: platform,
            connect: () async => connections++,
            notify: (_) async => fail('No notification is expected'),
            showMainWindow: () async => fail('No window is needed'),
          )
          ..onConfigurationChange = (values, _, validate) async {
            await validate();
            choices.add(values);
          };
    addTearDown(() async {
      tray.dispose();
      if (iconReady != null && !iconReady!.isCompleted) iconReady!.complete();
      if (!popupClosed.isCompleted) popupClosed.complete();
      await pumpEventQueue();
    });
    tray.init();
    await pumpEventQueue();
    await tray.refreshTrayManager();
  });

  test(
    'proxy tray uses generic connection actions while retaining menu keys',
    () async {
      final l = appLocalizationsNoContext();
      await db.connectionConfigDao.commit(
        configurationJson: ConnectionConfiguration(
          policy: PlatformPolicy.fromJson({'captureMode': 'proxy'}),
        ).encode(),
      );
      await pumpEventQueue();
      await tray.refreshTrayManager();
      final start = _items(menus.last)
          .singleWhere((item) => item.key == 'startVpn');
      expect(start.label, l.prototypeConnect);
      expect(
        _items(menus.last).singleWhere((item) => item.key == 'quitApp').label,
        l.menuBarQuitApp,
      );
      expect(
        _items(menus.last).any((item) => item.key == 'quitAndStopVpn'),
        false,
      );
      expect(
        _items(menus.last)
            .singleWhere((item) => item.key == 'traffic:allVpn')
            .label,
        l.desktopAllViaProxy,
      );
      await click(start);
      expect(connections, 1);

      coordinator.state.value = ConnectionView(
        phase: ConnectionPhase.failed,
        runtime: _captureRuntime(true),
        issue: 'stopFailed',
      );
      await pumpEventQueue();
      await tray.refreshTrayManager();
      expect(
        _items(menus.last).singleWhere((item) => item.key == 'stopVpn').label,
        l.prototypeDisconnect,
      );
      expect(
        _items(menus.last).any((item) => item.key == 'quitAndStopVpn'),
        false,
      );

      // The actual TUN snapshot takes priority over a later proxy preference.
      coordinator.state.value = ConnectionView(
        phase: ConnectionPhase.connected,
        runtime: _captureRuntime(false),
      );
      await pumpEventQueue();
      await tray.refreshTrayManager();
      expect(
        _items(menus.last).singleWhere((item) => item.key == 'stopVpn').label,
        l.menuBarStopVpn,
      );
    },
  );

  test('tray selects stopped and running icon paths', () async {
    final stopped = AppPlatform.isWindows
        ? 'assets/icon/tray_not_running.ico'
        : AppPlatform.isMacOS
        ? 'assets/icon/macos/tray_not_running.png'
        : 'assets/icon/tray_not_running.png';
    final running = AppPlatform.isWindows
        ? 'assets/icon/tray_running.ico'
        : AppPlatform.isMacOS
        ? 'assets/icon/macos/tray_running.png'
        : 'assets/icon/tray_running.png';
    Iterable<String> iconPaths() => calls
        .where((call) => call.method == 'setIcon')
        .map((call) => call.arguments['path'] as String);

    expect(iconPaths(), [stopped]);

    coordinator.state.value = const ConnectionView(
      phase: ConnectionPhase.connected,
    );
    await pumpEventQueue();
    await tray.refreshTrayManager();
    expect(iconPaths(), [stopped, running]);

    coordinator.state.value = const ConnectionView(
      phase: ConnectionPhase.disconnected,
    );
    await pumpEventQueue();
    await tray.refreshTrayManager();
    expect(iconPaths(), [stopped, running, stopped]);
  });

  test('tray stays icon-only and ignores traffic-only updates', () async {
    final keys = _items(menus.last).map((item) => item.key).toSet();
    expect(keys, contains('quitApp'));
    expect(
      keys.contains('quitAndStopVpn'),
      AppPlatform.isMacOS ||
          (AppPlatform.isWindows && windowsBuildMode == WindowsMode.msix),
    );
    expect(calls.where((call) => call.method == 'setIcon'), hasLength(1));
    int visualCalls() => calls
        .where(
          (call) =>
              call.method == 'setIcon' ||
              call.method == 'setTitle' ||
              call.method == 'setToolTip',
        )
        .length;
    final initialVisualCalls = visualCalls();
    await tray.refreshTrayManager();
    expect(visualCalls(), initialVisualCalls);

    coordinator.state.value = const ConnectionView(
      phase: ConnectionPhase.connected,
      metricsAvailable: true,
      downloadSpeed: 1024,
      uploadSpeed: 2048,
    );
    await pumpEventQueue();
    final titles = calls.where((call) => call.method == 'setTitle');
    expect(titles, AppPlatform.isMacOS ? isNotEmpty : isEmpty);
    expect(titles.map((call) => call.arguments['title']), everyElement(''));
    expect(
      calls
          .where((call) => call.method == 'setToolTip')
          .map((call) => call.arguments['toolTip']),
      everyElement('OneXray'),
    );
    expect(_items(menus.last).any((item) => item.key == 'stopVpn'), isTrue);
    expect(calls.where((call) => call.method == 'setIcon'), hasLength(2));
    expect(titles, AppPlatform.isMacOS ? hasLength(1) : isEmpty);

    final published = calls.length;
    coordinator.state.value = const ConnectionView(
      phase: ConnectionPhase.connected,
      metricsAvailable: true,
      downloadSpeed: 987654,
      uploadSpeed: 123456,
    );
    await pumpEventQueue();
    expect(calls, hasLength(published));
  });

  test(
    'open menu keeps its actions while background updates queue a new menu',
    () async {
      final sourceId = await db.subscriptionDao.insertRow(
        SubscriptionCompanion.insert(
          name: 'Provider',
          url: 'https://example.com/sub',
          timestamp: DateTime(2026),
        ),
      );
      await pumpEventQueue();
      final oldMenu = menus.last;
      final published = menus.length;
      final start = _items(oldMenu)
          .singleWhere((item) => item.key == 'startVpn');
      final automatic = _items(oldMenu)
          .singleWhere((item) => item.key == 'automatic');
      platform.click();
      await pumpEventQueue();
      expect(popups, 1);

      final source = (await db.subscriptionDao.searchRow(sourceId))!;
      await db.subscriptionDao.updateRow(
        source.copyWith(name: 'Renamed provider'),
      );
      await pumpEventQueue();
      await tray.refreshTrayManager();
      await tray.refreshTrayManager();
      expect(menus.length, published);
      await click(start);
      await click(automatic);
      expect(connections, 1);
      expect(choices, hasLength(1));
      expect(menus.length, published);

      popupClosed.complete();
      await pumpEventQueue();
      expect(menus.length, published + 1);
      expect(
        _items(menus.last)
            .singleWhere((item) => item.key == 'source:$sourceId')
            .label,
        'Renamed provider',
      );
      final newStart = _items(menus.last)
          .singleWhere((item) => item.key == 'startVpn');
      await click(newStart);
      expect(connections, 2);
    },
  );
  test('data prefix refresh waits for an open menu to close', () async {
    final ids = <int>[];
    for (var i = 0; i < 12; i++) {
      ids.add(
        await db.subscriptionDao.insertRow(
          SubscriptionCompanion.insert(
            name: 'Provider ${12 - i}',
            url: 'https://example.com/$i',
            timestamp: DateTime(2026),
          ),
        ),
      );
    }
    await pumpEventQueue();
    Iterable<String?> sourceKeys(List<TrayMenuEntry> menu, String prefix) =>
        _items(menu)
            .map((item) => item.key)
            .where((key) => key is String && key.startsWith(prefix));
    final oldMenu = menus.last;
    final published = menus.length;
    for (final prefix in ['source:', 'updateSubscription:']) {
      expect(sourceKeys(oldMenu, prefix), [
        for (final id in ids.sublist(0, 10)) '$prefix$id',
      ]);
    }
    expect(await db.subscriptionDao.allRows, hasLength(12));
    final choice = _items(oldMenu)
        .singleWhere((item) => item.key == 'source:${ids[9]}');
    platform.click();
    await pumpEventQueue();
    expect(popups, 1);

    await db.subscriptionDao.deleteRow(ids.first);
    await pumpEventQueue();
    await tray.refreshTrayManager();
    expect(menus, hasLength(published));
    await click(choice);
    expect(choices.single, {
      'expert': false,
      'selection': {'kind': 'source', 'id': ids[9]},
    });
    expect(menus, hasLength(published));

    popupClosed.complete();
    await pumpEventQueue();
    expect(menus, hasLength(published + 1));
    for (final prefix in ['source:', 'updateSubscription:']) {
      expect(sourceKeys(menus.last, prefix), [
        for (final id in ids.sublist(1, 11)) '$prefix$id',
      ]);
    }
    expect(await db.subscriptionDao.allRows, hasLength(11));
  });

  test(
    'opening waits for an in-flight publish and queues later refreshes',
    () async {
      iconReady = Completer<void>();
      coordinator.state.value = const ConnectionView(
        phase: ConnectionPhase.connected,
      );
      final refresh = tray.refreshTrayManager();
      platform.click();
      await pumpEventQueue();
      expect(popups, 0);
      await tray.refreshTrayManager();
      iconReady!.complete();
      await refresh;
      await pumpEventQueue();
      expect(popups, 1);
      final published = menus.length;
      await tray.refreshTrayManager();
      expect(menus.length, published);
      popupClosed.complete();
      await pumpEventQueue();
      expect(menus.length, published + 1);
    },
  );

  test('popup failure releases queued refreshes', () async {
    platform.click();
    await pumpEventQueue();
    final published = menus.length;
    await tray.refreshTrayManager();
    popupClosed.completeError(PlatformException(code: 'popup-failed'));
    await pumpEventQueue();
    expect(menus.length, published + 1);
    await tray.refreshTrayManager();
    expect(menus.length, published + 2);
  });

  test('disposing the tray cancels an in-flight menu publication', () async {
    iconReady = Completer<void>();
    coordinator.state.value = const ConnectionView(
      phase: ConnectionPhase.connected,
    );
    final refreshing = tray.refreshTrayManager();
    final published = menus.length;
    tray.dispose();
    iconReady!.complete();

    await refreshing;

    expect(menus, hasLength(published));
  });

  test('tray subscription updates invoke restart prompt once when running VPN uses updated source', () async {
    final firstId = await db.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: 'Sub A',
        url: 'https://example.test/a',
        timestamp: DateTime.utc(2026),
      ),
    );
    final secondId = await db.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: 'Sub B',
        url: 'https://example.test/b',
        timestamp: DateTime.utc(2026),
      ),
    );
    final runningNodeId = await db.coreConfigDao.insertRow(
      outboundCompanion({'tag': 'Node A', 'protocol': 'vless'})
          .copyWith(subId: Value(firstId)),
    );
    await db.coreConfigDao.insertRow(
      outboundCompanion({'tag': 'Node B', 'protocol': 'vless'})
          .copyWith(subId: Value(secondId)),
    );
    final notices = <String>[];
    var restartPrompts = 0;
    final subService = SubscriptionService.forTesting(
      database: db,
      schedulePing: (_) {},
      readReferences: () => SubscriptionNodeReferences(
        runningIds: {runningNodeId},
        runningSourceIds: {firstId},
      ),
      loadRows: (input) async => SubscriptionLoadResult(
        status: SubscriptionUpdateResult.success,
        rows: [
          outboundCompanion({
            'tag': '${input.name} fresh',
            'protocol': 'vless',
          }),
        ],
      ),
    );
    tray.dispose();
    final localTray =
        TrayService.forTesting(
            database: db,
            coordinator: coordinator,
            subscriptions: subService,
            platform: platform,
            connect: () async {},
            notify: (message) async => notices.add(message),
            showMainWindow: () async {},
          )
          ..onSubscriptionRefreshRestart = () async {
            restartPrompts++;
          };
    addTearDown(localTray.dispose);
    localTray.init();
    await pumpEventQueue();
    await localTray.refreshTrayManager();

    // Updating unrelated subscription B does not prompt for restart.
    await click(
      _items(menus.last)
          .singleWhere((item) => item.key == 'updateSubscription:$secondId'),
    );
    expect(restartPrompts, 0);

    // Updating running subscription A prompts once.
    await click(
      _items(menus.last)
          .singleWhere((item) => item.key == 'updateSubscription:$firstId'),
    );
    expect(restartPrompts, 1);

    // Updating all subscriptions merges into a single restart prompt.
    await click(
      _items(menus.last)
          .singleWhere((item) => item.key == 'updateSubscriptions'),
    );
    expect(restartPrompts, 2);
    expect(notices, hasLength(3));
  });

  test('tray subscription updates forward HWID confirmation for single and batch refreshes', () async {
    final subId = await db.subscriptionDao.insertRow(
      SubscriptionCompanion.insert(
        name: 'Strict Sub',
        url: 'https://strict.example/sub',
        timestamp: DateTime.utc(2026),
      ),
    );
    await db.coreConfigDao.insertRow(
      outboundCompanion({'tag': 'Old Node', 'protocol': 'vless'})
          .copyWith(subId: Value(subId)),
    );
    final notices = <String>[];
    final prompted = <String>[];
    var allowHwid = false;
    final subService = SubscriptionService.forTesting(
      database: db,
      schedulePing: (_) {},
      loadRows: (input) async {
        if (!input.hwidEnabled) {
          return const SubscriptionLoadResult(
            status: SubscriptionUpdateResult.hwidRequired,
          );
        }
        return SubscriptionLoadResult(
          status: SubscriptionUpdateResult.success,
          rows: [
            outboundCompanion({'tag': 'Fresh Node', 'protocol': 'vless'}),
          ],
        );
      },
    );
    tray.dispose();
    final localTray =
        TrayService.forTesting(
            database: db,
            coordinator: coordinator,
            subscriptions: subService,
            platform: platform,
            connect: () async {},
            notify: (message) async => notices.add(message),
            showMainWindow: () async {},
          )
          ..onSubscriptionHwidConfirmation = (name) async {
            prompted.add(name);
            return allowHwid;
          };
    addTearDown(localTray.dispose);
    localTray.init();
    await pumpEventQueue();
    await localTray.refreshTrayManager();

    // Single update with Deny cancels silently without notice or enabling HWID.
    await click(
      _items(menus.last)
          .singleWhere((item) => item.key == 'updateSubscription:$subId'),
    );
    expect(prompted, ['Strict Sub']);
    expect(notices, isEmpty);
    expect((await db.subscriptionDao.searchRow(subId))!.hwidEnabled, isFalse);

    // Batch update with Allow enables HWID, refreshes nodes, and posts notice.
    allowHwid = true;
    await click(
      _items(menus.last)
          .singleWhere((item) => item.key == 'updateSubscriptions'),
    );
    expect(prompted, ['Strict Sub', 'Strict Sub']);
    expect(notices, hasLength(1));
    final updated = (await db.subscriptionDao.searchRow(subId))!;
    expect(updated.hwidEnabled, isTrue);
    expect(updated.hwid, isNotNull);
  });
}

ConnectionRuntime _captureRuntime(bool proxy) => ConnectionRuntime.create(
  configuration: ConnectionConfiguration(
    policy: PlatformPolicy.fromJson({'captureMode': proxy ? 'proxy' : 'tun'}),
  ),
  compiled: CompiledConnection(
    xrayJson: '{}',
    entries: [],
    finalExit: null,
    nodeTags: {},
  ),
  platform: ConnectionPlatform.macos,
  request: StartVpnRequest(
    null,
    proxy ? '10808' : null,
    null,
    '{}',
    captureMode: proxy ? 'proxy' : 'tun',
  ),
);
