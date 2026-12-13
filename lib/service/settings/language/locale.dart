import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

abstract final class AppLocalePolicy {
  // gen-l10n still emits the SDK's legacy Material/Cupertino delegates.
  static const localizationsDelegates = [
    AppLocalizations.delegate,
    ...GlobalMaterialLocalizations.delegates,
    _AppShadLocalizationsDelegate.delegate,
  ];

  static const english = Locale("en");

  static const simplifiedChinese = Locale.fromSubtags(
    languageCode: "zh",
    scriptCode: "Hans",
  );

  static const traditionalChinese = Locale.fromSubtags(
    languageCode: "zh",
    scriptCode: "Hant",
  );

  static List<Locale> normalizeSupportedLocales(
    Iterable<Locale> supportedLocales,
  ) {
    return supportedLocales
        .map((locale) {
          if (locale.languageCode != "zh") {
            return locale;
          }
          if (locale.scriptCode == "Hant") {
            return traditionalChinese;
          }
          return simplifiedChinese;
        })
        .toList(growable: false);
  }

  static Locale resolve(Locale? locale, Iterable<Locale> supportedLocales) {
    final locales = supportedLocales.toList(growable: false);
    if (locale == null) {
      return english;
    }

    final exactLocale = _findExact(locale, locales);
    if (exactLocale != null) {
      return exactLocale;
    }

    if (locale.languageCode == "zh") {
      final useTraditional =
          locale.scriptCode == "Hant" ||
          locale.countryCode == "TW" ||
          locale.countryCode == "HK" ||
          locale.countryCode == "MO";
      return useTraditional ? traditionalChinese : simplifiedChinese;
    }

    for (final supportedLocale in locales) {
      if (supportedLocale.languageCode == locale.languageCode &&
          supportedLocale.scriptCode == locale.scriptCode) {
        return supportedLocale;
      }
    }
    for (final supportedLocale in locales) {
      if (supportedLocale.languageCode == locale.languageCode) {
        return supportedLocale;
      }
    }
    return english;
  }

  static Locale? _findExact(Locale locale, Iterable<Locale> locales) {
    for (final supportedLocale in locales) {
      if (supportedLocale.languageCode == locale.languageCode &&
          supportedLocale.scriptCode == locale.scriptCode &&
          supportedLocale.countryCode == locale.countryCode) {
        return supportedLocale;
      }
    }
    return null;
  }
}

class _AppShadLocalizationsDelegate
    extends LocalizationsDelegate<ShadLocalizationsData> {
  const _AppShadLocalizationsDelegate();

  static const delegate = _AppShadLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) =>
      GlobalShadLocalizations.delegate.isSupported(locale);

  @override
  Future<ShadLocalizationsData> load(Locale locale) {
    if (locale.languageCode == 'zh' &&
        (locale.scriptCode == 'Hant' ||
            locale.countryCode == 'TW' ||
            locale.countryCode == 'HK' ||
            locale.countryCode == 'MO')) {
      return SynchronousFuture<ShadLocalizationsData>(
        _ShadLocalizationsDataZhHant(),
      );
    }
    return GlobalShadLocalizations.delegate.load(locale);
  }

  @override
  bool shouldReload(_AppShadLocalizationsDelegate old) => false;
}

class _ShadLocalizationsDataZhHant extends ShadLocalizationsData {
  _ShadLocalizationsDataZhHant();

  late final _timePicker = _ShadTimePickerZhHant(this);
  late final _datePicker = _ShadDatePickerZhHant(this);
  late final _input = _ShadInputZhHant(this);
  late final _keyboardToolbar = _ShadKeyboardToolbarZhHant(this);

  @override
  ShadLocalizationsData$timePicker$en get timePicker => _timePicker;

  @override
  ShadLocalizationsData$datePicker$en get datePicker => _datePicker;

  @override
  ShadLocalizationsData$input$en get input => _input;

  @override
  ShadLocalizationsData$keyboardToolbar$en get keyboardToolbar =>
      _keyboardToolbar;

  @override
  dynamic operator [](String key) => switch (key) {
    'timePicker.hours' => timePicker.hours,
    'timePicker.minutes' => timePicker.minutes,
    'timePicker.seconds' => timePicker.seconds,
    'timePicker.period' => timePicker.period,
    'timePicker.periodPlaceholder' => timePicker.periodPlaceholder,
    'datePicker.selectDate' => datePicker.selectDate,
    'input.cut' => input.cut,
    'input.copy' => input.copy,
    'input.paste' => input.paste,
    'input.selectAll' => input.selectAll,
    'keyboardToolbar.done' => keyboardToolbar.done,
    _ => super[key],
  };
}

class _ShadTimePickerZhHant extends ShadLocalizationsData$timePicker$en {
  _ShadTimePickerZhHant(super.root) : super.internal();

  @override
  String get hours => '時';

  @override
  String get minutes => '分';

  @override
  String get seconds => '秒';

  @override
  String get period => '時段';

  @override
  String get periodPlaceholder => '上午';
}

class _ShadDatePickerZhHant extends ShadLocalizationsData$datePicker$en {
  _ShadDatePickerZhHant(super.root) : super.internal();

  @override
  String get selectDate => '選擇日期';
}

class _ShadInputZhHant extends ShadLocalizationsData$input$en {
  _ShadInputZhHant(super.root) : super.internal();

  @override
  String get cut => '剪下';

  @override
  String get copy => '複製';

  @override
  String get paste => '貼上';

  @override
  String get selectAll => '全選';
}

class _ShadKeyboardToolbarZhHant
    extends ShadLocalizationsData$keyboardToolbar$en {
  _ShadKeyboardToolbarZhHant(super.root) : super.internal();

  @override
  String get done => '完成';
}
