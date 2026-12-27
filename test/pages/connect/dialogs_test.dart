import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/shared/connection_action.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/connect/runtime_host.dart';
import 'package:onexray/service/settings/language/locale.dart';
import 'package:onexray/pages/connect/dialogs.dart';
import 'package:onexray/pages/theme/color.dart';
import 'package:onexray/pages/theme/theme.dart';

void main() {
  testWidgets('destructive confirmation keeps subject and warning structure', (
    tester,
  ) async {
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.material(Brightness.light),
        localizationsDelegates: AppLocalePolicy.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showDestructiveConfirmationDialog(
                  context,
                  title: 'Delete this server?',
                  subtitle: 'Tokyo 01',
                  warning: 'This change cannot be undone.',
                  confirmLabel: 'Delete',
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this server?'), findsOneWidget);
    expect(find.text('Tokyo 01'), findsOneWidget);
    expect(find.text('This change cannot be undone.'), findsOneWidget);
    expect(
      tester.widget<ConnectCallout>(find.byType(ConnectCallout)).warning,
      isTrue,
    );
    expect(find.byType(FilledButton), findsOneWidget);

    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('reconnect confirmation names the pending configuration', (
    tester,
  ) async {
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.material(Brightness.light),
        localizationsDelegates: AppLocalePolicy.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showApplyAndReconnectDialog(
                  context,
                  label: 'Daily route',
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Apply this change?'), findsOneWidget);
    expect(find.text('Will use: Daily route'), findsOneWidget);

    await tester.tap(find.text('Apply and reconnect'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  for (final brightness in Brightness.values) {
    testWidgets('centered dialog respects the safe area in $brightness', (
      tester,
    ) async {
      const size = Size(390, 844);
      const bottomInset = 34.0;
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.material(brightness, mobile: true),
          localizationsDelegates: AppLocalePolicy.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: const MediaQueryData(
              size: size,
              padding: EdgeInsets.only(bottom: bottomInset),
              viewPadding: EdgeInsets.only(bottom: bottomInset),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showConnectDialog<void>(
                  context,
                  (context) => ConnectDialog(
                    title: 'Details',
                    body: const SizedBox(height: 100),
                    actions: [
                      ConnectDialogButton(
                        label: 'Done',
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      final surface = find
          .descendant(
            of: find.byType(ConnectDialog),
            matching: find.byType(Material),
          )
          .first;
      final bounds = tester.getRect(surface);
      final usableHeight = size.height - bottomInset;
      expect(bounds.width, size.width);
      expect(bounds.center.dx, closeTo(size.width / 2, .01));
      expect(bounds.center.dy, closeTo(usableHeight / 2, .01));
      expect(bounds.top, greaterThanOrEqualTo(0));
      expect(bounds.bottom, lessThanOrEqualTo(usableHeight));
      expect(
        tester.widget<Material>(surface).color,
        AppColorTokens.fallback(brightness).palette.background,
      );
      final done = find.widgetWithText(FilledButton, 'Done');
      final actionBounds = tester.getRect(done);
      expect(actionBounds.top, greaterThanOrEqualTo(bounds.top));
      expect(actionBounds.bottom, lessThanOrEqualTo(bounds.bottom - 24));
      expect(done.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.byType(ConnectDialog), findsNothing);
    });
  }

  testWidgets(
    'promptSubscriptionRefreshRestart refreshes stale status, handles live failed VPN, and prevents stacked dialogs',
    (tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      var host = const HostConnection(VpnStatus.disconnected);
      final coordinator = ConnectionCoordinator(
        database: db,
        readRuntime: () async => host.runtime,
        inspect: (_, {observedStatus}) async => host,
        disposeStatus: () {},
      );
      addTearDown(coordinator.dispose);
      await coordinator.initialize(observe: false, registerReferences: false);
      expect(coordinator.state.value.phase, ConnectionPhase.disconnected);

      late BuildContext pageContext;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.material(Brightness.light),
          locale: const Locale('en'),
          localizationsDelegates: AppLocalePolicy.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) {
                pageContext = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      final l = AppLocalizations.of(pageContext)!;

      // External VPN start leaves cached phase disconnected; force refresh detects it.
      host = const HostConnection(VpnStatus.connected);
      final first = promptSubscriptionRefreshRestart(pageContext, coordinator);
      final duplicate = promptSubscriptionRefreshRestart(
        pageContext,
        coordinator,
      );
      await tester.pumpAndSettle();
      expect(find.text(l.subscriptionRefreshRestartTitle), findsOneWidget);
      await tester.tap(find.text(l.subscriptionRefreshRestartLater));
      await tester.pumpAndSettle();
      await Future.wait([first, duplicate]);
      expect(find.text(l.subscriptionRefreshRestartTitle), findsNothing);

      // Failed stop with VPN still alive remains restartable.
      coordinator.state.value = const ConnectionView(
        phase: ConnectionPhase.failed,
        issue: 'stopFailed',
      );
      final failedPrompt = promptSubscriptionRefreshRestart(
        pageContext,
        coordinator,
        refreshStatus: false,
      );
      await tester.pumpAndSettle();
      expect(find.text(l.subscriptionRefreshRestartTitle), findsOneWidget);
      await tester.tap(find.text(l.subscriptionRefreshRestartLater));
      await tester.pumpAndSettle();
      await failedPrompt;
      expect(tester.takeException(), isNull);
    },
  );
}
