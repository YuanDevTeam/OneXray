import 'package:material_ui/material_ui.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/shared/alert.dart';

Future<bool> confirmOrdinarySubscription(BuildContext context, String name) {
  if (!context.mounted) return Future.value(false);
  final l = AppLocalizations.of(context)!;
  return ContextAlert.showActiveConfirmDialog(
    context,
    title: l.subscriptionRemnawaveFormatTitle,
    content: l.subscriptionConvertToOrdinaryMessage(name),
    confirmLabel: l.subscriptionConvertToOrdinary,
  );
}
