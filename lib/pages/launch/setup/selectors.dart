import 'package:onexray/l10n/localizations/app_localizations.dart';

String setupRegionLabel(AppLocalizations l10n, String code) =>
    l10n.countryRegionName(code.toUpperCase());

String directRegionsSummary(AppLocalizations l10n, Iterable<String> codes) {
  final names = codes.map((code) => setupRegionLabel(l10n, code)).toList();
  if (names.isEmpty) return l10n.prototypeNoDirectRegions;
  if (names.length <= 2) return names.join(' · ');
  return l10n.prototypeMoreRegions(names.first, names.length - 1);
}
