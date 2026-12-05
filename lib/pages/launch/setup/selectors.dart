import 'package:onexray/l10n/localizations/app_localizations.dart';

String setupRegionLabel(AppLocalizations l10n, String code) =>
    l10n.countryRegionName(code.toUpperCase());
