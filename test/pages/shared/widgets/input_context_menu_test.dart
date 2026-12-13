import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/shared/widgets/input_context_menu.dart';
import 'package:onexray/pages/theme/theme.dart';
import 'package:onexray/service/settings/language/locale.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

void main() {
  testWidgets('iOS uses SystemContextMenu when supported by the field', (
    tester,
  ) async {
    await _pumpAndShowContextMenu(tester, supportsSystemContextMenu: true);
    expect(find.byType(SystemContextMenu), findsOneWidget);
    expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
    expect(find.byType(ShadContextMenu), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
    'iOS falls back to AdaptiveTextSelectionToolbar when unsupported',
    (tester) async {
      await _pumpAndShowContextMenu(tester, supportsSystemContextMenu: false);
      expect(find.byType(AdaptiveTextSelectionToolbar), findsOneWidget);
      expect(find.byType(SystemContextMenu), findsNothing);
      expect(find.byType(ShadContextMenu), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS falls back to AdaptiveTextSelectionToolbar for read-only fields',
    (tester) async {
      await _pumpAndShowContextMenu(
        tester,
        supportsSystemContextMenu: true,
        readOnly: true,
      );
      expect(find.byType(AdaptiveTextSelectionToolbar), findsOneWidget);
      expect(find.byType(SystemContextMenu), findsNothing);
      expect(find.byType(ShadContextMenu), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('Android uses localized AdaptiveTextSelectionToolbar', (
    tester,
  ) async {
    for (final (locale, copyLabel) in const [
      (AppLocalePolicy.english, 'Copy'),
      (AppLocalePolicy.simplifiedChinese, '复制'),
      (AppLocalePolicy.traditionalChinese, '複製'),
      (Locale('ru'), 'Копировать'),
      (Locale('fa'), 'کپی کردن'),
    ]) {
      await _pumpAndShowContextMenu(tester, locale: locale);
      expect(find.byType(AdaptiveTextSelectionToolbar), findsOneWidget);
      expect(find.text(copyLabel), findsOneWidget);
      expect(find.byType(SystemContextMenu), findsNothing);
      expect(find.byType(ShadContextMenu), findsNothing);
      expect(tester.takeException(), isNull);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('desktop platforms keep localized shadcn context menu', (
    tester,
  ) async {
    for (final (locale, cutLabel, copyLabel, selectAllLabel) in const [
      (AppLocalePolicy.english, 'Cut', 'Copy', 'Select All'),
      (AppLocalePolicy.simplifiedChinese, '剪切', '复制', '全选'),
      (AppLocalePolicy.traditionalChinese, '剪下', '複製', '全選'),
      (Locale('ru'), 'Вырезать', 'Копировать', 'Выбрать всё'),
      (Locale('fa'), 'برش', 'کپی', 'انتخاب همه'),
    ]) {
      await _pumpAndShowContextMenu(tester, locale: locale);
      expect(find.byType(ShadContextMenu), findsWidgets);
      expect(find.byType(ShadContextMenuItem), findsWidgets);
      expect(find.text(cutLabel), findsOneWidget);
      expect(find.text(copyLabel), findsOneWidget);
      expect(find.text(selectAllLabel), findsOneWidget);
      expect(find.byType(SystemContextMenu), findsNothing);
      expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
      expect(tester.takeException(), isNull);
    }
  }, variant: TargetPlatformVariant.desktop());

  test('every ShadInput in lib/ uses appInputContextMenuBuilder', () {
    final missing = <String>[];
    final invocation = RegExp(r'\bShadInput\s*\(');
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final source = entity.readAsStringSync();
      for (final match in invocation.allMatches(source)) {
        final call = _extractCall(source, match.end - 1);
        if (!call.contains('contextMenuBuilder: appInputContextMenuBuilder') &&
            !RegExp(r'contextMenuBuilder:\s+appInputContextMenuBuilder\b')
                .hasMatch(call)) {
          final line =
              '\n'.allMatches(source.substring(0, match.start)).length + 1;
          missing.add('${entity.path}:$line');
        }
      }
    }
    expect(missing, isEmpty);
  });
}

Future<void> _pumpAndShowContextMenu(
  WidgetTester tester, {
  Locale locale = AppLocalePolicy.english,
  bool supportsSystemContextMenu = false,
  bool readOnly = false,
}) async {
  final controller = TextEditingController(text: 'https://example.com');
  final focusNode = FocusNode();
  addTearDown(() {
    controller.dispose();
    focusNode.dispose();
  });
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalePolicy.localizationsDelegates,
      supportedLocales: AppLocalePolicy.normalizeSupportedLocales(
        AppLocalizations.supportedLocales,
      ),
      localeResolutionCallback: AppLocalePolicy.resolve,
      theme: AppTheme.material(Brightness.light, mobile: true),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(supportsShowingSystemContextMenu: supportsSystemContextMenu),
        child: ShadTheme(
          data: AppTheme.shad(Brightness.light, mobile: true),
          child: child!,
        ),
      ),
      home: Scaffold(
        body: Center(
          child: ShadInput(
            controller: controller,
            focusNode: focusNode,
            readOnly: readOnly,
            contextMenuBuilder: appInputContextMenuBuilder,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();

  focusNode.requestFocus();
  await tester.pump();
  controller.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
  await tester.pump();

  final editableText = tester.state<EditableTextState>(
    find.byType(EditableText),
  );
  expect(editableText.showToolbar(), isTrue);
  await tester.pumpAndSettle();
}

String _extractCall(String source, int openParenIndex) {
  var depth = 0;
  for (var i = openParenIndex; i < source.length; i++) {
    final code = source.codeUnitAt(i);
    if (code == 0x28) {
      depth++;
    } else if (code == 0x29) {
      depth--;
      if (depth == 0) {
        return source.substring(openParenIndex, i + 1);
      }
    }
  }
  return source.substring(openParenIndex);
}
