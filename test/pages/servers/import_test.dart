import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/db/database/enum.dart';
import 'package:onexray/core/errors/failure.dart';
import 'package:onexray/core/model/geo_data_type.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/connect/runtime_host.dart';
import 'package:onexray/service/settings/language/locale.dart';
import 'package:onexray/pages/servers/import/controller.dart';
import 'package:onexray/pages/servers/import/page.dart';
import 'package:onexray/pages/servers/subscription/form_view.dart';
import 'package:onexray/pages/theme/theme.dart';
import 'package:onexray/pages/theme/layout.dart';
import 'package:onexray/pages/shared/widgets/adaptive_dialog.dart';
import 'package:onexray/pages/shared/widgets/button_progress.dart';
import 'package:onexray/pages/shared/widgets/outbound_json_editor.dart';
import 'package:onexray/pages/shared/widgets/json_editor_workspace.dart';
import 'package:onexray/pages/shared/widgets/setting_row.dart';
import 'package:onexray/service/servers/import.dart';
import 'package:onexray/service/shared/db/config_writer.dart';
import 'package:onexray/service/shared/event_bus/service.dart';
import 'package:onexray/service/shared/share/app_link_model.dart';
import 'package:onexray/service/servers/subscription/model.dart';
import 'package:onexray/service/servers/subscription/service.dart';
import 'package:onexray/service/servers/outbound/state_db.dart';
import 'package:onexray/service/connect/raw/validator.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:re_editor/re_editor.dart' show CodeEditor;

void main() {
  setUp(() {
    final bus = AppEventBus();
    addTearDown(bus.close);
  });

  testWidgets(
    'available import methods share one card and keep their real actions',
    (tester) async {
      _mobileViewport(tester);
      final controller = ServerImportController(
        loadSubscription: (_) async => null,
      );
      addTearDown(controller.close);
      await tester.pumpWidget(_app(ServersImportPage(controller: controller)));
      await tester.pumpAndSettle();
      final l = AppLocalizations.of(
        tester.element(find.byType(ServersImportPage)),
      )!;
      expect(
        find.widgetWithText(AppBar, l.prototypeAddServersToOneXray),
        findsOneWidget,
      );
      expect(find.text(l.serverImportPageDescription), findsNothing);
      expect(find.byType(ShadCard), findsOneWidget);
      final card = find.byType(ShadCard);
      for (final action in [
        if (controller.supportsScan) ServerImportAction.scan,
        ServerImportAction.paste,
        ServerImportAction.subscription,
        ServerImportAction.file,
        ServerImportAction.json,
        ServerImportAction.raw,
      ]) {
        final choice = find.byKey(
          ValueKey('server-import-choice-${action.name}'),
        );
        expect(find.descendant(of: card, matching: choice), findsOneWidget);
        expect(tester.widget<SettingRow>(choice).onTap, isNotNull);
        expect(tester.widget<SettingRow>(choice).enabled, isTrue);
      }
      expect(
        find.byType(SettingRow),
        findsNWidgets(controller.supportsScan ? 6 : 5),
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final size in const [
    Size(390, 844),
    Size(390, 667),
    Size(1032, 1376),
    Size(1160, 720),
  ]) {
    testWidgets(
      'manual JSON fills remaining space and keeps keyboard actions at $size',
      (tester) async {
        _mobileViewport(tester);
        tester.view.physicalSize = size;
        final controller = ServerImportController(
          loadSubscription: (_) async => null,
        );
        addTearDown(controller.close);
        const source = '{"tag":"Manual draft","protocol":"freedom"}';
        controller.jsonText.text = source;
        await tester.pumpWidget(
          _app(
            ServerImportFormPage(
              controller: controller,
              action: ServerImportAction.json,
            ),
          ),
        );
        await tester.pump();
        final l = AppLocalizations.of(
          tester.element(find.byType(ServerImportFormPage)),
        )!;
        final editor = find.byType(OutboundJsonEditor);
        final workspace = find.byType(JsonEditorWorkspace);
        expect(workspace, findsOneWidget);
        expect(tester.widget<OutboundJsonEditor>(editor).expand, isTrue);
        expect(
          find.ancestor(of: editor, matching: find.byType(ShadCard)),
          findsNothing,
        );
        expect(
          find.ancestor(of: editor, matching: find.byType(Scrollable)),
          findsNothing,
        );
        expect(
          find.descendant(
            of: workspace,
            matching: find.text(l.prototypeXrayNodeJson),
          ),
          findsOneWidget,
        );
        expect(find.text(l.prototypeNodeJsonHint), findsOneWidget);
        final gutter = size.width <= 720 ? 16.0 : 28.0;
        expect(tester.getRect(editor).left, closeTo(gutter, .01));
        expect(tester.getRect(editor).right, closeTo(size.width - gutter, .01));
        final initialHeight = tester.getSize(editor).height;
        tester.view.physicalSize = Size(size.width, size.height + 160);
        await tester.pump();
        expect(
          tester.getSize(editor).height,
          greaterThanOrEqualTo(initialHeight + 120 - .01),
        );

        tester.view.physicalSize = size;
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        addTearDown(tester.view.resetViewInsets);
        await tester.pump();
        tester
            .widget<CodeEditor>(find.byType(CodeEditor))
            .focusNode!
            .requestFocus();
        await tester.pump(const Duration(milliseconds: 200));

        final add = find.widgetWithText(FilledButton, l.prototypeAdd);
        expect(add.hitTestable(), findsOneWidget);
        expect(tester.widget<FilledButton>(add).onPressed, isNotNull);
        expect(
          tester.getRect(add).bottom,
          lessThanOrEqualTo(size.height - 300),
        );
        final actionRect = tester.getRect(add);
        final bodyScrollers = find.ancestor(
          of: editor,
          matching: find.byType(Scrollable),
        );
        if (bodyScrollers.evaluate().isNotEmpty) {
          final position = tester
              .state<ScrollableState>(bodyScrollers.first)
              .position;
          position.jumpTo(position.maxScrollExtent);
          await tester.pump();
        }
        await tester.ensureVisible(editor);
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.getRect(add), actionRect);
        expect(add.hitTestable(), findsOneWidget);
        expect(find.byType(CodeEditor).hitTestable(), findsOneWidget);
        expect(
          tester.getSize(editor).height,
          greaterThanOrEqualTo(AppLayout.jsonEditorMinHeight),
        );
        expect(tester.getSize(editor).height, lessThan(initialHeight));
        expect(
          tester
              .getRect(find.byType(CodeEditor))
              .overlaps(
                Rect.fromLTRB(0, 0, size.width, tester.getRect(add).top),
              ),
          isTrue,
        );
        expect(controller.jsonText.text, source);
        expect(tester.takeException(), isNull);
      },
    );
  }

  test(
    'panels share the default UA and preserve manual input while loading',
    () async {
      PackageInfo.setMockInitialValues(
        appName: 'OneXray',
        packageName: 'net.yuandev.onexray',
        version: '26.10.4',
        buildNumber: '104',
        buildSignature: '',
      );
      final controller = ServerImportController(
        loadSubscription: (_) async => null,
      );
      addTearDown(controller.close);

      await controller.setPanel(SubscriptionPanel.generic);
      expect(
        controller.userAgent.text,
        'v2rayN/26.10.4 OneXray/26.10.4 '
        '(net.yuandev.onexray; build:104; ${Platform.operatingSystem})',
      );
      expect(controller.state.userAgent, controller.userAgent.text);
      final generated = controller.userAgent.text;

      await controller.setPanel(SubscriptionPanel.remnawave);
      await controller.setPanel(SubscriptionPanel.generic);
      expect(controller.userAgent.text, generated);
      expect(controller.state.userAgent, generated);
      for (final custom in ['Custom/1.0', generated]) {
        controller.userAgent.clear();
        controller.userAgent.text = custom;
        await controller.setPanel(SubscriptionPanel.remnawave);
        await controller.setPanel(SubscriptionPanel.generic);
        expect(controller.userAgent.text, custom);
      }

      controller.userAgent.clear();
      final switching = controller.setPanel(SubscriptionPanel.remnawave);
      await controller.setPanel(SubscriptionPanel.generic);
      await switching;
      expect(controller.userAgent.text, generated);

      controller.userAgent.clear();
      final pending = controller.setPanel(SubscriptionPanel.remnawave);
      controller.userAgent.text = 'Typed while loading';
      await pending;
      expect(controller.userAgent.text, 'Typed while loading');

      controller.userAgent.clear();
      final closing = controller.setPanel(SubscriptionPanel.remnawave);
      await controller.close();
      await closing;
    },
  );

  testWidgets('adding an ordinary subscription displays the default UA', (
    tester,
  ) async {
    PackageInfo.setMockInitialValues(
      appName: 'OneXray',
      packageName: 'net.yuandev.onexray',
      version: '26.10.4',
      buildNumber: '104',
      buildSignature: '',
    );
    final expectedUserAgent =
        'v2rayN/26.10.4 OneXray/26.10.4 '
        '(net.yuandev.onexray; build:104; ${Platform.operatingSystem})';
    final controller = ServerImportController(
      loadSubscription: (_) async => null,
    );
    addTearDown(controller.close);
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showAppDialog<ServerImportResult>(
              context,
              (_) => ServersImportPage(controller: controller),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add subscription'));
    // The shared client was initialized outside this widget's fake clock.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();

    expect(find.byType(SubscriptionFormView), findsOneWidget);
    expect(controller.state.panel, SubscriptionPanel.generic);
    expect(controller.userAgent.text, expectedUserAgent);
    expect(controller.state.userAgent, expectedUserAgent);
    expect(
      find.descendant(
        of: find.byType(SubscriptionFormView),
        matching: find.text(expectedUserAgent),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'subscription field errors wait for blur and then update while editing',
    (tester) async {
      final controller = ServerImportController(
        loadSubscription: (_) async => null,
      );
      addTearDown(controller.close);
      controller.userAgent.text = 'Example/1.0';
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppDialog<ServerImportResult>(
                context,
                (_) => ServersImportPage(controller: controller),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add subscription'));
      await tester.pumpAndSettle();
      final l = AppLocalizations.of(
        tester.element(find.byType(SubscriptionFormView)),
      )!;
      Finder input(TextEditingController field) => find.byWidgetPredicate(
        (widget) => widget is ShadInput && widget.controller == field,
      );

      await tester.enterText(input(controller.name), ' ');
      await tester.pump();
      expect(find.text(l.validationNameRequired), findsNothing);
      await tester.enterText(input(controller.name), 'Provider');
      await tester.enterText(input(controller.url), 'h');
      await tester.pump();
      expect(
        controller.subscriptionFocusNode(SubscriptionFormField.url).hasFocus,
        isTrue,
      );
      expect(find.text(l.validationUrlInvalid), findsNothing);
      expect(find.text(l.validationUrlRequired), findsNothing);

      await _tapVisible(tester, input(controller.name));
      await tester.pumpAndSettle();
      expect(find.text(l.validationUrlInvalid), findsOneWidget);
      await tester.enterText(input(controller.url), 'ht');
      await tester.pump();
      expect(find.text(l.validationUrlInvalid), findsOneWidget);
      await tester.enterText(
        input(controller.url),
        'https://provider.example/list',
      );
      await tester.pump();
      expect(find.text(l.validationUrlInvalid), findsNothing);
      expect(
        controller.subscriptionFocusNode(SubscriptionFormField.url).hasFocus,
        isTrue,
      );

      await tester.ensureVisible(input(controller.userAgent));
      await tester.enterText(input(controller.userAgent), '示');
      await tester.pump();
      expect(find.text(l.subscriptionUserAgentInvalid), findsNothing);
      expect(
        controller
            .subscriptionFocusNode(SubscriptionFormField.userAgent)
            .hasFocus,
        isTrue,
      );
      await _tapVisible(tester, input(controller.url));
      await tester.pumpAndSettle();
      expect(find.text(l.subscriptionUserAgentInvalid), findsOneWidget);
      await tester.enterText(input(controller.name), 'Renamed provider');
      await tester.pump();
      expect(find.text(l.subscriptionUserAgentInvalid), findsOneWidget);
      await tester.ensureVisible(input(controller.userAgent));
      await tester.enterText(input(controller.userAgent), 'Example/2.0');
      await tester.pump();
      expect(find.text(l.subscriptionUserAgentInvalid), findsNothing);
      expect(
        controller
            .subscriptionFocusNode(SubscriptionFormField.userAgent)
            .hasFocus,
        isTrue,
      );
      expect(controller.canSubmit(ServerImportAction.subscription), isTrue);
      expect(controller.state.error, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  for (final panel in SubscriptionPanel.values) {
    for (final storedUserAgent in <String?>[null, ' \t ']) {
      final storedLabel = storedUserAgent == null ? 'missing' : 'blank';
      testWidgets(
        'editing $panel subscription displays the default for $storedLabel UA without saving',
        (tester) async {
          PackageInfo.setMockInitialValues(
            appName: 'OneXray',
            packageName: 'net.yuandev.onexray',
            version: '26.10.4',
            buildNumber: '104',
            buildSignature: '',
          );
          final expectedUserAgent =
              'v2rayN/26.10.4 OneXray/26.10.4 '
              '(net.yuandev.onexray; build:104; ${Platform.operatingSystem})';
          var saves = 0;
          final controller = ServerImportController(
            subscriptionId: 7,
            loadSubscription: (_) async => SubscriptionData(
              id: 7,
              name: 'Provider',
              url: 'https://provider.example/list',
              userAgent: storedUserAgent,
              panel: panel.name,
              mode: 'appManaged',
              hwidEnabled: false,
              timestamp: DateTime(2026),
            ),
            saveSubscriptionInput: (_, _) async {
              saves++;
              return SubscriptionUpdateResult.success;
            },
          );
          addTearDown(controller.close);
          await tester.pumpWidget(
            _app(
              Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    await controller.loadSubscription(context);
                    if (!context.mounted) return;
                    await showAppDialog<int>(
                      context,
                      (_) => ServerImportFormPage(
                        controller: controller,
                        action: ServerImportAction.subscription,
                      ),
                    );
                  },
                  child: const Text('Edit source'),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Edit source'));
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pumpAndSettle();

          expect(find.byType(SubscriptionFormView), findsOneWidget);
          expect(controller.state.panel, panel);
          expect(controller.userAgent.text, expectedUserAgent);
          expect(controller.state.userAgent, expectedUserAgent);
          expect(
            find.descendant(
              of: find.byType(SubscriptionFormView),
              matching: find.text(expectedUserAgent),
            ),
            findsOneWidget,
          );
          expect(saves, 0);
          await _tapVisible(tester, find.text('Cancel'));
          await tester.pumpAndSettle();
          expect(find.byType(SubscriptionFormView), findsNothing);
          expect(saves, 0);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('file import keeps loading while subscriptions download', (
    tester,
  ) async {
    final previous = FilePickerPlatform.instance;
    FilePickerPlatform.instance = _SubscriptionFilePicker();
    addTearDown(() => FilePickerPlatform.instance = previous);
    late Completer<void> started;
    late Completer<SubscriptionInsertResult> release;
    await tester.runAsync(() async {
      started = Completer<void>();
      release = Completer<SubscriptionInsertResult>();
    });
    final urls = <String>[];
    final service = ServerImportService(
      subscribe: (link) {
        urls.add(link.url);
        if (!started.isCompleted) started.complete();
        return AppEventBus.instance.trackDownload(() => release.future);
      },
    );
    final controller = ServerImportController(
      service: service,
      loadSubscription: (_) async => null,
    );
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showAppDialog<ServerImportResult>(
              context,
              (_) => ServersImportPage(controller: controller),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Import file'));
      await started.future.timeout(const Duration(seconds: 5));
    });
    await tester.pump();
    try {
      expect(urls, ['https://example.com/personal.txt']);
      expect(controller.state.busy, isTrue);
      expect(controller.state.openingAction, isNull);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('server-import-choice-file')),
          matching: find.byType(ButtonProgressIndicator),
        ),
        findsOneWidget,
      );
    } finally {
      await tester.runAsync(() async {
        release.complete(
          const SubscriptionInsertResult(
            status: SubscriptionUpdateResult.downloadFailed,
            error: HttpException('HTTP 403'),
          ),
        );
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pumpAndSettle();
    }
    expect(urls.length, 3);
    expect(find.textContaining('HTTP 403'), findsNWidgets(3));
    expect(find.byType(ButtonProgressIndicator), findsNothing);
    final fileChoice = tester.widget<SettingRow>(
      find.byKey(const ValueKey('server-import-choice-file')),
    );
    expect(fileChoice.enabled, isTrue);
    expect(fileChoice.onTap, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('node import reports success without confirmation', (
    tester,
  ) async {
    var writes = 0;
    ServerImportResult? result;
    final controller = ServerImportController(
      loadSubscription: (_) async => null,
      service: ServerImportService(
        parse: (_) async => [
          outboundCompanion({'tag': 'local', 'protocol': 'freedom'}),
        ],
        write: (rows) async {
          writes++;
          return ConfigWriteResult(count: rows.length, ids: [1]);
        },
        schedule: (_) {},
      ),
    );
    addTearDown(controller.close);
    controller.text.text = 'vless://local';
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await showAppDialog<ServerImportResult>(
                context,
                (_) => ServerImportFormPage(
                  controller: controller,
                  action: ServerImportAction.paste,
                ),
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await _tapVisible(
      tester,
      find.widgetWithText(FilledButton, 'Import links'),
    );
    await tester.pumpAndSettle();
    expect(writes, 1);
    expect(find.byType(ServerImportPreviewPage), findsNothing);
    expect(result?.count, 1);
    expect(find.byType(ShadToast), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final action in [ServerImportAction.paste, ServerImportAction.json]) {
    testWidgets(
      'node import stays loading through parse and commit ($action)',
      (tester) async {
        final parsed = Completer<void>();
        final written = Completer<ConfigWriteResult>();
        var writes = 0;
        final queued = <int>[];
        final controller = ServerImportController(
          loadSubscription: (_) async => null,
          service: ServerImportService(
            parse: (_) async {
              await parsed.future;
              return [
                outboundCompanion({'tag': 'local', 'protocol': 'freedom'}),
              ];
            },
            validate: (_) async {
              await parsed.future;
              return '';
            },
            write: (_) {
              writes++;
              return written.future;
            },
            schedule: queued.addAll,
          ),
        );
        addTearDown(controller.close);
        controller.text.text = 'vless://local';
        controller.jsonText.text =
            '{"outbounds":[{"tag":"local","protocol":"freedom"}]}';
        ServerImportResult? result;
        await tester.pumpWidget(
          _app(
            Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showAppDialog<ServerImportResult>(
                    context,
                    (_) => ServerImportFormPage(
                      controller: controller,
                      action: action,
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        final submit = find.widgetWithText(
          FilledButton,
          action == ServerImportAction.json ? 'Add' : 'Import links',
        );
        await _tapVisible(tester, submit);
        await tester.pump();
        expect(controller.state.busy, isTrue);
        expect(find.byType(ButtonProgressIndicator), findsOneWidget);
        expect(find.byType(ServerImportPreviewPage), findsNothing);
        expect(writes, 0);
        parsed.complete();
        await tester.pump();
        expect(writes, 1);
        expect(controller.state.busy, isTrue);
        expect(find.byType(ButtonProgressIndicator), findsOneWidget);
        await controller.detect(tester.element(submit), action);
        expect(writes, 1);
        written.complete(const ConfigWriteResult(count: 1, ids: [42]));
        await tester.pumpAndSettle();
        expect(result?.count, 1);
        expect(controller.state.busy, isFalse);
        expect(queued, [42]);
        expect(find.byType(ServerImportPreviewPage), findsNothing);
        expect(find.byType(ServerImportFormPage), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final failure in ['empty', 'parse', 'write']) {
    testWidgets(
      'failed direct node import keeps input and permits retry ($failure)',
      (tester) async {
        var writes = 0;
        final controller = ServerImportController(
          loadSubscription: (_) async => null,
          service: ServerImportService(
            parse: (_) async {
              if (failure == 'parse') {
                throw const FormatException('Invalid input');
              }
              return failure == 'empty'
                  ? []
                  : [
                      outboundCompanion({
                        'tag': 'local',
                        'protocol': 'freedom',
                      }),
                    ];
            },
            write: (_) async {
              writes++;
              throw StateError('Write failed');
            },
          ),
        );
        addTearDown(controller.close);
        controller.text.text = 'vless://local';
        await tester.pumpWidget(
          _app(
            AppDialogFrame(
              child: ServerImportFormPage(
                controller: controller,
                action: ServerImportAction.paste,
              ),
            ),
          ),
        );
        final submit = find.widgetWithText(FilledButton, 'Import links');
        await _tapVisible(tester, submit);
        await tester.pumpAndSettle();
        expect(find.byType(ServerImportPreviewPage), findsNothing);
        expect(find.byType(ServerImportFormPage), findsOneWidget);
        expect(controller.text.text, 'vless://local');
        expect(controller.state.error, isNotNull);
        expect(controller.state.busy, isFalse);
        expect(writes, failure == 'write' ? 1 : 0);
        expect(tester.widget<FilledButton>(submit).onPressed, isNotNull);
        expect(find.byType(ShadToast), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  test('submit availability follows text, HTTPS, and Age state', () async {
    final controller = ServerImportController(
      loadSubscription: (_) async => null,
    );
    addTearDown(controller.close);
    var changes = 0;
    final subscription = controller.stream.listen((_) => changes++);
    addTearDown(subscription.cancel);

    expect(controller.canSubmit(ServerImportAction.paste), isFalse);
    controller.text.text = 'vless://local';
    expect(controller.canSubmit(ServerImportAction.paste), isTrue);
    expect(controller.canSubmit(ServerImportAction.json), isFalse);
    controller.jsonText.text = '{"protocol":"vless"}';
    expect(controller.canSubmit(ServerImportAction.json), isTrue);
    controller.jsonText.text = '  ';
    expect(controller.canSubmit(ServerImportAction.json), isFalse);

    controller.name.text = 'Provider';
    expect(controller.canSubmit(ServerImportAction.subscription), isFalse);
    controller.url.text = 'http://provider.example/list';
    expect(controller.canSubmit(ServerImportAction.subscription), isFalse);
    controller.url.text = 'https://provider.example/list';
    expect(controller.canSubmit(ServerImportAction.subscription), isTrue);
    controller.secretKey.text = 'secret';
    expect(controller.canSubmit(ServerImportAction.subscription), isFalse);
    controller.publicKey.text = 'public';
    expect(controller.canSubmit(ServerImportAction.subscription), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(changes, 8);
  });

  testWidgets(
    'first download respects opt-in and failed retries keep the draft HWID',
    (tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final inputs = <SubscriptionInput>[];
      final subscriptions = SubscriptionService.forTesting(
        database: db,
        schedulePing: (_) {},
        loadRows: (input) async {
          inputs.add(input);
          return const SubscriptionLoadResult(
            status: SubscriptionUpdateResult.hwidRequired,
          );
        },
      );
      final controller = ServerImportController(
        loadSubscription: (_) async => null,
        insertSubscription: subscriptions.insertSubscription,
      );
      addTearDown(controller.close);
      controller.name.text = 'Provider';
      controller.url.text = 'https://provider.example/sub';
      await tester.pumpWidget(
        _app(
          ServerImportFormPage(
            controller: controller,
            action: ServerImportAction.subscription,
          ),
        ),
      );
      final context = tester.element(find.byType(ServerImportFormPage));
      final l = AppLocalizations.of(context)!;
      final firstAttempt = controller.subscribe(context);
      // The form stays busy with a loading spinner while the dialog is open.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(l.subscriptionHwidPromptTitle), findsOneWidget);
      expect(
        find.text(l.subscriptionHwidPromptMessage('Provider')),
        findsOneWidget,
      );
      await tester.tap(
        find.widgetWithText(ShadButton, l.subscriptionHwidPromptDeny),
      );
      await tester.pumpAndSettle();
      await firstAttempt;
      expect(inputs.single.hwidEnabled, isFalse);
      expect(inputs.single.hwid, isNull);
      expect(controller.state.hwidEnabled, isFalse);
      expect(controller.state.error, isNull);

      controller.setHwidEnabled(true);
      await controller.subscribe(context);
      final hwid = inputs.last.hwid;
      expect(inputs.last.hwidEnabled, isTrue);
      expect(hwid, isNotNull);
      expect(controller.state.error, l.subscriptionHwidRequired);
      controller.setHwidEnabled(false);
      controller.setHwidEnabled(true);
      controller.url.text = 'https://provider.example/another-path';
      await controller.subscribe(context);
      expect(inputs.last.hwid, hwid);

      controller.url.clear();
      controller.url.text = 'https://provider.example/retry';
      controller.setHwidEnabled(true);
      await controller.subscribe(context);
      expect(inputs.last.hwid, hwid);

      controller.url.text = 'https://different.example/sub';
      expect(controller.state.hwidEnabled, isFalse);
      final newOriginAttempt = controller.subscribe(context);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(l.subscriptionHwidPromptTitle), findsOneWidget);
      await tester.tap(
        find.widgetWithText(ShadButton, l.subscriptionHwidPromptDeny),
      );
      await tester.pumpAndSettle();
      await newOriginAttempt;
      expect(inputs.last.hwidEnabled, isFalse);
      expect(inputs.last.hwid, hwid);
      controller.setHwidEnabled(true);
      await controller.subscribe(context);
      expect(inputs.last.hwid, hwid);
      expect(controller.state.busy, isFalse);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'allowing HWID in prompt enables draft HWID, retries once, and imports on success',
    (tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final inputs = <SubscriptionInput>[];
      final subscriptions = SubscriptionService.forTesting(
        database: db,
        schedulePing: (_) {},
        loadRows: (input) async {
          inputs.add(input);
          if (!input.hwidEnabled) {
            return const SubscriptionLoadResult(
              status: SubscriptionUpdateResult.hwidRequired,
            );
          }
          return SubscriptionLoadResult(
            status: SubscriptionUpdateResult.success,
            rows: [
              outboundCompanion({'tag': 'Node 1', 'protocol': 'vless'}),
              outboundCompanion({'tag': 'Node 2', 'protocol': 'vless'}),
              outboundCompanion({'tag': 'Node 3', 'protocol': 'vless'}),
            ],
          );
        },
      );
      final controller = ServerImportController(
        loadSubscription: db.subscriptionDao.searchRow,
        insertSubscription: subscriptions.insertSubscription,
      );
      addTearDown(controller.close);
      controller.name.text = 'Strict Sub';
      controller.url.text = 'https://strict.example/sub';
      ServerImportResult? popped;
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                popped = await Navigator.of(context).push<ServerImportResult>(
                  MaterialPageRoute(
                    builder: (_) => ServerImportFormPage(
                      controller: controller,
                      action: ServerImportAction.subscription,
                    ),
                  ),
                );
              },
              child: const Text('Open form'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open form'));
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(ServerImportFormPage));
      final l = AppLocalizations.of(context)!;

      final submit = controller.subscribe(context);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(l.subscriptionHwidPromptTitle), findsOneWidget);
      await tester.tap(
        find.widgetWithText(ShadButton, l.subscriptionHwidPromptAllow),
      );
      await tester.pumpAndSettle();
      await submit;

      expect(inputs, hasLength(2));
      expect(inputs[0].hwidEnabled, isFalse);
      expect(inputs[0].hwid, isNull);
      expect(inputs[1].hwidEnabled, isTrue);
      expect(inputs[1].hwid, isNotNull);
      expect(controller.state.hwidEnabled, isTrue);
      expect(popped?.subscriptionId, greaterThan(0));
      expect(popped?.count, 3);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'allowing HWID keeps draft toggle and UUID when retry fails and never loops',
    (tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final inputs = <SubscriptionInput>[];
      final subscriptions = SubscriptionService.forTesting(
        database: db,
        schedulePing: (_) {},
        loadRows: (input) async {
          inputs.add(input);
          if (!input.hwidEnabled) {
            return const SubscriptionLoadResult(
              status: SubscriptionUpdateResult.hwidRequired,
            );
          }
          return const SubscriptionLoadResult(
            status: SubscriptionUpdateResult.hwidLimitReached,
          );
        },
      );
      final controller = ServerImportController(
        loadSubscription: (_) async => null,
        insertSubscription: subscriptions.insertSubscription,
      );
      addTearDown(controller.close);
      controller.name.text = 'Strict Sub';
      controller.url.text = 'https://strict.example/sub';
      await tester.pumpWidget(
        _app(
          ServerImportFormPage(
            controller: controller,
            action: ServerImportAction.subscription,
          ),
        ),
      );
      final context = tester.element(find.byType(ServerImportFormPage));
      final l = AppLocalizations.of(context)!;

      final submit = controller.subscribe(context);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(
        find.widgetWithText(ShadButton, l.subscriptionHwidPromptAllow),
      );
      await tester.pumpAndSettle();
      await submit;

      expect(inputs, hasLength(2));
      expect(inputs[1].hwidEnabled, isTrue);
      expect(inputs[1].hwid, isNotNull);
      expect(controller.state.hwidEnabled, isTrue);
      expect(controller.state.error, l.subscriptionHwidLimitReached);
      expect(find.text(l.subscriptionHwidPromptTitle), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'allowing HWID after editing the draft to a different origin never enables HWID for the new origin',
    (tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final firstRequest = Completer<SubscriptionLoadResult>();
      final inputs = <SubscriptionInput>[];
      final subscriptions = SubscriptionService.forTesting(
        database: db,
        schedulePing: (_) {},
        loadRows: (input) async {
          inputs.add(input);
          if (inputs.length == 1) return firstRequest.future;
          if (input.url == 'https://provider-a.example/sub') {
            return const SubscriptionLoadResult(
              status: SubscriptionUpdateResult.hwidLimitReached,
            );
          }
          return SubscriptionLoadResult(
            status: SubscriptionUpdateResult.success,
            rows: [
              outboundCompanion({'tag': 'Node B', 'protocol': 'vless'}),
            ],
          );
        },
      );
      final controller = ServerImportController(
        loadSubscription: db.subscriptionDao.searchRow,
        insertSubscription: subscriptions.insertSubscription,
      );
      addTearDown(controller.close);
      controller.name.text = 'Provider A';
      controller.url.text = 'https://provider-a.example/sub';
      await tester.pumpWidget(
        _app(
          ServerImportFormPage(
            controller: controller,
            action: ServerImportAction.subscription,
          ),
        ),
      );
      final context = tester.element(find.byType(ServerImportFormPage));
      final l = AppLocalizations.of(context)!;

      final firstSubmit = controller.subscribe(context);
      await tester.pump();
      // Edit URL to Provider B while Provider A's request is still in flight.
      controller.url.text = 'https://provider-b.example/sub';
      firstRequest.complete(
        const SubscriptionLoadResult(
          status: SubscriptionUpdateResult.hwidRequired,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(l.subscriptionHwidPromptTitle), findsOneWidget);
      await tester.tap(
        find.widgetWithText(ShadButton, l.subscriptionHwidPromptAllow),
      );
      await tester.pumpAndSettle();
      await firstSubmit;

      expect(inputs, hasLength(2));
      expect(inputs[1].url, 'https://provider-a.example/sub');
      expect(inputs[1].hwidEnabled, isTrue);
      expect(inputs[1].hwid, isNotNull);
      // Provider B's draft must remain opted-out without inheriting A's UUID.
      expect(controller.state.hwidEnabled, isFalse);

      await controller.subscribe(context);
      await tester.pumpAndSettle();
      expect(inputs, hasLength(3));
      expect(inputs[2].url, 'https://provider-b.example/sub');
      expect(inputs[2].hwidEnabled, isFalse);
      expect(inputs[2].hwid, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'batch paste retries reuse opted-in HWID and UUID without prompting again',
    (tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      var strictShouldFailWithLimit = true;
      final strictInputs = <SubscriptionInput>[];
      final subscriptions = SubscriptionService.forTesting(
        database: db,
        schedulePing: (_) {},
        loadRows: (input) async {
          if (input.url == 'https://strict.example/sub') {
            strictInputs.add(input);
            if (!input.hwidEnabled) {
              return const SubscriptionLoadResult(
                status: SubscriptionUpdateResult.hwidRequired,
              );
            }
            if (strictShouldFailWithLimit) {
              return const SubscriptionLoadResult(
                status: SubscriptionUpdateResult.hwidLimitReached,
              );
            }
          }
          return SubscriptionLoadResult(
            status: SubscriptionUpdateResult.success,
            rows: [
              outboundCompanion({'tag': input.name, 'protocol': 'vless'}),
            ],
          );
        },
      );
      final controller = ServerImportController(
        service: ServerImportService(
          database: db,
          subscriptions: subscriptions,
        ),
        loadSubscription: db.subscriptionDao.searchRow,
      );
      addTearDown(controller.close);
      controller.text.text =
          'https://ok.example/sub#OK\nhttps://strict.example/sub#Strict';
      await tester.pumpWidget(
        _app(
          ServerImportFormPage(
            controller: controller,
            action: ServerImportAction.paste,
          ),
        ),
      );
      final context = tester.element(find.byType(ServerImportFormPage));
      final l = AppLocalizations.of(context)!;

      // First batch attempt: OK succeeds, Strict prompts HWID -> Allow -> retry hits device limit.
      final firstDetect = controller.detect(context, ServerImportAction.paste);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(l.subscriptionHwidPromptTitle), findsOneWidget);
      await tester.tap(
        find.widgetWithText(ShadButton, l.subscriptionHwidPromptAllow),
      );
      await tester.pumpAndSettle();
      await firstDetect;

      expect(strictInputs, hasLength(2));
      expect(strictInputs[0].hwidEnabled, isFalse);
      expect(strictInputs[1].hwidEnabled, isTrue);
      final generatedHwid = strictInputs[1].hwid;
      expect(generatedHwid, isNotNull);

      // Retry batch after freeing a slot: Strict reuses the exact same UUID without prompting again.
      strictShouldFailWithLimit = false;
      await controller.detect(context, ServerImportAction.paste);
      await tester.pumpAndSettle();
      expect(find.text(l.subscriptionHwidPromptTitle), findsNothing);
      expect(strictInputs, hasLength(3));
      expect(strictInputs[2].hwidEnabled, isTrue);
      expect(strictInputs[2].hwid, generatedHwid);
      final rows = await db.subscriptionDao.allRows;
      final savedStrict = rows.singleWhere(
        (row) => row.url == 'https://strict.example/sub',
      );
      expect(savedStrict.hwidEnabled, isTrue);
      expect(savedStrict.hwid, generatedHwid);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'declining HWID in batch paste cancels cleanly without rendering a red Cancel error',
    (tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final subscriptions = SubscriptionService.forTesting(
        database: db,
        schedulePing: (_) {},
        loadRows: (_) async => const SubscriptionLoadResult(
          status: SubscriptionUpdateResult.hwidRequired,
        ),
      );
      final controller = ServerImportController(
        service: ServerImportService(
          database: db,
          subscriptions: subscriptions,
        ),
        loadSubscription: db.subscriptionDao.searchRow,
      );
      addTearDown(controller.close);
      controller.text.text = 'https://strict-a.example/sub#StrictA\nhttps://strict-b.example/sub#StrictB';
      await tester.pumpWidget(
        _app(
          ServerImportFormPage(
            controller: controller,
            action: ServerImportAction.paste,
          ),
        ),
      );
      final context = tester.element(find.byType(ServerImportFormPage));
      final l = AppLocalizations.of(context)!;

      final detect = controller.detect(context, ServerImportAction.paste);
      for (final name in ['StrictA', 'StrictB']) {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.text(l.subscriptionHwidPromptMessage(name)),
          findsOneWidget,
        );
        await tester.tap(
          find.widgetWithText(ShadButton, l.subscriptionHwidPromptDeny).last,
        );
        await tester.pump(const Duration(milliseconds: 300));
      }
      await tester.pumpAndSettle();
      await detect;

      expect(controller.state.subscriptionImports, isEmpty);
      expect(find.textContaining('StrictA:'), findsNothing);
      expect(find.textContaining('StrictB:'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'partial batch paste with declined HWID stays open, preserves committed result, and completes on retry',
    (tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      var okLoads = 0;
      final subscriptions = SubscriptionService.forTesting(
        database: db,
        schedulePing: (_) {},
        loadRows: (input) async {
          if (input.url == 'https://strict.example/sub' && !input.hwidEnabled) {
            return const SubscriptionLoadResult(
              status: SubscriptionUpdateResult.hwidRequired,
            );
          }
          if (input.url == 'https://ok.example/sub') {
            okLoads++;
          }
          return SubscriptionLoadResult(
            status: SubscriptionUpdateResult.success,
            rows: [
              outboundCompanion({'tag': input.name, 'protocol': 'vless'}),
            ],
          );
        },
      );
      final controller = ServerImportController(
        service: ServerImportService(
          database: db,
          subscriptions: subscriptions,
        ),
        loadSubscription: db.subscriptionDao.searchRow,
      );
      addTearDown(controller.close);
      controller.text.text =
          'https://ok.example/sub#OK\nhttps://strict.example/sub#Strict';
      ServerImportResult? poppedResult;
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                poppedResult = await Navigator.of(context)
                    .push<ServerImportResult>(
                      MaterialPageRoute(
                        builder: (_) => ServerImportFormPage(
                          controller: controller,
                          action: ServerImportAction.paste,
                        ),
                      ),
                    );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(ServerImportFormPage));
      final l = AppLocalizations.of(context)!;

      // First submit: OK succeeds, Strict prompts HWID -> Deny.
      await tester.tap(
        find.widgetWithText(FilledButton, l.prototypeImportLinks),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.text(l.subscriptionHwidPromptMessage('Strict')),
        findsOneWidget,
      );
      await tester.tap(
        find.widgetWithText(ShadButton, l.subscriptionHwidPromptDeny).last,
      );
      await tester.pumpAndSettle();

      // The form stays open with OK recorded and no red cancellation error for Strict.
      expect(find.byType(ServerImportFormPage), findsOneWidget);
      expect(poppedResult, isNull);
      expect(okLoads, 1);
      expect(controller.state.committedResult?.subscriptionCount, 1);
      expect(controller.state.subscriptionImports, hasLength(1));
      expect(controller.state.subscriptionImports.single.name, 'OK');
      expect(find.textContaining('Strict:'), findsNothing);

      // Retry: OK is skipped, Strict prompts again -> Allow completes and pops.
      await tester.tap(
        find.widgetWithText(FilledButton, l.prototypeImportLinks),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.text(l.subscriptionHwidPromptMessage('Strict')),
        findsOneWidget,
      );
      await tester.tap(
        find.widgetWithText(ShadButton, l.subscriptionHwidPromptAllow).last,
      );
      await tester.pumpAndSettle();

      expect(find.byType(ServerImportFormPage), findsNothing);
      expect(okLoads, 1);
      expect(poppedResult?.subscriptionCount, 2);
      expect(poppedResult?.count, 2);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Back returns to methods; Cancel closes only the import wizard', (
    tester,
  ) async {
    _mobileViewport(tester);
    var completed = false;
    ServerImportResult? result;
    var clipboardReads = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.getData') {
          clipboardReads++;
          return {'text': 'Do not read automatically'};
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await Navigator.of(context).push<ServerImportResult>(
                MaterialPageRoute(builder: (_) => const ServersImportPage()),
              );
              completed = true;
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste link'));
    await tester.pumpAndSettle();
    expect(find.byType(ServerImportFormPage), findsOneWidget);
    final controller = tester
        .widget<ServerImportFormPage>(find.byType(ServerImportFormPage))
        .controller;
    expect(controller.text.text, isEmpty);
    expect(clipboardReads, 0);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Add servers to OneXray'), findsOneWidget);
    expect(completed, isFalse);

    await tester.tap(find.text('Paste link'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ServerImportFormPage>(find.byType(ServerImportFormPage))
          .controller,
      same(controller),
    );
    expect(find.byTooltip('Close dialog'), findsNothing);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(completed, isTrue);
    expect(result, isNull);
    expect(find.byType(ServerImportFormPage), findsNothing);
    expect(find.text('Add servers to OneXray'), findsNothing);
    expect(find.text('Open'), findsOneWidget);
    expect(Navigator.of(tester.element(find.text('Open'))).canPop(), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'node import writes directly and unwinds form and method dialogs',
    (tester) async {
      _mobileViewport(tester);
      var writes = 0;
      var completed = false;
      final controller = ServerImportController(
        loadSubscription: (_) async => null,
        service: ServerImportService(
          parse: (_) async => [
            outboundCompanion({'tag': 'local', 'protocol': 'freedom'}),
          ],
          write: (_) async {
            writes++;
            return const ConfigWriteResult(count: 1, ids: [1]);
          },
          schedule: (_) {},
        ),
      );
      addTearDown(controller.close);
      controller.text.text = 'vless://local';
      await tester.pumpWidget(_wizard(controller, (_) => completed = true));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paste route'));
      await tester.pumpAndSettle();
      await _tapVisible(
        tester,
        find.widgetWithText(FilledButton, 'Import links'),
      );
      await tester.pumpAndSettle();
      expect(completed, isTrue);
      expect(writes, 1);
      expect(find.byType(ServerImportPreviewPage), findsNothing);
      expect(find.byType(ServerImportFormPage), findsNothing);
      expect(find.text('Choose method'), findsNothing);
      expect(Navigator.of(tester.element(find.text('Open'))).canPop(), isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'configuration preview Back and retry keep subscriptions; Cancel reports completed imports',
    (tester) async {
      var imported = 0;
      var writes = 0;
      ServerImportResult? result;
      final service = _ConfigurationImportService(
        subscribe: (_) async {
          imported++;
          return const SubscriptionInsertResult(
            status: SubscriptionUpdateResult.success,
            subId: 7,
            count: 2,
          );
        },
        write: (_) async {
          writes++;
          throw StateError('The user cancelled');
        },
      );
      final controller = ServerImportController(
        service: service,
        loadSubscription: (_) async => SubscriptionData(
          id: 7,
          name: 'Provider',
          url: 'https://provider.example/list',
          timestamp: DateTime(2026),
          panel: SubscriptionPanel.remnawave.name,
          mode: SubscriptionMode.providerManaged.name,
          hwidEnabled: false,
        ),
      );
      addTearDown(controller.close);
      controller.text.text =
          'https://provider.example/list#Provider\n${_rawLink()}';
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await Navigator.of(context).push<ServerImportResult>(
                  MaterialPageRoute(
                    builder: (_) => AppDialogFrame(
                      child: ServerImportFormPage(
                        controller: controller,
                        action: ServerImportAction.paste,
                      ),
                    ),
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await _tapVisible(
        tester,
        find.widgetWithText(FilledButton, 'Import links'),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ServerImportPreviewPage), findsOneWidget);
      expect(find.text('1 subscriptions imported.'), findsOneWidget);
      final l = AppLocalizations.of(
        tester.element(find.byType(ServerImportPreviewPage)),
      )!;
      expect(
        find.text('Provider: ${l.providerConfigurationCount(2)}'),
        findsOneWidget,
      );
      expect(find.text('Provider: ${l.prototypeUsableNodes(2)}'), findsNothing);
      expect(find.text('Pending confirmation'), findsOneWidget);
      expect(find.text('Imported links'), findsNothing);
      expect(find.byIcon(LucideIcons.circleCheck), findsNothing);
      expect(imported, 1);
      expect(writes, 0);
      controller.closePage(
        tester.element(find.byType(ServerImportPreviewPage)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ServerImportFormPage), findsOneWidget);
      expect(result, isNull);
      await _tapVisible(
        tester,
        find.widgetWithText(FilledButton, 'Import links'),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ServerImportPreviewPage), findsOneWidget);
      expect(imported, 1);
      await _tapVisible(tester, find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(result?.count, 2);
      expect(result?.subscriptionCount, 1);
      expect(imported, 1);
      expect(writes, 0);
      expect(tester.takeException(), isNull);
    },
  );

  for (final metadata in ['ordinary', 'missing', 'unavailable']) {
    testWidgets(
      'mixed import uses the committed subscription type or neutral feedback ($metadata)',
      (tester) async {
        ServerImportResult? result;
        var writes = 0;
        final controller = ServerImportController(
          service: _ConfigurationImportService(
            subscribe: (_) async => const SubscriptionInsertResult(
              status: SubscriptionUpdateResult.success,
              subId: 7,
              count: 2,
            ),
            write: (_) async {
              writes++;
              throw StateError('Unconfirmed local content must not be saved');
            },
          ),
          loadSubscription: (_) async {
            if (metadata == 'unavailable') {
              throw StateError('Subscription metadata is unavailable');
            }
            if (metadata == 'missing') {
              return null;
            }
            return SubscriptionData(
              id: 7,
              name: 'Provider',
              url: 'https://provider.example/list',
              timestamp: DateTime(2026),
              panel: SubscriptionPanel.generic.name,
              mode: SubscriptionMode.appManaged.name,
              hwidEnabled: false,
            );
          },
        );
        addTearDown(controller.close);
        controller.text.text =
            'https://provider.example/list#Provider\n${_rawLink()}';
        await tester.pumpWidget(_wizard(controller, (value) => result = value));
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Paste route'));
        await tester.pumpAndSettle();
        await _tapVisible(
          tester,
          find.widgetWithText(FilledButton, 'Import links'),
        );
        await tester.pumpAndSettle();
        final l = AppLocalizations.of(
          tester.element(find.byType(ServerImportPreviewPage)),
        )!;
        expect(
          find.text(
            'Provider: ${metadata == "ordinary" ? l.prototypeUsableNodes(2) : l.prototypeSubscriptionSaved}',
          ),
          findsOneWidget,
        );
        expect(
          find.text('Provider: ${l.providerConfigurationCount(2)}'),
          findsNothing,
        );
        if (metadata != 'ordinary') {
          expect(
            find.text('Provider: ${l.prototypeUsableNodes(2)}'),
            findsNothing,
          );
        }
        await _tapVisible(tester, find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(result?.count, 2);
        expect(result?.subscriptionCount, 1);
        expect(writes, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'multiple subscription imports report sources without calling configurations nodes',
    (tester) async {
      ServerImportResult? result;
      final controller = ServerImportController(
        service: ServerImportService(
          subscribe: (link) async => SubscriptionInsertResult(
            status: SubscriptionUpdateResult.success,
            subId: link.name == 'Provider' ? 7 : 8,
            count: 2,
          ),
        ),
        loadSubscription: (id) async => SubscriptionData(
          id: id,
          name: id == 7 ? 'Provider' : 'Ordinary',
          url: 'https://provider.example/$id',
          timestamp: DateTime(2026),
          panel: SubscriptionPanel.generic.name,
          mode:
              (id == 7
                      ? SubscriptionMode.providerManaged
                      : SubscriptionMode.appManaged)
                  .name,
          hwidEnabled: false,
        ),
      );
      addTearDown(controller.close);
      controller.text.text = 'https://provider.example/configurations#Provider\nhttps://provider.example/nodes#Ordinary';
      await tester.pumpWidget(_wizard(controller, (value) => result = value));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paste route'));
      await tester.pumpAndSettle();
      final l = AppLocalizations.of(
        tester.element(find.byType(ServerImportFormPage)),
      )!;
      await _tapVisible(
        tester,
        find.widgetWithText(FilledButton, 'Import links'),
      );
      await tester.pumpAndSettle();
      expect(result?.count, 4);
      expect(result?.subscriptionCount, 2);
      expect(find.text(l.prototypeSubscriptionsImported(2)), findsOneWidget);
      expect(find.text(l.prototypeUsableNodes(4)), findsNothing);
      expect(
        controller.state.subscriptionImportModes[7],
        SubscriptionMode.providerManaged,
      );
      expect(
        controller.state.subscriptionImportModes[8],
        SubscriptionMode.appManaged,
      );
      expect(find.byType(ServerImportFormPage), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  for (final editing in [false, true]) {
    testWidgets(
      '${editing ? "editing" : "adding"} keeps duplicate URL feedback on its field until the URL changes',
      (tester) async {
        var status = SubscriptionUpdateResult.duplicateUrl;
        var attempts = 0;
        final controller = ServerImportController(
          subscriptionId: editing ? 7 : null,
          loadSubscription: (_) async => null,
          saveSubscriptionInput: (_, _) async {
            attempts++;
            return status;
          },
          insertSubscription: (input, {confirmOrdinary, confirmHwid}) async {
            attempts++;
            return SubscriptionInsertResult(status: status);
          },
        );
        addTearDown(controller.close);
        controller.name.text = 'Provider';
        controller.url.text = 'https://provider.example/list';
        controller.userAgent.text = 'Example/1.0';
        await tester.pumpWidget(
          _app(
            ServerImportFormPage(
              controller: controller,
              action: ServerImportAction.subscription,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final l = AppLocalizations.of(
          tester.element(find.byType(ServerImportFormPage)),
        )!;
        final submit = find
            .text(editing ? l.prototypeSave : l.prototypeAddSubscription)
            .last;
        await _tapVisible(tester, submit);
        await tester.pumpAndSettle();
        expect(attempts, 1);
        expect(controller.state.error, isNull);
        expect(find.text(l.validationUrlDuplicate), findsOneWidget);
        expect(
          tester
              .widget<SubscriptionFormView>(find.byType(SubscriptionFormView))
              .urlErrorText,
          l.validationUrlDuplicate,
        );
        expect(
          controller.subscriptionFocusNode(SubscriptionFormField.url).hasFocus,
          isTrue,
        );
        await tester.pump(const Duration(seconds: 3));
        controller.name.text = 'Renamed draft';
        controller.userAgent.text = 'Example/2.0';
        controller.secretKey.text = 'secret';
        controller.publicKey.text = 'public';
        await controller.setPanel(SubscriptionPanel.remnawave);
        controller.setMode(SubscriptionMode.providerManaged);
        controller.url.selection = const TextSelection.collapsed(offset: 0);
        await tester.pump();
        expect(find.text(l.validationUrlDuplicate), findsOneWidget);
        expect(controller.canSubmit(ServerImportAction.subscription), isTrue);

        controller.url.text = 'https://provider.example/another-list';
        await tester.pump();
        expect(find.text(l.validationUrlDuplicate), findsNothing);
        expect(controller.state.subscriptionFieldProblem, isNull);
        expect(controller.name.text, 'Renamed draft');
        expect(controller.userAgent.text, 'Example/2.0');
        expect(controller.secretKey.text, 'secret');
        expect(controller.state.panel, SubscriptionPanel.remnawave);
        expect(controller.state.mode, SubscriptionMode.providerManaged);

        status = SubscriptionUpdateResult.downloadFailed;
        await _tapVisible(tester, submit);
        await tester.pumpAndSettle();
        expect(attempts, 2);
        expect(controller.state.error, l.subscriptionDownloadFailed);
        expect(find.text(l.subscriptionDownloadFailed), findsOneWidget);
        expect(
          tester
              .widget<SubscriptionFormView>(find.byType(SubscriptionFormView))
              .urlErrorText,
          isNull,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('an old duplicate URL result does not mark a new draft', (
    tester,
  ) async {
    final saved = Completer<SubscriptionUpdateResult>();
    final controller = ServerImportController(
      subscriptionId: 7,
      loadSubscription: (_) async => null,
      saveSubscriptionInput: (_, _) => saved.future,
    );
    addTearDown(controller.close);
    controller.name.text = 'Provider';
    controller.url.text = 'https://provider.example/list';
    controller.userAgent.text = 'Example/1.0';
    await tester.pumpWidget(
      _app(
        ServerImportFormPage(
          controller: controller,
          action: ServerImportAction.subscription,
        ),
      ),
    );
    final l = AppLocalizations.of(
      tester.element(find.byType(ServerImportFormPage)),
    )!;
    await _tapVisible(tester, find.text(l.prototypeSave));
    await tester.pump();
    controller.url.text = 'https://provider.example/new-list';
    saved.complete(SubscriptionUpdateResult.duplicateUrl);
    await tester.pumpAndSettle();
    expect(controller.state.subscriptionFieldProblem, isNull);
    expect(controller.state.error, isNull);
    expect(find.text(l.validationUrlDuplicate), findsNothing);
    expect(controller.canSubmit(ServerImportAction.subscription), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('correcting a field before the next frame does not steal focus', (
    tester,
  ) async {
    final controller = ServerImportController(
      subscriptionId: 7,
      loadSubscription: (_) async => null,
      saveSubscriptionInput: (_, _) async =>
          SubscriptionUpdateResult.duplicateUrl,
    );
    addTearDown(controller.close);
    controller.name.text = 'Provider';
    controller.url.text = 'https://provider.example/list';
    controller.userAgent.text = 'Example/1.0';
    await tester.pumpWidget(
      _app(
        ServerImportFormPage(
          controller: controller,
          action: ServerImportAction.subscription,
        ),
      ),
    );
    final nameFocus = controller.subscriptionFocusNode(
      SubscriptionFormField.name,
    );
    final urlFocus = controller.subscriptionFocusNode(
      SubscriptionFormField.url,
    );
    nameFocus.requestFocus();
    await tester.pump();
    expect(nameFocus.hasFocus, isTrue);
    await controller.subscribe(
      tester.element(find.byType(ServerImportFormPage)),
    );
    expect(
      controller.state.subscriptionFieldProblem,
      SubscriptionUpdateResult.duplicateUrl,
    );
    // Correct the draft while the old error's focus callback is still queued.
    controller.url.text = 'https://provider.example/new-list';
    await tester.pumpAndSettle();
    expect(controller.state.subscriptionFieldProblem, isNull);
    expect(nameFocus.hasFocus, isTrue);
    expect(urlFocus.hasFocus, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('editing reuses the complete Age form and only saves metadata', (
    tester,
  ) async {
    SubscriptionInput? saved;
    int? savedId;
    int? routeResult;
    final saveCompletion = Completer<SubscriptionUpdateResult>();
    final controller = ServerImportController(
      subscriptionId: 7,
      loadSubscription: (_) async => SubscriptionData(
        panel: 'generic',
        mode: 'appManaged',
        id: 7,
        name: 'Provider',
        url: 'https://provider.example/list',
        userAgent: 'Example/old',
        ageSecretKey: 'secret',
        agePublicKey: 'public',
        hwidEnabled: true,
        hwid: 'saved-device-id',
        timestamp: DateTime(2026),
      ),
      saveSubscriptionInput: (id, input) async {
        savedId = id;
        saved = input;
        return saveCompletion.future;
      },
      modeAvailability: (_) async => const SubscriptionModeAvailability(
        count: 1,
        selectedCompatible: true,
      ),
    );
    addTearDown(controller.close);
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              routeResult = await Navigator.of(context).push<int>(
                MaterialPageRoute(
                  builder: (_) => AppDialogFrame(
                    child: ServerImportFormPage(
                      controller: controller,
                      action: ServerImportAction.subscription,
                    ),
                  ),
                ),
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await controller.loadSubscription(
      tester.element(find.byType(ServerImportFormPage)),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SubscriptionFormView), findsOneWidget);
    expect(
      find.text('Changes apply to future updates, not the running connection.'),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text(
          'Changes apply to future updates, not the running connection.',
        ),
      ),
      findsNothing,
    );
    expect(controller.secretKey.text, 'secret');
    expect(controller.publicKey.text, 'public');
    expect(controller.userAgent.text, 'Example/old');
    expect(controller.state.hwidEnabled, isTrue);
    controller.toggleSecret();
    expect(controller.state.obscureSecret, false);
    controller.name.text = 'Renamed';
    controller.url.text = 'https://different.example/list';
    controller.userAgent.text = 'Example/new';
    expect(controller.state.hwidEnabled, isFalse);
    controller.setHwidEnabled(true);
    await _tapVisible(tester, find.text('Save'));
    await tester.pump();
    expect(find.text('Save'), findsOneWidget);
    expect(find.byType(ButtonProgressIndicator), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(
      tester
          .widgetList<ShadInput>(find.byType(ShadInput))
          .every((input) => input.enabled),
      isTrue,
    );
    expect(controller.state.canClose, isFalse);
    controller.name.text = 'Another draft';
    expect(saved?.name, 'Renamed');
    saveCompletion.complete(SubscriptionUpdateResult.success);
    await tester.pumpAndSettle();
    expect(savedId, 7);
    expect(saved?.name, 'Renamed');
    expect(saved?.url, 'https://different.example/list');
    expect(saved?.userAgent, 'Example/new');
    expect(saved?.ageSecretKey, 'secret');
    expect(saved?.agePublicKey, 'public');
    expect(saved?.hwidEnabled, isTrue);
    expect(saved?.hwid, 'saved-device-id');
    expect(routeResult, 7);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'loading subscription preserves input and does not block closing',
    (tester) async {
      final loaded = Completer<SubscriptionData?>();
      final controller = ServerImportController(
        subscriptionId: 7,
        loadSubscription: (_) => loaded.future,
      );
      addTearDown(controller.close);
      await tester.pumpWidget(
        _app(
          ServerImportFormPage(
            controller: controller,
            action: ServerImportAction.subscription,
          ),
        ),
      );
      final pending = controller.loadSubscription(
        tester.element(find.byType(ServerImportFormPage)),
      );
      await tester.pump();
      expect(controller.state.canClose, isTrue);
      expect(controller.state.submitting, isFalse);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byType(ButtonProgressIndicator), findsNothing);
      controller.name.text = 'Typed while loading';
      loaded.complete(
        SubscriptionData(
          panel: 'generic',
          mode: 'appManaged',
          id: 7,
          name: 'Provider',
          hwidEnabled: false,
          url: 'https://provider.example/list',
          timestamp: DateTime(2026),
        ),
      );
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await pending;
      await tester.pumpAndSettle();
      expect(controller.name.text, 'Typed while loading');
      expect(controller.url.text, 'https://provider.example/list');
      expect(tester.takeException(), isNull);
    },
  );

  for (final (nodeCount, exit) in [
    (1, 'done'),
    (1, 'system'),
    (1, 'barrier'),
    (0, 'done'),
  ]) {
    testWidgets(
      '${nodeCount == 0 ? "failed" : "partial"} local completion returns committed results without rewriting ($exit)',
      (tester) async {
        _mobileViewport(tester);
        var writes = 0;
        var downloads = 0;
        ServerImportResult? result;
        final service = ServerImportService(
          write: (rows) async {
            writes++;
            return ConfigWriteResult(count: rows.length, ids: [1]);
          },
          schedule: (_) {},
          writeGeoData: (_) async {
            downloads++;
            return false;
          },
        );
        final controller = ServerImportController(
          service: service,
          loadSubscription: (_) async => null,
        );
        addTearDown(controller.close);
        final preview = ServerImportPreview(
          [
            if (nodeCount > 0)
              outboundCompanion({'tag': 'local', 'protocol': 'freedom'}),
          ],
          geoData: [
            const OneXrayGeoDataLink(
              name: 'Data source',
              type: GeoDataType.domain,
              url: 'https://data.example/list.dat',
            ),
          ],
        );
        await tester.pumpWidget(
          _app(
            Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showAppDialog<ServerImportResult>(
                    context,
                    (_) => ServerImportPreviewPage(
                      controller: controller,
                      preview: preview,
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        expect(find.text('Pending confirmation'), findsOneWidget);
        expect(find.text('Imported links'), findsNothing);
        expect(find.byIcon(LucideIcons.circleCheck), findsNothing);
        await _tapVisible(tester, find.text('Confirm add'));
        await tester.pumpAndSettle();
        expect(find.text('Pending confirmation'), findsNothing);
        final l = AppLocalizations.of(
          tester.element(find.byType(ServerImportPreviewPage)),
        )!;
        expect(find.text(l.importPreviewIncomplete), findsOneWidget);
        expect(
          find.text(l.importPreviewResultSummary(nodeCount, 1)),
          findsOneWidget,
        );
        expect(find.text('Imported links'), findsNothing);
        expect(find.byIcon(LucideIcons.circleCheck), findsNothing);
        expect(find.byIcon(LucideIcons.triangleAlert), findsOneWidget);
        expect(
          find.text('Servers added'),
          nodeCount > 0 ? findsOneWidget : findsNothing,
        );
        expect(find.text(l.resultFailed), findsOneWidget);
        expect(find.text('Data source'), findsOneWidget);
        expect(find.text('Done'), findsOneWidget);
        expect(controller.state.committedResult?.writeFailureCount, 1);
        if (exit == 'done') {
          await _tapVisible(tester, find.text('Done'));
        } else if (exit == 'system') {
          await Navigator.of(
            tester.element(find.byType(ServerImportPreviewPage)),
          ).maybePop();
        } else {
          await tester.tapAt(const Offset(5, 5));
        }
        await tester.pumpAndSettle();
        expect(find.byType(ServerImportPreviewPage), findsNothing);
        expect(result?.count, nodeCount);
        expect(result?.writeFailureCount, 1);
        expect(writes, nodeCount);
        expect(downloads, 1);
        expect(
          Navigator.of(tester.element(find.text('Open'))).canPop(),
          isFalse,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'new subscription submits mode and reports the saved resource type',
    (tester) async {
      for (final (mode, savedMode) in const [
        (null, SubscriptionMode.appManaged),
        (null, SubscriptionMode.providerManaged),
        (SubscriptionMode.providerManaged, SubscriptionMode.providerManaged),
        (SubscriptionMode.appManaged, SubscriptionMode.appManaged),
      ]) {
        SubscriptionInput? submitted;
        int? openedSourceId;
        final controller = ServerImportController(
          loadSubscription: (_) async => SubscriptionData(
            id: 8,
            name: 'Provider',
            url: 'https://example.test/subscription',
            timestamp: DateTime(2026),
            panel: SubscriptionPanel.remnawave.name,
            mode: savedMode.name,
            hwidEnabled: false,
          ),
          insertSubscription: (input, {confirmOrdinary, confirmHwid}) async {
            submitted = input;
            return const SubscriptionInsertResult(
              status: SubscriptionUpdateResult.success,
              subId: 8,
              count: 3,
            );
          },
          chooseConfiguration: (context, {sourceId}) async {
            expect(context.mounted, isTrue);
            expect(Navigator.of(context).canPop(), isFalse);
            openedSourceId = sourceId;
          },
        );
        controller.name.text = 'Provider';
        controller.url.text = 'https://example.test/subscription';
        controller.userAgent.text = 'Example/test';
        controller.setPanel(SubscriptionPanel.remnawave);
        controller.setMode(mode);
        await tester.pumpWidget(
          _app(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppDialog<ServerImportResult>(
                  context,
                  (_) => ServerImportFormPage(
                    controller: controller,
                    action: ServerImportAction.subscription,
                  ),
                ),
                child: const Text('Add source'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Add source'));
        await tester.pumpAndSettle();
        final l = AppLocalizations.of(
          tester.element(find.byType(ServerImportFormPage)),
        )!;
        await _tapVisible(tester, find.text(l.prototypeAddSubscription).last);
        await tester.pumpAndSettle();
        expect(submitted!.panel, SubscriptionPanel.remnawave);
        expect(submitted!.mode, mode);
        expect(submitted!.userAgent, 'Example/test');
        expect(find.byType(ServerImportFormPage), findsNothing);
        expect(
          find.text(
            savedMode == SubscriptionMode.providerManaged
                ? l.providerConfigurationCount(3)
                : l.prototypeUsableNodes(3),
          ),
          findsOneWidget,
        );
        expect(
          find.text(
            savedMode == SubscriptionMode.providerManaged
                ? l.prototypeUsableNodes(3)
                : l.providerConfigurationCount(3),
          ),
          findsNothing,
        );
        expect(openedSourceId, isNull);
        final choose = find.widgetWithText(
          TextButton,
          l.chooseProviderConfiguration,
        );
        if (savedMode == SubscriptionMode.providerManaged) {
          expect(choose.hitTestable(), findsOneWidget);
          await tester.tap(choose);
          await tester.pumpAndSettle();
          expect(openedSourceId, 8);
        } else {
          expect(choose, findsNothing);
        }
        expect(tester.takeException(), isNull);
        await controller.close();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    },
  );

  testWidgets(
    'Provider app link offers its subscription picker after the wizard closes',
    (tester) async {
      _mobileViewport(tester);
      const importLink =
          'onexray://onexray.com/sub/add?url=https%3A%2F%2Fexample.test%2Fprofiles'
          '&panel=remnawave&mode=providerManaged&userAgent=Example%2Ftest'
          '#Provider';
      ServerImportResult? imported;
      int? openedSourceId;
      final controller = ServerImportController(
        insertSubscription: (input, {confirmOrdinary, confirmHwid}) async {
          expect(input.url, 'https://example.test/profiles');
          expect(input.mode, SubscriptionMode.providerManaged);
          return const SubscriptionInsertResult(
            status: SubscriptionUpdateResult.success,
            subId: 15,
            count: 3,
          );
        },
        loadSubscription: (id) async => SubscriptionData(
          id: id,
          name: 'Provider',
          url: 'https://example.test/profiles',
          timestamp: DateTime(2026),
          panel: SubscriptionPanel.remnawave.name,
          mode: SubscriptionMode.providerManaged.name,
          hwidEnabled: false,
        ),
        chooseConfiguration: (context, {sourceId}) async {
          expect(context.mounted, isTrue);
          expect(Navigator.of(context).canPop(), isFalse);
          openedSourceId = sourceId;
        },
      );
      addTearDown(controller.close);
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                imported = await Navigator.of(context).push<ServerImportResult>(
                  MaterialPageRoute(
                    builder: (_) => ServersImportPage(
                      initialText: importLink,
                      controller: controller,
                    ),
                  ),
                );
              },
              child: const Text('Open link'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open link'));
      await tester.pumpAndSettle();
      final l = AppLocalizations.of(
        tester.element(find.byType(ServerImportFormPage)),
      )!;
      await _tapVisible(
        tester,
        find.widgetWithText(FilledButton, l.prototypeAddSubscription).last,
      );
      await tester.pumpAndSettle();
      expect(imported?.subscriptionId, 15);
      expect(find.byType(ServersImportPage), findsNothing);
      expect(find.byType(ServerImportFormPage), findsNothing);
      expect(openedSourceId, isNull);
      final choose = find.widgetWithText(
        TextButton,
        l.chooseProviderConfiguration,
      );
      expect(choose.hitTestable(), findsOneWidget);
      await tester.tap(choose);
      await tester.pumpAndSettle();
      expect(openedSourceId, 15);
      expect(tester.takeException(), isNull);
    },
  );

  for (final approved in [false, true]) {
    testWidgets(
      'non-JSON subscription conversion can be ${approved ? "accepted" : "cancelled"}',
      (tester) async {
        var parsed = false;
        final controller = ServerImportController(
          loadSubscription: (_) async => null,
          insertSubscription: (input, {confirmOrdinary, confirmHwid}) async {
            expect(confirmOrdinary, isNotNull);
            if (!await confirmOrdinary!(input.name)) {
              return const SubscriptionInsertResult(
                status: SubscriptionUpdateResult.invalidContent,
                error: AppFailure(FailureCategory.conflict, 'cancelled'),
              );
            }
            parsed = true;
            return const SubscriptionInsertResult(
              status: SubscriptionUpdateResult.success,
              subId: 8,
              count: 2,
            );
          },
        );
        addTearDown(controller.close);
        controller.name.text = 'Provider';
        controller.url.text = 'https://example.test/subscription';
        controller.userAgent.text = 'Custom/1.0';
        await controller.setPanel(SubscriptionPanel.remnawave);
        await tester.pumpWidget(
          _app(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppDialog<ServerImportResult>(
                  context,
                  (_) => ServerImportFormPage(
                    controller: controller,
                    action: ServerImportAction.subscription,
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        final l = AppLocalizations.of(
          tester.element(find.byType(ServerImportFormPage)),
        )!;
        await _tapVisible(tester, find.text(l.prototypeAddSubscription).last);
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text(l.subscriptionRemnawaveFormatTitle), findsOneWidget);
        expect(
          find.text(l.subscriptionConvertToOrdinaryMessage('Provider')),
          findsOneWidget,
        );
        expect(parsed, isFalse);
        await tester.tap(
          find
              .text(approved ? l.subscriptionConvertToOrdinary : l.buttonCancel)
              .last,
        );
        await tester.pumpAndSettle();
        expect(parsed, approved);
        expect(controller.state.busy, isFalse);
        expect(controller.state.error, isNull);
        expect(
          find.byType(ServerImportFormPage),
          approved ? findsNothing : findsOneWidget,
        );
        if (!approved) {
          expect(controller.state.panel, SubscriptionPanel.remnawave);
          expect(controller.url.text, 'https://example.test/subscription');
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'mode edit saves locally and reports refresh plus incompatible selection',
    (tester) async {
      SubscriptionInput? submitted;
      var downloads = 0;
      var availabilityReads = 0;
      final controller = ServerImportController(
        subscriptionId: 7,
        loadSubscription: (_) async => SubscriptionData(
          id: 7,
          name: 'Provider',
          url: 'https://example.test/subscription',
          panel: 'generic',
          mode: 'appManaged',
          hwidEnabled: false,
          timestamp: DateTime(2026),
        ),
        saveSubscriptionInput: (_, input) async {
          submitted = input;
          return SubscriptionUpdateResult.success;
        },
        insertSubscription: (_, {confirmOrdinary, confirmHwid}) async {
          downloads++;
          throw StateError('Editing must not import or download');
        },
        modeAvailability: (_) async {
          availabilityReads++;
          return const SubscriptionModeAvailability(
            count: 0,
            selectedCompatible: false,
          );
        },
      );
      addTearDown(controller.close);
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                await controller.loadSubscription(context);
                if (!context.mounted) return;
                await showAppDialog<int>(
                  context,
                  (_) => ServerImportFormPage(
                    controller: controller,
                    action: ServerImportAction.subscription,
                  ),
                );
              },
              child: const Text('Edit source'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Edit source'));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      final l = AppLocalizations.of(
        tester.element(find.byType(ServerImportFormPage)),
      )!;
      expect(controller.state.mode, SubscriptionMode.appManaged);
      final selector = find.byKey(const ValueKey('subscription-mode'));
      await tester.ensureVisible(selector);
      await tester.tap(selector);
      await tester.pumpAndSettle();
      expect(find.text(l.subscriptionModeAutomatic), findsNothing);
      await tester.tap(find.text(l.subscriptionModeProviderManaged));
      await tester.pumpAndSettle();
      await _tapVisible(tester, find.text(l.prototypeSave));
      await tester.pumpAndSettle();
      expect(submitted!.mode, SubscriptionMode.providerManaged);
      expect(downloads, 0);
      expect(availabilityReads, 1);
      expect(find.byType(ServerImportFormPage), findsNothing);
      expect(
        find.textContaining(l.subscriptionModeNeedsRefresh),
        findsOneWidget,
      );
      expect(
        find.textContaining(l.subscriptionModeNeedsReselection),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'partial batch subscription failure still prompts VPN restart once and skips duplicate on retry',
    (tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final coordinator = ConnectionCoordinator(
        database: db,
        readRuntime: () async => null,
        inspect: (_, {observedStatus}) async =>
            const HostConnection(VpnStatus.connected),
        disposeStatus: () {},
      );
      addTearDown(coordinator.dispose);
      await coordinator.initialize(observe: false, registerReferences: false);

      var secondAttempts = 0;
      final controller = ServerImportController(
        coordinator: coordinator,
        service: ServerImportService(
          subscribe: (link) async {
            if (link.name == 'Active') {
              return const SubscriptionInsertResult(
                status: SubscriptionUpdateResult.success,
                subId: 1,
                count: 2,
                affectedRunningVpn: true,
              );
            }
            secondAttempts++;
            if (secondAttempts == 1) {
              return const SubscriptionInsertResult(
                status: SubscriptionUpdateResult.downloadFailed,
              );
            }
            return const SubscriptionInsertResult(
              status: SubscriptionUpdateResult.success,
              subId: 2,
              count: 1,
            );
          },
        ),
        loadSubscription: (_) async => null,
      );
      addTearDown(controller.close);
      controller.text.text = 'https://example.test/active#Active\nhttps://example.test/other#Other';
      await tester.pumpWidget(_wizard(controller, (_) {}));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paste route'));
      await tester.pumpAndSettle();
      final l = AppLocalizations.of(
        tester.element(find.byType(ServerImportFormPage)),
      )!;

      // First attempt: Active refreshes running VPN, Other fails (early return).
      await _tapVisible(
        tester,
        find.widgetWithText(FilledButton, 'Import links'),
      );
      await tester.pumpAndSettle();
      expect(find.text(l.subscriptionRefreshRestartTitle), findsOneWidget);
      await tester.tap(find.text(l.subscriptionRefreshRestartLater));
      await tester.pumpAndSettle();
      // Form remains open so the user can retry Other.
      expect(find.byType(ServerImportFormPage), findsOneWidget);

      // Retry succeeds for Other and must not show the restart prompt again.
      await _tapVisible(
        tester,
        find.widgetWithText(FilledButton, 'Import links'),
      );
      await tester.pumpAndSettle();
      expect(find.text(l.subscriptionRefreshRestartTitle), findsNothing);
      expect(find.byType(ServerImportFormPage), findsNothing);
      expect(secondAttempts, 2);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mixed import with cancelled local preview still prompts VPN restart',
    (tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final coordinator = ConnectionCoordinator(
        database: db,
        readRuntime: () async => null,
        inspect: (_, {observedStatus}) async =>
            const HostConnection(VpnStatus.connected),
        disposeStatus: () {},
      );
      addTearDown(coordinator.dispose);
      await coordinator.initialize(observe: false, registerReferences: false);

      final controller = ServerImportController(
        coordinator: coordinator,
        service: _ConfigurationImportService(
          subscribe: (_) async => const SubscriptionInsertResult(
            status: SubscriptionUpdateResult.success,
            subId: 7,
            count: 2,
            affectedRunningVpn: true,
          ),
        ),
        loadSubscription: (_) async => null,
      );
      addTearDown(controller.close);
      controller.text.text =
          'https://provider.example/list#Provider\n${_rawLink()}';
      await tester.pumpWidget(_wizard(controller, (_) {}));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paste route'));
      await tester.pumpAndSettle();
      final l = AppLocalizations.of(
        tester.element(find.byType(ServerImportFormPage)),
      )!;

      await _tapVisible(
        tester,
        find.widgetWithText(FilledButton, 'Import links'),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ServerImportPreviewPage), findsOneWidget);

      // Going back from preview leaves local == null (early return branch).
      controller.closePage(
        tester.element(find.byType(ServerImportPreviewPage)),
      );
      await tester.pumpAndSettle();
      expect(find.text(l.subscriptionRefreshRestartTitle), findsOneWidget);
      await tester.tap(find.text(l.subscriptionRefreshRestartLater));
      await tester.pumpAndSettle();
      expect(find.byType(ServerImportFormPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

String _rawLink() => Uri(
  scheme: 'onexray',
  host: 'onexray.com',
  path: '/config/add',
  fragment: 'Expert',
  queryParameters: {
    'type': 'raw',
    'data': base64Encode(
      utf8.encode('{"name":"Expert","outbounds":[{"protocol":"freedom"}]}'),
    ),
  },
).toString();

// Configuration parsing is covered by service tests. Keep this navigation test
// independent of the process-wide Geodata file queue and its async zone.
class _ConfigurationImportService extends ServerImportService {
  _ConfigurationImportService({super.subscribe, super.write});

  @override
  Future<ServerImportPreview> previewDetected(
    ServerImportDetection detection,
  ) async => ServerImportPreview(
    [],
    raw: [
      XrayRawValidator.normalize(
        '{"name":"Expert","outbounds":[{"protocol":"freedom"}]}',
      ),
    ],
  );
}

void _mobileViewport(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
}

Widget _wizard(
  ServerImportController controller,
  ValueChanged<ServerImportResult?> onResult,
) => _app(
  Builder(
    builder: (context) => TextButton(
      onPressed: () async {
        onResult(
          await showAppDialog<ServerImportResult>(
            context,
            (dialogContext) => AppDialog(
              title: 'Choose method',
              body: TextButton(
                onPressed: () =>
                    controller.open(dialogContext, ServerImportAction.paste),
                child: const Text('Paste route'),
              ),
            ),
          ),
        );
      },
      child: const Text('Open'),
    ),
  ),
);

Widget _app(Widget child) => MaterialApp(
  theme: AppTheme.light,
  locale: const Locale('en'),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: AppLocalePolicy.localizationsDelegates,
  builder: (_, child) => ShadTheme(
    data: AppTheme.shad(Brightness.light),
    child: ShadToaster(child: child!),
  ),
  home: Scaffold(body: child),
);

class _SubscriptionFilePicker extends FilePickerPlatform {
  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => _SubscriptionFile();
}

base class _SubscriptionFile extends PlatformFile {
  @override
  String get path => File('test/pages/servers/fixtures/sub.txt').absolute.path;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
