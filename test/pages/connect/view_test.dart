import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/tools/traffic_format.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/service/settings/language/locale.dart';
import 'package:onexray/pages/connect/view.dart';
import 'package:onexray/pages/theme/layout.dart';
import 'package:onexray/pages/theme/theme.dart';
import 'package:onexray/pages/shared/widgets/page_action_bar.dart';
import 'package:onexray/pages/shared/widgets/page_empty_state.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/core/pigeon/model.dart';
import 'package:onexray/service/connect/compiler.dart';
import 'package:onexray/service/connect/runtime.dart';
import 'package:onexray/service/connect/settings.dart';
import 'package:onexray/service/connect/resolver.dart';
import 'package:onexray/service/connect/traffic.dart';
import 'package:onexray/service/advanced/platform_policy.dart';
import 'package:onexray/service/settings/backup/service.dart';

void main() {
  test('connection traffic keeps byte conversion and prototype precision', () {
    expect(formatTraffic(0, connection: true), '0 B');
    expect(formatTraffic(1024, connection: true), '1 KB');
    expect(formatTraffic(1536, connection: true), '1.5 KB');
    expect(
      formatTraffic((2.34 * 1024 * 1024).round(), connection: true),
      '2.34 MB',
    );
    expect(formatTraffic(1536), '1.5 KiB');
  });

  Widget screen({
    ConnectionView view = const ConnectionView(),
    bool hasServers = true,
    bool expert = false,
    String? runningPath,
    String? locationHealth,
    String? fallbackMessage,
    bool methodEnabled = true,
    VoidCallback? onMethod,
    String method = 'Smart Routing',
    String? methodDetail,
    bool proxyMode = false,
    List<CoreConfigData> raws = const [],
    int? activeRawId,
    VoidCallback? onAddServers,
    VoidCallback? onServer,
    VoidCallback? onConnection,
    int providerConfigurationCount = 0,
    VoidCallback? onProviderConfigurations,
    bool showFinalExit = false,
    String? finalExit,
    String? finalExitDetail,
    VoidCallback? onFinalExit,
  }) => ConnectView(
    view: view,
    hasServers: hasServers,
    expert: expert,
    raws: raws,
    activeRawId: activeRawId,
    location: 'Automatic selection',
    runningPath: runningPath,
    locationHealth: locationHealth,
    fallbackMessage: fallbackMessage,
    showFinalExit: showFinalExit,
    finalExit: finalExit,
    finalExitDetail: finalExitDetail,
    method: method,
    methodDetail: methodDetail,
    methodEnabled: methodEnabled,
    showCaptureMode: proxyMode,
    proxyMode: proxyMode,
    onConnection: onConnection ?? () {},
    onAddServers: onAddServers ?? () {},
    onServer: onServer ?? () {},
    onFinalExit: onFinalExit,
    providerConfigurationCount: providerConfigurationCount,
    onProviderConfigurations: onProviderConfigurations,
    onMethod: onMethod ?? () {},
  );

  Widget app(
    Widget child, {
    Locale locale = const Locale('en'),
    double scale = 1,
    bool reduceMotion = false,
    bool disableAnimations = false,
  }) => MaterialApp(
    theme: AppTheme.light,
    locale: locale,
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalePolicy.localizationsDelegates,
    builder: (context, child) => LayoutBuilder(
      builder: (context, constraints) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: constraints.biggest,
          textScaler: TextScaler.linear(scale),
          reduceMotion: reduceMotion,
          disableAnimations: disableAnimations,
        ),
        child: ShadTheme(data: AppTheme.shad(Brightness.light), child: child!),
      ),
    ),
    home: Scaffold(body: child),
  );

  testWidgets('the connection plan exposes the Provider list directly', (
    tester,
  ) async {
    var providerOpens = 0;
    var allTargetsOpens = 0;
    await tester.pumpWidget(
      app(
        screen(
          providerConfigurationCount: 3,
          onProviderConfigurations: () => providerOpens++,
          onServer: () => allTargetsOpens++,
        ),
      ),
    );

    final shortcut = find.text('Provider configurations');
    expect(shortcut, findsOneWidget);
    expect(find.text('3 configurations'), findsOneWidget);
    await tester.ensureVisible(shortcut);
    await tester.tap(shortcut);
    expect(providerOpens, 1);
    expect(allTargetsOpens, 0);
    await tester.pumpWidget(app(screen()));
    expect(shortcut, findsNothing);
  });

  testWidgets('the connection plan shows and triggers the VPN final exit row', (
    tester,
  ) async {
    var exitOpens = 0;
    await tester.pumpWidget(
      app(
        screen(
          showFinalExit: true,
          onFinalExit: () => exitOpens++,
        ),
      ),
    );
    final row = find.byKey(const ValueKey('connection-plan-final-exit'));
    expect(row, findsOneWidget);
    expect(find.text('VPN final exit'), findsOneWidget);
    expect(find.text('Not set'), findsOneWidget);
    await tester.ensureVisible(row);
    await tester.tap(row);
    expect(exitOpens, 1);

    await tester.pumpWidget(
      app(
        screen(
          showFinalExit: true,
          finalExit: 'US Residential',
          finalExitDetail: 'VLESS | REALITY',
          onFinalExit: () => exitOpens++,
        ),
      ),
    );
    expect(find.text('US Residential'), findsOneWidget);
    expect(find.text('VPN final exit · VLESS | REALITY'), findsOneWidget);

    await tester.pumpWidget(app(screen(showFinalExit: false, expert: true)));
    expect(row, findsNothing);
  });

  testWidgets(
    'proxy states distinguish local runtime and publish endpoints only when ready',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1160, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (final phase in ConnectionPhase.values) {
        await tester.pumpWidget(
          app(
            screen(
              proxyMode: true,
              view: ConnectionView(
                phase: phase,
                runtime: phase == ConnectionPhase.connected
                    ? _runtime(proxy: true)
                    : null,
              ),
            ),
          ),
        );
        await tester.pump();
        final l = AppLocalizations.of(
          tester.element(find.byType(ConnectView)),
        )!;
        expect(
          find.text(l.prototypeSystemVpn),
          findsNothing,
          reason: phase.name,
        );
        expect(find.textContaining('Protected for'), findsNothing);
        expect(
          find.byKey(const ValueKey('connection-proxy-endpoints')),
          phase == ConnectionPhase.connected ? findsOneWidget : findsNothing,
        );
        if (phase == ConnectionPhase.connected) {
          expect(find.text('http://127.0.0.1:10808'), findsOneWidget);
          expect(find.text('socks5://127.0.0.1:10808'), findsOneWidget);
          expect(find.byTooltip(l.desktopCopyProxyAddress), findsNWidgets(2));
          final proxy = tester.getRect(
            find
                .descendant(
                  of: find.byKey(const ValueKey('connection-proxy-endpoints')),
                  matching: find.byType(ShadCard),
                )
                .first,
          );
          final session = tester.getRect(
            find.byKey(const ValueKey('connection-session')),
          );
          expect(proxy.left, closeTo(session.left, .01));
          expect(proxy.width, closeTo(session.width, .01));
          expect(session.top - proxy.bottom, closeTo(16, .01));
        }
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'proxy endpoints survive stop failure and reflect actual system ownership changes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1160, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final runtime = _runtime(proxy: true, automaticSystemProxy: true);
      for (final phase in [ConnectionPhase.connected, ConnectionPhase.failed]) {
        for (final active in [true, false]) {
          await tester.pumpWidget(
            app(
              screen(
                proxyMode: true,
                view: ConnectionView(
                  phase: phase,
                  runtime: runtime,
                  systemProxyActive: active,
                  issue: phase == ConnectionPhase.failed ? 'stopFailed' : null,
                ),
              ),
            ),
          );
          await tester.pump();
          final l = AppLocalizations.of(
            tester.element(find.byType(ConnectView)),
          )!;
          expect(runtime.configuration.policy.autoSetSystemProxy, true);
          expect(
            find.byKey(const ValueKey('connection-proxy-endpoints')),
            findsOneWidget,
          );
          expect(find.text('http://127.0.0.1:10808'), findsOneWidget);
          expect(find.text('socks5://127.0.0.1:10808'), findsOneWidget);
          expect(
            find.text(l.desktopSystemProxyActive),
            active ? findsWidgets : findsNothing,
          );
          expect(
            find.text(l.desktopSystemProxyInactive),
            active ? findsNothing : findsOneWidget,
          );
          expect(find.text(l.desktopProxyManualHint), findsNothing);
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets('motion preferences retain busy feedback and cancellation', (
    tester,
  ) async {
    var cancellations = 0;
    for (final (reduceMotion, disableAnimations) in const [
      (false, false),
      (true, false),
      (false, true),
      (false, false),
    ]) {
      await tester.pumpWidget(
        app(
          screen(
            view: const ConnectionView(phase: ConnectionPhase.preparing),
            onConnection: () => cancellations++,
          ),
          reduceMotion: reduceMotion,
          disableAnimations: disableAnimations,
        ),
      );
      await tester.pump();
      final l = AppLocalizations.of(tester.element(find.byType(ConnectView)))!;
      expect(find.text(l.connectionPreparing), findsNWidgets(2));
      expect(
        find.byType(CircularProgressIndicator),
        reduceMotion || disableAnimations ? findsNothing : findsOneWidget,
      );
      expect(
        find.byIcon(LucideIcons.loaderCircle),
        reduceMotion || disableAnimations ? findsOneWidget : findsNothing,
      );
      final action = find.byType(FilledButton);
      expect(tester.widget<FilledButton>(action).onPressed, isNotNull);
      final before = cancellations;
      await tester.tap(action);
      await tester.pump();
      expect(cancellations, before + 1);
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'provider traffic method is a read-only explanation on mobile and desktop',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      var choices = 0;
      for (final width in [390.0, 1160.0]) {
        await tester.binding.setSurfaceSize(Size(width, 1000));
        await tester.pumpWidget(
          app(
            screen(
              method: 'Provider configuration',
              methodDetail: 'App routing preferences are kept.',
              methodEnabled: false,
              onMethod: () => choices++,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final title = find.text('Provider configuration');
        final choice = find
            .ancestor(of: title, matching: find.byType(InkWell))
            .first;
        expect(tester.widget<InkWell>(choice).onTap, isNull);
        expect(
          find.descendant(
            of: choice,
            matching: find.byIcon(LucideIcons.chevronRightDir),
          ),
          findsNothing,
        );
        await tester.tap(title);
        expect(choices, 0);
        final explanation = find.textContaining(
          'App routing preferences are kept.',
        );
        expect(explanation, findsOneWidget);
        expect(
          tester.renderObject<RenderParagraph>(explanation).didExceedMaxLines,
          isFalse,
        );
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'connection traffic is read-only with complete values and units',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final view = ConnectionView(
        phase: ConnectionPhase.connected,
        metricsAvailable: true,
        downloadSpeed: (248.72 * 1024).round(),
        uploadSpeed: (32.8 * 1024).round(),
        traffic: ConnectionTraffic(
          uplink: (158.91 * 1024).round(),
          downlink: (999.99 * 1024 * 1024).round(),
          sampledAtMs: 0,
        ),
      );
      for (final (width, scale, locale) in [
        (1160.0, 1.0, const Locale('en')),
        (901.0, 1.0, const Locale('en')),
        (390.0, 1.0, const Locale('en')),
        (320.0, 1.0, const Locale('en')),
        (1160.0, 1.3, const Locale('ru')),
        (390.0, 1.3, const Locale('fa')),
      ]) {
        await tester.binding.setSurfaceSize(Size(width, 900));
        await tester.pumpWidget(
          app(
            width > AppLayout.mobileBreakpoint
                ? Row(
                    children: [
                      const SizedBox(width: AppLayout.desktopSidebarWidth),
                      Expanded(child: screen(view: view)),
                    ],
                  )
                : screen(view: view),
            locale: locale,
            scale: scale,
          ),
        );
        await tester.pumpAndSettle();
        final l = AppLocalizations.of(
          tester.element(find.byType(ConnectView)),
        )!;
        final title = find.text(l.connectionSessionTitle);
        expect(title, findsOneWidget);
        expect(
          find.ancestor(of: title, matching: find.byType(InkWell)),
          findsNothing,
        );
        final card = find
            .ancestor(of: title, matching: find.byType(Card))
            .first;
        expect(
          find.descendant(
            of: card,
            matching: find.byIcon(LucideIcons.chevronRightDir),
          ),
          findsNothing,
        );
        for (final value in [
          '248.72 KB/s',
          '32.8 KB/s',
          '158.91 KB',
          '999.99 MB',
        ]) {
          expect(find.text(value), findsOneWidget);
          final paragraph = tester.renderObject<RenderParagraph>(
            find.text(value),
          );
          expect(
            paragraph.didExceedMaxLines,
            isFalse,
            reason: '$value must not be truncated at $width / $scale / $locale',
          );
        }
        expect(tester.takeException(), isNull);
      }
    },
  );

  for (final phase in [
    ConnectionPhase.disconnected,
    ConnectionPhase.connected,
  ]) {
    testWidgets(
      'unavailable session metrics do not become zero or stale rates: $phase',
      (tester) async {
        await tester.pumpWidget(
          app(
            screen(
              view: ConnectionView(
                phase: phase,
                metricsAvailable: false,
                downloadSpeed: 1024,
                uploadSpeed: 2048,
              ),
            ),
          ),
        );
        await tester.pump();
        final readout = find.byType(TrafficReadout);
        expect(
          find.descendant(of: readout, matching: find.text('—')),
          findsNWidgets(5),
        );
        for (final stale in ['1 KB/s', '2 KB/s', '0 B/s', '00:00:00']) {
          expect(
            find.descendant(of: readout, matching: find.text(stale)),
            findsNothing,
          );
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final phase in ConnectionPhase.values) {
    testWidgets(
      'connection preserves its actual phase and primary action: $phase',
      (tester) async {
        await tester.pumpWidget(
          app(screen(view: ConnectionView(phase: phase))),
        );
        await tester.pump();
        final l = AppLocalizations.of(
          tester.element(find.byType(ConnectView)),
        )!;
        final title = switch (phase) {
          ConnectionPhase.disconnected => l.prototypeDisconnected,
          ConnectionPhase.preparing => l.connectionPreparing,
          ConnectionPhase.connecting => l.prototypeConnecting,
          ConnectionPhase.connected => l.prototypeConnected,
          ConnectionPhase.disconnecting => l.prototypeDisconnecting,
          ConnectionPhase.failed => l.prototypeConnectionFailed,
        };
        final action = switch (phase) {
          ConnectionPhase.disconnected => l.prototypeConnect,
          ConnectionPhase.preparing ||
          ConnectionPhase.connecting => l.prototypeCancel,
          ConnectionPhase.connected => l.prototypeDisconnect,
          ConnectionPhase.disconnecting => l.prototypePleaseWait,
          ConnectionPhase.failed => l.prototypeTryAgain,
        };
        expect(find.text(title), findsNWidgets(2));
        expect(
          tester
              .widget<FilledButton>(find.widgetWithText(FilledButton, action))
              .onPressed,
          phase == ConnectionPhase.disconnecting ? isNull : isNotNull,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('runtime placeholder hides stale or missing session metadata', (
    tester,
  ) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final width in [390.0, 768.0, 1160.0]) {
      await tester.binding.setSurfaceSize(Size(width, 900));
      for (final view in [
        const ConnectionView(),
        ConnectionView(runtime: _runtime(rawName: 'Stale Raw JSON')),
        ConnectionView(
          phase: ConnectionPhase.preparing,
          runtime: _runtime(rawName: 'Stale Raw JSON'),
        ),
        const ConnectionView(phase: ConnectionPhase.connected),
        const ConnectionView(
          phase: ConnectionPhase.failed,
          issue: 'stopFailed',
        ),
      ]) {
        await tester.pumpWidget(
          app(
            screen(
              view: view,
              runningPath: 'Stale running path',
              locationHealth: 'Stale path health',
            ),
          ),
        );
        await tester.pump();
        final runtime = find.byKey(
          const ValueKey('connection-session-runtime'),
        );
        expect(runtime, findsOneWidget);
        expect(
          find.descendant(of: runtime, matching: find.text('—')),
          findsNWidgets(2),
        );
        for (final stale in [
          'Stale Raw JSON',
          'Stale running path',
          'Stale path health',
          'Automatic selection',
        ]) {
          expect(
            find.descendant(of: runtime, matching: find.text(stale)),
            findsNothing,
          );
        }
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(
        app(
          screen(
            view: ConnectionView(
              phase: ConnectionPhase.failed,
              issue: 'stopFailed',
              runtime: _runtime(),
            ),
            runningPath: 'Actual entry',
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('connection-session-runtime')),
        findsOneWidget,
      );
      expect(find.text('Actual entry'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final raw in [false, true]) {
    testWidgets(
      'session placeholder keeps layout through connection; raw=$raw',
      (tester) async {
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final runtime = _runtime(rawName: raw ? 'Personal Raw JSON' : null);
        for (final width in [390.0, 768.0, 1160.0]) {
          await tester.binding.setSurfaceSize(Size(width, 1000));
          final state = ValueNotifier(const ConnectionView());
          await tester.pumpWidget(
            app(
              ValueListenableBuilder<ConnectionView>(
                valueListenable: state,
                builder: (_, view, _) => screen(
                  expert: raw,
                  view: view,
                  runningPath: 'Actual entry with a longer label → Final exit with a longer label',
                  locationHealth: 'Available',
                ),
              ),
            ),
          );
          await tester.pump();
          final session = find.byKey(const ValueKey('connection-session'));
          final readout = find.byType(TrafficReadout);
          final initial = tester.getRect(session);
          final metricsOffset = tester.getTopLeft(readout).dy - initial.top;
          for (final phase in [
            ConnectionPhase.preparing,
            ConnectionPhase.connecting,
            ConnectionPhase.connected,
            ConnectionPhase.disconnecting,
            ConnectionPhase.disconnected,
          ]) {
            state.value = ConnectionView(
              phase: phase,
              runtime: phase == ConnectionPhase.disconnected ? null : runtime,
              metricsAvailable: phase == ConnectionPhase.connected,
              uploadSpeed: 32 * 1024,
              downloadSpeed: 4 * 1024 * 1024,
              traffic: const ConnectionTraffic(
                uplink: 411 * 1024 * 1024,
                downlink: 4 * 1024 * 1024 * 1024,
                sampledAtMs: 0,
              ),
            );
            await tester.pump();
            final rect = tester.getRect(session);
            expect(
              rect.height,
              closeTo(initial.height, .01),
              reason: 'Session height changed at $phase / $width / raw=$raw',
            );
            expect(
              tester.getTopLeft(readout).dy - rect.top,
              closeTo(metricsOffset, .01),
              reason: 'Metric position changed at $phase / $width / raw=$raw',
            );
            expect(tester.takeException(), isNull);
          }
          await tester.pumpWidget(const SizedBox.shrink());
          state.dispose();
        }
      },
    );
  }

  testWidgets('scope fallback remains visible beside the actual running path', (
    tester,
  ) async {
    const message = 'Source scope → Automatic selection';
    await tester.pumpWidget(
      app(
        screen(
          view: ConnectionView(
            phase: ConnectionPhase.connected,
            runtime: _runtime(),
          ),
          runningPath: 'Frozen entry → Frozen final exit',
          fallbackMessage: message,
        ),
      ),
    );
    await tester.pump();
    expect(find.text(message), findsOneWidget);
    expect(find.text('Frozen entry → Frozen final exit'), findsOneWidget);
    expect(find.text('Automatic selection'), findsOneWidget);
    expect(find.text('Connection failed'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final expert in [false, true]) {
    testWidgets(
      'connection merges runtime and traffic in one session; raw=$expert',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1160, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          app(
            screen(
              expert: expert,
              view: ConnectionView(
                phase: ConnectionPhase.connected,
                runtime: _runtime(),
              ),
              runningPath: 'Frozen entry → Frozen exit',
              locationHealth: 'All running paths are available',
            ),
          ),
        );
        await tester.pumpAndSettle();
        final l = AppLocalizations.of(
          tester.element(find.byType(ConnectView)),
        )!;
        final cards =
            [l.prototypeConnected, l.connectionPlan, l.connectionSessionTitle]
                .map(
                  (title) => tester.getRect(
                    find
                        .ancestor(
                          of: find.text(title),
                          matching: find.byType(Card),
                        )
                        .first,
                  ),
                )
                .toList();
        for (var index = 0; index < cards.length; index++) {
          expect(cards[index].left, closeTo(cards.first.left, .01));
          expect(cards[index].width, closeTo(cards.first.width, .01));
          if (index > 0) {
            expect(cards[index].top, greaterThan(cards[index - 1].bottom));
          }
        }
        expect(
          find.byKey(const ValueKey('connection-single-column')),
          findsOneWidget,
        );
        expect(find.byType(ShadSwitch), findsNothing);
        final connectButton = find.widgetWithText(FilledButton, 'Disconnect');
        expect(
          tester.getSize(connectButton).width,
          lessThanOrEqualTo(cards.first.width),
        );
        expect(
          tester.getSize(connectButton).height,
          greaterThanOrEqualTo(AppLayout.buttonMinHeight),
        );
        expect(
          tester.widget<TrafficReadout>(find.byType(TrafficReadout)).desktop,
          isFalse,
        );
        expect(find.text('Why this connection?'), findsNothing);
        expect(find.text('Add Raw JSON'), findsNothing);
        expect(find.text(l.connectionRuntimeTitle), findsNothing);
        final session = find.byKey(const ValueKey('connection-session'));
        expect(
          find.descendant(
            of: session,
            matching: find.text('Frozen entry → Frozen exit'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: session,
            matching: find.text('All running paths are available'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: session, matching: find.byType(TrafficReadout)),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('phone, tablet and desktop use the same single content column', (
    tester,
  ) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final width in [390.0, 768.0, 1160.0]) {
      await tester.binding.setSurfaceSize(Size(width, 900));
      await tester.pumpWidget(app(screen()));
      await tester.pumpAndSettle();
      final l = AppLocalizations.of(tester.element(find.byType(ConnectView)))!;
      final plan = tester.getRect(
        find
            .ancestor(
              of: find.text(l.connectionPlan),
              matching: find.byType(Card),
            )
            .first,
      );
      final session = tester.getRect(
        find
            .ancestor(
              of: find.text(l.connectionSessionTitle),
              matching: find.byType(Card),
            )
            .first,
      );
      expect(session.top, greaterThan(plan.bottom));
      expect(session.left, closeTo(plan.left, .01));
      expect(session.width, closeTo(plan.width, .01));
      expect(
        tester.widget<TrafficReadout>(find.byType(TrafficReadout)).desktop,
        isFalse,
      );
      expect(tester.takeException(), isNull);
    }
  });

  for (final locale in [
    const Locale('en'),
    const Locale('zh'),
    const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    const Locale('ru'),
    const Locale('fa'),
  ]) {
    final width = locale.languageCode == 'en' || locale.languageCode == 'fa'
        ? 1160.0
        : 390.0;
    testWidgets('connection layout ${locale.toLanguageTag()} at $width', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(width, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(app(screen(), locale: locale, scale: 1.3));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final context = tester.element(find.byType(ConnectView));
      final l = AppLocalizations.of(context)!;
      expect(find.text(l.connectionSessionTitle), findsOneWidget);
      expect(find.text(l.connectionPlan), findsOneWidget);
      expect(find.text(l.prototypeServers), findsOneWidget);
      expect(
        Directionality.of(context),
        locale.languageCode == 'fa' ? TextDirection.rtl : TextDirection.ltr,
      );
    });
    testWidgets(
      'connected path and selection reset notice ${locale.toLanguageTag()}',
      (tester) async {
        const path = 'Singapore 03 + Japan 02 → United States 01';
        await tester.pumpWidget(
          app(
            screen(
              view: ConnectionView(
                phase: ConnectionPhase.connected,
                runtime: _runtime(),
                issue: 'selectionReset',
              ),
              runningPath: path,
            ),
            locale: locale,
          ),
        );
        final l = AppLocalizations.of(
          tester.element(find.byType(ConnectView)),
        )!;
        expect(find.text(path), findsOneWidget);
        expect(
          find.text(l.prototypeNameActive(l.prototypeAutomaticSelection)),
          findsOneWidget,
        );
        expect(find.text(l.prototypeConnectionFailed), findsNothing);
        expect(find.text(l.prototypeCheckNetwork), findsNothing);
        expect(find.text(l.prototypeConnected), findsNWidgets(2));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('empty connection opens the shared add-server flow', (
    tester,
  ) async {
    var switched = false;
    await tester.pumpWidget(
      app(screen(hasServers: false, onAddServers: () => switched = true)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Use a complete Raw JSON configuration'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, 'Add servers'));
    expect(switched, isTrue);
  });

  testWidgets('connection empty state fits the shared responsive layout', (
    tester,
  ) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final (size, locale) in [
      (const Size(1160, 800), const Locale('zh')),
      (const Size(760, 600), const Locale('ru')),
      (const Size(1160, 800), const Locale('fa')),
    ]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        app(
          Scaffold(
            appBar: AppBar(title: const Text('Connect')),
            body: screen(hasServers: false),
          ),
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(PageEmptyState), findsOneWidget);
      final l = AppLocalizations.of(
        tester.element(find.byType(PageEmptyState)),
      )!;
      expect(
        find.widgetWithText(OutlinedButton, l.backupRestoreFrom),
        BackupService.supported ? findsOneWidget : findsNothing,
      );
      final emptyCard = find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.decoration is ShapeDecoration &&
            (widget.decoration as ShapeDecoration).shape is AppDashedBorder,
      );
      final card = tester.getRect(emptyCard);
      final bodyTop = tester.getBottomLeft(find.byType(AppBar)).dy;
      expect(card.center.dx, closeTo(size.width / 2, .5));
      expect(find.text(l.connectionPlan), findsNothing);
      expect(card.top, closeTo(bodyTop + AppSpacing.desktopPageTop, .01));
      expect(
        card.width,
        size.width.clamp(0.0, AppLayout.standardMaxWidth) - AppSpacing.page * 2,
      );
      expect(
        card.height,
        greaterThanOrEqualTo(AppLayout.emptyStateDesktopMinHeight),
      );
      final add = find.widgetWithText(FilledButton, l.prototypeAddServers);
      expect(add.hitTestable(), findsOneWidget);
      expect(find.text(l.prototypeUseCompleteRawJson), findsNothing);
      if (BackupService.supported) {
        expect(
          find
              .widgetWithText(OutlinedButton, l.backupRestoreFrom)
              .hitTestable(),
          findsOneWidget,
        );
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'empty state actions stay reachable in short and mobile windows',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (final size in [const Size(760, 240), const Size(390, 600)]) {
        var added = false;
        await tester.binding.setSurfaceSize(size);
        await tester.pumpWidget(
          app(
            screen(hasServers: false, onAddServers: () => added = true),
            scale: 1.5,
          ),
        );
        await tester.pumpAndSettle();
        for (final action in [
          find.widgetWithText(FilledButton, 'Add servers'),
        ]) {
          await tester.ensureVisible(action);
          await tester.pumpAndSettle();
          await tester.tap(action);
        }
        expect(added, isTrue);
        expect(
          find.text('Use a complete Raw JSON configuration'),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('platform errors are not presented as permission requests', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        screen(
          view: ConnectionView(
            phase: ConnectionPhase.failed,
            issue: 'nativeStatusFailed',
            permission: PlatformPermissionResult(
              kind: PlatformPermissionKind.appleVpn,
              state: PlatformPermissionState.failed,
            ),
          ),
        ),
      ),
    );
    final l = AppLocalizations.of(tester.element(find.byType(ConnectView)))!;

    expect(find.text(l.prototypeTemporarilyUnavailable), findsOneWidget);
    expect(find.text(l.prototypeVpnPermissionRequired), findsNothing);
  });

  testWidgets(
    'connection status shows resolver counts instead of a network error',
    (tester) async {
      await tester.pumpWidget(
        app(
          screen(
            view: const ConnectionView(
              issue: 'insufficientCandidates',
              error: ConnectionResolutionException(
                ConnectionResolutionFailure.insufficientCandidates,
                requiredCount: 3,
                availableCount: 1,
              ),
            ),
          ),
        ),
      );
      final l = AppLocalizations.of(tester.element(find.byType(ConnectView)))!;
      expect(find.text('${l.prototypeNotEnoughServers} (1/3)'), findsOneWidget);
      expect(find.text(l.prototypeCheckNetwork), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'connection plan shows the selected complete configuration and opens its picker',
    (tester) async {
      final raws = List.generate(
        4,
        (index) => CoreConfigData(
          manualSortOrder: 0,
          id: index + 1,
          name: 'Legacy ${index + 1}',
          type: 'raw',
          tags: '',
          delay: -1,
          subId: 0,
          favorite: false,
        ),
      );
      var opened = false;
      await tester.pumpWidget(
        app(
          screen(
            expert: true,
            raws: raws,
            activeRawId: 3,
            onServer: () => opened = true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final row in raws) {
        expect(
          find.text(row.name),
          row.id == 3 ? findsOneWidget : findsNothing,
        );
      }
      expect(find.text('Add Raw JSON'), findsNothing);
      await tester.tap(find.text('Legacy 3'));
      expect(opened, isTrue);
    },
  );

  testWidgets('page footer stays compact and fixed while content scrolls', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: List.generate(40, (i) => ListTile(title: Text('Row $i'))),
          ),
          bottomNavigationBar: PageActionBar(
            children: [
              TextButton(onPressed: () {}, child: const Text('Cancel')),
              FilledButton(onPressed: () {}, child: const Text('Save')),
            ],
          ),
        ),
      ),
    );
    final before = tester.getRect(find.text('Save'));
    expect(before.top, greaterThan(650));
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.text('Save')), before);
    expect(
      tester.getSize(find.byType(PageActionBar)).height,
      greaterThanOrEqualTo(AppLayout.mobilePageActionMinHeight),
    );
    expect(
      tester.getSize(find.byType(FilledButton)).height,
      greaterThanOrEqualTo(AppLayout.pageActionButtonMinHeight),
    );
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    await tester.pumpAndSettle();
    final saveButton = tester.getRect(find.byType(FilledButton));
    final saveLabel = tester.getRect(find.text('Save'));
    expect(saveButton.width, greaterThan(saveLabel.width));
    expect(saveButton.width, lessThan(150));
    expect(
      saveButton.width,
      lessThan(tester.getSize(find.byType(TextButton)).width),
    );
    expect(
      tester.getSize(find.byType(PageActionBar)).height,
      greaterThanOrEqualTo(AppLayout.pageActionMinHeight),
    );
    expect(tester.takeException(), isNull);
  });
}

ConnectionRuntime _runtime({
  String? rawName,
  bool proxy = false,
  bool automaticSystemProxy = false,
}) {
  final configuration = ConnectionConfiguration(
    policy: proxy
        ? PlatformPolicy.fromJson({
            'captureMode': 'proxy',
            'autoSetSystemProxy': automaticSystemProxy,
          })
        : null,
  );
  return ConnectionRuntime.create(
    configuration: configuration,
    compiled: CompiledConnection(
      xrayJson: '{}',
      entries: [
        ResolvedServer(
          id: 1,
          sourceId: 0,
          outbound: {'protocol': 'freedom', 'tag': 'Actual entry'},
        ),
      ],
      finalExit: null,
      nodeTags: const {},
    ),
    rawName: rawName,
    platform: proxy ? ConnectionPlatform.macos : ConnectionPlatform.android,
    request: StartVpnRequest(
      configuration.policy.toTun(
        proxy ? ConnectionPlatform.macos : ConnectionPlatform.android,
      ),
      proxy ? '10808' : null,
      null,
      '{}',
      captureMode: proxy ? 'proxy' : 'tun',
      autoSetSystemProxy: automaticSystemProxy,
    ),
  );
}
