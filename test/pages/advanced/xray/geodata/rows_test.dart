import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/model/geo_dat.dart';
import 'package:onexray/core/model/geo_data_type.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/service/settings/language/locale.dart';
import 'package:onexray/pages/advanced/xray/geodata/view.dart';
import 'package:onexray/pages/advanced/xray/geodata/controller.dart';
import 'package:onexray/pages/shared/widgets/button_progress.dart';
import 'package:onexray/pages/shared/widgets/setting_row.dart';
import 'package:onexray/pages/theme/theme.dart';
import 'package:onexray/service/advanced/xray/geodata/model.dart';
import 'package:onexray/service/advanced/xray/geodata/progress.dart';
import 'package:onexray/service/advanced/xray/geodata/service.dart';
import 'package:onexray/service/shared/event_bus/service.dart';
import 'package:path/path.dart' as p;

void main() {
  setUp(() {
    final bus = AppEventBus();
    addTearDown(bus.close);
  });
  testWidgets(
    'Geodata updates guard only the same file and release on failure',
    (tester) async {
      final first = _file(42, 'first', 100);
      final second = _file(43, 'second', 100);
      final service = _PendingGeoDataService([first, second]);
      final controller = GeoDataController(service: service);
      addTearDown(controller.close);
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalePolicy.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (value) {
                context = value;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      await controller.initialize();
      await tester.pump();
      final firstUpdate = controller.update(context, first.row);
      await controller.update(context, first.row);
      final secondUpdate = controller.update(context, second.row);
      await controller.updateAll(context);
      expect(service.calls, [42, 43]);
      expect(controller.state.fileBusy(42), isTrue);
      expect(controller.state.fileBusy(43), isTrue);
      expect(controller.state.fileBusy(-1), isFalse);
      expect(controller.state.formBusy, isFalse);
      expect(controller.state.canUpdateAll, isFalse);
      service.pending[42]!.complete(GeoDataUpdateStatus.updated);
      await firstUpdate;
      expect(controller.state.fileBusy(42), isFalse);
      expect(controller.state.fileBusy(43), isTrue);
      service.pending[43]!.completeError(StateError('download failed'));
      await secondUpdate;
      expect(controller.state.errors[43], isNotNull);
      expect(controller.state.fileBusy(43), isFalse);
      expect(controller.state.canUpdateAll, isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Geodata controller shows up-to-date messages when updates return 304',
    (tester) async {
      final custom = _file(42, 'custom', 100);
      final service = _PendingGeoDataService([custom])
        ..defaultsStatus = GeoDataUpdateStatus.upToDate
        ..allResult = const GeoDataUpdateAllResult(
          errors: {},
          anyUpdated: false,
        );
      final controller = GeoDataController(service: service);
      addTearDown(controller.close);
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalePolicy.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (value) {
                context = value;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      await controller.initialize();
      await tester.pump();

      await controller.update(context, null);
      await tester.pump();
      expect(find.text('Geodata is already up to date'), findsOneWidget);

      ScaffoldMessenger.of(context).clearSnackBars();
      await tester.pump();
      await controller.updateAll(context);
      await tester.pump();
      expect(find.text('All Geodata is already up to date'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'service update progress outlives the page and blocks only its sources',
    () async {
      final first = _file(42, 'first', 100);
      final second = _file(43, 'second', 100);
      final service = _PendingGeoDataService([first, second]);
      service.updateProgress.value = {
        -1: const GeoDataUpdateDownloading(
          fileName: 'geoip.dat',
          receivedBytes: 1,
        ),
        42: const GeoDataUpdateWaiting(),
      };
      final controller = GeoDataController(service: service);
      await controller.initialize();
      expect(controller.state.progress.keys, [-1, 42]);
      expect(controller.state.processing(-1), isTrue);
      expect(controller.state.processing(42), isFalse);
      expect(controller.state.fileBusy(42), isTrue);
      expect(controller.state.fileBusy(43), isFalse);
      expect(controller.state.canUpdateAll, isFalse);
      service.updateProgress.value = {
        42: const GeoDataUpdateVerifying(fileName: 'first.dat'),
      };
      expect(controller.state.processing(-1), isFalse);
      expect(controller.state.processing(42), isTrue);
      service.updateProgress.value = const {};
      expect(controller.state.canUpdateAll, isTrue);
      expect(service.updateProgress.listening, isTrue);
      await controller.close();
      expect(service.updateProgress.listening, isFalse);
    },
  );

  test('a failed installation check shows the failure', () async {
    final published = StreamController<List<PublishedGeoData>>(sync: true);
    addTearDown(published.close);
    final service = _PendingGeoDataService([_file(42, 'first', 100)])
      ..installError = const FileSystemException('unavailable')
      ..published = published;
    final controller = GeoDataController(service: service);
    addTearDown(controller.close);
    await controller.initialize();
    published.add(service.files);
    expect(controller.state.loading, isFalse);
    expect(controller.state.failed, isTrue);
    expect(controller.state.failure, isA<FileSystemException>());
  });

  test('an earlier installation failure keeps a successful retry', () async {
    final published = StreamController<List<PublishedGeoData>>.broadcast(
      sync: true,
    );
    final pending = StreamController<List<GeoDataData>>.broadcast(sync: true);
    addTearDown(published.close);
    addTearDown(pending.close);
    final first = _file(42, 'first', 100);
    final second = _file(43, 'second', 100);
    final firstInstall = Completer<void>();
    final service = _PendingGeoDataService([first])
      ..published = published
      ..pendingRows = pending
      ..installs.addAll([firstInstall.future, Future<void>.value()]);
    final controller = GeoDataController(service: service);
    addTearDown(controller.close);
    final initial = controller.initialize();
    await pumpEventQueue();
    pending.addError(const FileSystemException('unavailable'));
    expect(controller.state.failed, isTrue);

    await controller.initialize();
    published.add([first]);
    pending.add(const []);
    expect(controller.state.loading, isFalse);
    expect(controller.state.failed, isFalse);
    expect(controller.state.files, [first]);

    firstInstall.completeError(const FileSystemException('late'));
    await initial;
    expect(controller.state.failed, isFalse);
    expect(controller.state.files, [first]);
    published.add([first, second]);
    expect(controller.state.files, [first, second]);
  });

  for (final metadataChanged in [false, true]) {
    test('a page reopened during publication shows its saving source '
        '(metadata changed: $metadataChanged)', () async {
      final fixtures = await Directory('../references/onexray-tests').absolute
          .create(recursive: true);
      final workspace = await fixtures.createTemp('geodata-page-');
      addTearDown(() => workspace.delete(recursive: true));
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      var revision = 'old';
      final service = GeoDataService.forTesting(
        database: db,
        directory: p.join(workspace.path, 'dat'),
        download: (url, file, onProgress) async {
          onProgress?.call(0, revision.length);
          await file.writeAsString(revision);
          onProgress?.call(revision.length, revision.length);
        },
        count: (path, name, type) => File(p.join(path, '$name.json'))
            .writeAsString(
              jsonEncode({
                'categoryCount': 1,
                'ruleCount': 2,
                'codes': [
                  {'code': 'CN', 'ruleCount': 2},
                ],
              }),
            ),
        copyBundled: (path) async {
          for (final name in ['geoip', 'geosite']) {
            await File(p.join(path, '$name.dat')).writeAsString('bundled');
          }
          await File(p.join(path, 'timestamp.txt')).writeAsString('123');
        },
      );
      Future<GeoDataPageState> until(
        GeoDataController controller,
        bool Function(GeoDataPageState) test,
      ) async => test(controller.state)
          ? controller.state
          : controller.stream
                .firstWhere(test)
                .timeout(const Duration(seconds: 5));

      await service.ensureInstalled();
      await service.add(
        GeoDataInput(
          fileName: 'custom.dat',
          type: GeoDataType.domain,
          url: 'https://example.com/custom.dat',
        ),
      );
      if (metadataChanged) {
        await service.add(
          GeoDataInput(
            fileName: 'other.dat',
            type: GeoDataType.domain,
            url: 'https://example.com/other.dat',
          ),
        );
      }
      final rows = await db.geoDataDao.allRows;
      final row = rows.first;
      final first = GeoDataController(service: service);
      unawaited(first.initialize());
      await until(first, (state) => state.custom.length == rows.length);
      await first.close();

      revision = 'updated';
      final releaseFiles = Completer<void>();
      final held = service.withFiles(() => releaseFiles.future);
      final update = service.updateCustom(row);
      final reopened = GeoDataController(service: service);
      addTearDown(reopened.close);
      try {
        final publishing = Completer<void>();
        void check() {
          if (service.updateProgress.value[row.id] is GeoDataUpdatePublishing &&
              !publishing.isCompleted) {
            publishing.complete();
          }
        }

        service.updateProgress.addListener(check);
        check();
        await publishing.future.timeout(const Duration(seconds: 5));
        service.updateProgress.removeListener(check);
        final changed = [
          for (final other in rows.skip(1))
            other.copyWith(timestamp: DateTime(2030)),
        ];
        for (final other in changed) {
          expect(await db.geoDataDao.updateRow(other), isTrue);
        }
        final initialized = reopened.initialize();
        final state = await until(reopened, (state) => !state.loading);
        expect(state.failed, isFalse);
        expect(state.custom.map((file) => file.row), [row, ...changed]);
        expect(state.progress[row.id], isA<GeoDataUpdatePublishing>());
        expect(state.fileBusy(row.id), isTrue);
        releaseFiles.complete();
        await held;
        await update;
        await initialized;
        final updated = await db.geoDataDao.searchRow(row.id);
        await until(
          reopened,
          (state) =>
              state.progress.isEmpty &&
              state.custom.first.row == updated &&
              state.custom.first.bytes == revision.length,
        );
      } finally {
        if (!releaseFiles.isCompleted) releaseFiles.complete();
      }
    });
  }

  testWidgets(
    'busy Geodata row keeps other files and detail navigation enabled',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final actions = <int>[];
      final first = _file(42, 'first-long-custom-dataset-name', 100);
      final second = _file(43, 'second', 100);
      Widget rows(GeoDataPageState state) => MaterialApp(
        theme: AppTheme.light,
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalePolicy.localizationsDelegates,
        home: Scaffold(
          body: GeoDataRows(
            files: [first, second],
            custom: true,
            busy: state.fileBusy,
            processing: state.processing,
            onOpen: (file) => actions.add(file.row.id),
            onUpdate: (file) => actions.add(file.row.id),
            onDelete: (_) {},
          ),
        ),
      );
      await tester.pumpWidget(rows(GeoDataPageState(updating: const {42})));
      await tester.pump();
      final l = AppLocalizations.of(tester.element(find.byType(GeoDataRows)))!;
      final buttons = tester
          .widgetList<TextButton>(
            find.widgetWithText(TextButton, l.prototypeUpdate),
          )
          .toList();
      expect(buttons.first.onPressed, isNull);
      expect(buttons.last.onPressed, isNotNull);
      expect(find.byType(ButtonProgressIndicator), findsOneWidget);
      await tester.tap(find.text(first.fileName));
      await tester.tap(find.text(l.prototypeUpdate).last);
      expect(actions, [42, 43]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(rows(GeoDataPageState()));
      expect(find.byType(ButtonProgressIndicator), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final locale in const [Locale('en'), Locale('fa')]) {
    testWidgets(
      'update progress shows phases and spins only active sources ($locale)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        const mib = 1024 * 1024;
        final downloading = _file(42, 'downloading', 100);
        final waiting = _file(43, 'waiting', 100);
        final verifying = _file(44, 'verifying', 100);
        final pending = _file(45, 'pending', 0).row.copyWith(installed: false);
        final state = GeoDataPageState(
          updatingAll: true,
          progress: const {
            42: GeoDataUpdateDownloading(
              fileName: 'downloading.dat',
              receivedBytes: 2 * mib,
              totalBytes: 8 * mib,
            ),
            43: GeoDataUpdateWaiting(),
            44: GeoDataUpdateVerifying(fileName: 'verifying.dat'),
          },
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            locale: locale,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalePolicy.localizationsDelegates,
            home: Scaffold(
              body: SingleChildScrollView(
                child: Column(
                  children: [
                    GeoDataUpdateProgressView(
                      key: const ValueKey('defaults'),
                      progress: GeoDataUpdateDownloading(
                        fileName: 'geoip.dat',
                        receivedBytes: (41.2 * mib).round(),
                        totalBytes: (85.4 * mib).round(),
                        bytesPerSecond: 3.1 * mib,
                      ),
                      showFileName: true,
                    ),
                    GeoDataRows(
                      files: [downloading, waiting, verifying],
                      custom: true,
                      busy: state.fileBusy,
                      processing: state.processing,
                      progress: state.progress,
                      onOpen: (_) {},
                      onUpdate: (_) {},
                      onDelete: (_) {},
                    ),
                    PendingGeoDataRow(
                      row: pending,
                      busy: true,
                      deleting: false,
                      progress: const GeoDataUpdateDownloading(
                        fileName: 'pending.dat',
                        receivedBytes: mib,
                        bytesPerSecond: 512 * 1024.0,
                      ),
                      processing: true,
                      onDownload: () {},
                      onDelete: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final l = AppLocalizations.of(
          tester.element(find.byType(GeoDataRows)),
        )!;
        Finder row(GeoDataFile file) => find.byWidgetPredicate(
          (widget) => widget is SettingRow && widget.title == file.fileName,
        );
        Finder inRow(GeoDataFile file, Finder matching) =>
            find.descendant(of: row(file), matching: matching);

        final defaults = find.byKey(const ValueKey('defaults'));
        expect(
          find.descendant(of: defaults, matching: find.text('geoip.dat')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: defaults,
            matching: find.text('41.2 MiB / 85.4 MiB · 3.1 MiB/s'),
          ),
          findsOneWidget,
        );

        expect(
          inRow(downloading, find.text('2.0 MiB / 8.0 MiB')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<LinearProgressIndicator>(
                inRow(downloading, find.byType(LinearProgressIndicator)),
              )
              .value,
          0.25,
        );
        expect(
          inRow(waiting, find.text(l.geodataUpdateWaiting)),
          findsOneWidget,
        );
        expect(
          inRow(waiting, find.byType(LinearProgressIndicator)),
          findsNothing,
        );
        expect(
          inRow(verifying, find.text(l.geodataUpdateVerifying)),
          findsOneWidget,
        );
        expect(
          tester
              .widget<LinearProgressIndicator>(
                inRow(verifying, find.byType(LinearProgressIndicator)),
              )
              .value,
          isNull,
        );
        expect(find.text('1.0 MiB · 512.0 KiB/s'), findsOneWidget);

        final updateButtons = find.widgetWithText(
          TextButton,
          l.prototypeUpdate,
        );
        expect(
          tester
              .widgetList<TextButton>(updateButtons)
              .map((button) => button.onPressed),
          everyElement(isNull),
        );
        final spinning = [
          for (final button in tester.widgetList<TextButton>(updateButtons))
            find
                .descendant(
                  of: find.byWidget(button),
                  matching: find.byType(ButtonProgressIndicator),
                )
                .evaluate()
                .isNotEmpty,
        ];
        expect(spinning, [true, false, true]);
        expect(
          find.descendant(
            of: find.ancestor(
              of: find.text(l.prototypeDownload),
              matching: find.byWidgetPredicate(
                (widget) => widget is OutlinedButton,
              ),
            ),
            matching: find.byType(ButtonProgressIndicator),
          ),
          findsOneWidget,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            locale: locale,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalePolicy.localizationsDelegates,
            home: const Scaffold(
              body: GeoDataUpdateProgressView(
                progress: GeoDataUpdatePublishing(),
                showFileName: true,
              ),
            ),
          ),
        );
        expect(find.text(l.geodataUpdateSaving), findsOneWidget);
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator),
              )
              .value,
          isNull,
        );
      },
    );
  }

  for (final (locale, width) in const [
    (Locale('en'), 1160.0),
    (Locale('en'), 1032.0),
    (Locale('zh'), 390.0),
    (Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'), 390.0),
    (Locale('ru'), 1160.0),
    (Locale('fa'), 390.0),
  ]) {
    testWidgets(
      'pending source has actions but no publication metadata ($locale, $width)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 844);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        var downloads = 0;
        var deletions = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            locale: locale,
            localizationsDelegates: AppLocalePolicy.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: PendingGeoDataRow(
                row: _file(
                  42,
                  'long-custom-dataset-name',
                  0,
                ).row.copyWith(installed: false),
                busy: false,
                deleting: false,
                onDownload: () => downloads++,
                onDelete: () => deletions++,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final l = AppLocalizations.of(
          tester.element(find.byType(PendingGeoDataRow)),
        )!;
        expect(find.text(l.geodataPendingDownload), findsOneWidget);
        expect(find.text(l.prototypeSize), findsNothing);
        expect(find.text(l.prototypeLastSuccessfulUpdate), findsNothing);
        await tester.tap(find.text(l.prototypeDownload));
        await tester.tap(find.text(l.prototypeDelete));
        expect((downloads, deletions), (1, 1));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Geodata rows render dates and route actions ($locale, $width)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 844);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final builtIn = _file(-1, 'geoip', 12 * 1024 * 1024);
        final custom = _file(42, 'custom-domain', 3 * 1024 * 1024);
        final actions = <(String, GeoDataFile)>[];

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            locale: locale,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalePolicy.localizationsDelegates,
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: width > 720 ? 600 : double.infinity,
                  child: SingleChildScrollView(
                    child: Column(
                      children: [
                        for (final file in [builtIn, custom])
                          GeoDataRows(
                            key: ValueKey(file.row.id),
                            files: [file],
                            custom: !file.builtIn,
                            onOpen: (value) => actions.add(('open', value)),
                            onUpdate: (value) => actions.add(('update', value)),
                            onDelete: (value) => actions.add(('delete', value)),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final l = AppLocalizations.of(
          tester.element(find.byType(GeoDataRows).first),
        )!;
        for (final (file, size) in [
          (builtIn, '12.0 MiB'),
          (custom, '3.0 MiB'),
        ]) {
          final group = find.byKey(ValueKey(file.row.id));
          final resource = find.descendant(
            of: group,
            matching: find.byWidgetPredicate(
              (widget) => widget is SettingRow && widget.title == file.fileName,
            ),
          );
          expect(resource, findsOneWidget);
          expect(tester.widget<SettingRow>(resource).onTap, isNotNull);
          for (final text in [
            file.fileName,
            file.sourceHost,
            size,
            DateFormat.yMd(locale.toString())
                .add_Hm()
                .format(file.row.timestamp.toLocal()),
          ]) {
            expect(
              find.descendant(of: resource, matching: find.text(text)),
              findsOneWidget,
            );
          }
          expect(
            find.descendant(of: group, matching: find.text(l.prototypeUpdate)),
            file.builtIn ? findsNothing : findsOneWidget,
          );
          expect(
            find.descendant(
              of: group,
              matching: find.byTooltip(l.prototypeDeleteCustomDataset),
            ),
            file.builtIn ? findsNothing : findsOneWidget,
          );
          await tester.tap(find.text(file.fileName));
        }
        expect(
          tester.getRect(find.text(custom.fileName)).top,
          greaterThan(tester.getRect(find.text(builtIn.fileName)).bottom),
        );
        await tester.tap(find.text(l.prototypeUpdate));
        await tester.tap(find.byTooltip(l.prototypeDeleteCustomDataset));
        expect(actions, [
          ('open', builtIn),
          ('open', custom),
          ('update', custom),
          ('delete', custom),
        ]);
        expect(tester.takeException(), isNull);
      },
    );
  }
}

class _PendingGeoDataService implements GeoDataService {
  _PendingGeoDataService(this.files);

  final List<PublishedGeoData> files;
  final calls = <int>[];
  final pending = <int, Completer<GeoDataUpdateStatus>>{};

  @override
  final _ProgressNotifier updateProgress = _ProgressNotifier();

  Object? installError;

  @override
  Future<void> ensureInstalled({bool resetOrphanedFiles = false}) async {
    if (installError case final error?) throw error;
    if (installs.isNotEmpty) await installs.removeAt(0);
  }

  final installs = <Future<void>>[];

  StreamController<List<PublishedGeoData>>? published;

  @override
  Stream<List<PublishedGeoData>> watchPublished() =>
      published?.stream ?? Stream.value(files);

  @override
  Stream<List<GeoDataData>> watchPending() =>
      pendingRows?.stream ?? Stream.value(const []);

  StreamController<List<GeoDataData>>? pendingRows;

  @override
  Future<GeoDataUpdateStatus> updateCustom(GeoDataData original) {
    calls.add(original.id);
    return AppEventBus.instance.trackDownload(
      () => (pending[original.id] = Completer<GeoDataUpdateStatus>()).future,
    );
  }

  GeoDataUpdateStatus defaultsStatus = GeoDataUpdateStatus.updated;
  GeoDataUpdateAllResult allResult = const GeoDataUpdateAllResult(
    errors: {},
    anyUpdated: true,
  );

  @override
  Future<GeoDataUpdateStatus> updateDefaults() async {
    calls.add(-1);
    return defaultsStatus;
  }

  @override
  Future<GeoDataUpdateAllResult> updateAll() async {
    calls.add(0);
    return allResult;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _ProgressNotifier extends ValueNotifier<Map<int, GeoDataUpdateProgress>> {
  _ProgressNotifier() : super(const {});

  bool get listening => hasListeners;
}

PublishedGeoData _file(int id, String name, int bytes) => PublishedGeoData(
  row: GeoDataData(
    id: id,
    installed: true,
    name: name,
    type: id == -1 ? 'ip' : 'domain',
    url: 'https://$name.example/$name.dat',
    timestamp: DateTime(2026, 9, 3, 9, 42),
    categoryCount: 1,
    ruleCount: 100,
  ),
  data: File('/fixture/$name.dat'),
  indexFile: File('/fixture/$name.json'),
  index: XrayGeoList([XrayGeoListCodes('cn', 100)], 1, 100),
  bytes: bytes,
);
