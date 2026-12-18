import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/settings/app_update/controller.dart';
import 'package:onexray/pages/settings/app_update/params.dart';
import 'package:onexray/pages/theme/color.dart';
import 'package:onexray/pages/theme/font.dart';
import 'package:onexray/pages/theme/layout.dart';
import 'package:onexray/pages/shared/widgets/button_progress.dart';
import 'package:onexray/service/settings/app_update/service.dart';
import 'package:onexray/service/shared/event_bus/service.dart';
import 'package:onexray/service/shared/event_bus/state.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class AppUpdateDialog extends StatelessWidget {
  final AppUpdateDialogParams params;

  const AppUpdateDialog({super.key, required this.params});

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => AppUpdateDialogController(params.updateInfo),
      child: BlocBuilder<AppUpdateDialogController, AppUpdateDialogAction?>(
        builder: (context, action) {
          final controller = context.read<AppUpdateDialogController>();
          return BlocBuilder<AppEventBus, AppEventBusState>(
            builder: (context, busState) {
              final busSession = busState.appUpdateSession;
              final session =
                  busSession != null &&
                      busSession.info.latestVersion ==
                          params.updateInfo.latestVersion
                  ? busSession
                  : AppUpdateSessionState(info: params.updateInfo);
              return AppUpdateDialogView(
                updateInfo: params.updateInfo,
                session: session,
                action: action,
                onLater: () => controller.later(context),
                onSkip: () => controller.skip(context),
                onUpdate: () => controller.update(context),
                onRestartToUpdate: () => controller.installAndRelaunch(context),
                onRetryDownload: controller.retryDownload,
                onOpenLink: (href) => controller.openLink(context, href),
              );
            },
          );
        },
      ),
    );
  }
}

class AppUpdateDialogView extends StatelessWidget {
  final AppUpdateInfo updateInfo;
  final AppUpdateSessionState? session;
  final AppUpdateDialogAction? action;
  final VoidCallback onLater;
  final VoidCallback onSkip;
  final VoidCallback onUpdate;
  final VoidCallback? onRestartToUpdate;
  final VoidCallback? onRetryDownload;
  final ValueChanged<String?> onOpenLink;

  const AppUpdateDialogView({
    super.key,
    required this.updateInfo,
    this.session,
    this.action,
    required this.onLater,
    required this.onSkip,
    required this.onUpdate,
    this.onRestartToUpdate,
    this.onRetryDownload,
    required this.onOpenLink,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final effectiveSession = session ?? AppUpdateSessionState(info: updateInfo);
    final notes = updateInfo.releaseNotes.trim();
    final screenSize = MediaQuery.sizeOf(context);
    final notesHeight = (screenSize.height * 0.42).clamp(160.0, 420.0);
    return Dialog(
      // Match the prototype dialog's effective UA max-width (viewport - 38).
      insetPadding: const EdgeInsets.symmetric(horizontal: 19, vertical: 16),
      backgroundColor: Colors.transparent,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: ShadCard(
          width: double.infinity,
          padding: EdgeInsets.zero,
          radius: const BorderRadius.all(Radius.circular(AppRadii.card)),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(18, 16, 18, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.appUpdateDialogTitle,
                      style: AppTypography.updateTitle,
                    ),
                    const SizedBox(height: 14),
                    _VersionGrid(updateInfo: updateInfo),
                    if (effectiveSession.supportsInAppUpdate)
                      _InAppUpdateStatus(session: effectiveSession),
                  ],
                ),
              ),
              if (notes.isNotEmpty) ...[
                Flexible(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: notesHeight),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            l10n.prototypeReleaseNotes,
                            style: AppTypography.sectionTitle,
                          ),
                          const SizedBox(height: 10),
                          // flutter_markdown_plus still uses SDK Material.
                          // ignore: deprecated_member_use
                          MaterialUiCompatibilityBridge(
                            child: MarkdownBody(
                              data: notes,
                              selectable: true,
                              styleSheet: MarkdownStyleSheet(
                                p: AppTypography.supporting,
                                listBullet: AppTypography.supporting,
                                listIndent: 20,
                                listBulletPadding:
                                    const EdgeInsetsDirectional.only(end: 4)
                                        .resolve(Directionality.of(context)),
                                blockSpacing: 6,
                              ),
                              onTapLink: (_, href, _) => onOpenLink(href),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
              _UpdateActions(
                session: effectiveSession,
                laterLabel: l10n.appUpdateLater,
                skipLabel: l10n.appUpdateSkipVersion,
                updateLabel: l10n.appUpdateOpen,
                restartLabel: l10n.appUpdateRestartToUpdate,
                downloadingLabel:
                    effectiveSession.stage == AppUpdateStage.extracting
                    ? l10n.appUpdateVerifying
                    : l10n.appUpdateDownloading,
                retryLabel: l10n.buttonRetry,
                action: action,
                onLater: onLater,
                onSkip: onSkip,
                onUpdate: onUpdate,
                onRestartToUpdate: onRestartToUpdate ?? onUpdate,
                onRetryDownload: onRetryDownload ?? onUpdate,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InAppUpdateStatus extends StatelessWidget {
  final AppUpdateSessionState session;

  const _InAppUpdateStatus({required this.session});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final palette = ColorManager.palette(context);

    if (session.stage == AppUpdateStage.downloading ||
        session.stage == AppUpdateStage.extracting) {
      final statusText = session.stage == AppUpdateStage.extracting
          ? l10n.appUpdateVerifying
          : session.progress != null
          ? l10n.appUpdateDownloadingProgress((session.progress! * 100).round())
          : l10n.appUpdateDownloading;
      return Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              statusText,
              style: AppTypography.supporting.copyWith(
                color: palette.mutedForeground,
              ),
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: session.stage == AppUpdateStage.extracting
                    ? null
                    : session.progress,
                minHeight: 4,
              ),
            ),
          ],
        ),
      );
    }

    if (session.stage == AppUpdateStage.readyToRestart &&
        session.error != null) {
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Semantics(
          liveRegion: true,
          child: SelectableText(
            l10n.appUpdateInstallFailed,
            style: AppTypography.supporting.copyWith(
              color: palette.destructive,
            ),
          ),
        ),
      );
    }

    if (session.stage == AppUpdateStage.failed) {
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Semantics(
          liveRegion: true,
          child: SelectableText(
            l10n.appUpdateDownloadFailed,
            style: AppTypography.supporting.copyWith(
              color: palette.destructive,
            ),
          ),
        ),
      );
    }

    return const SizedBox.shrink();
  }
}

class _VersionGrid extends StatelessWidget {
  final AppUpdateInfo updateInfo;

  const _VersionGrid({required this.updateInfo});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Column(
      children: [
        _row(context, l10n.appUpdateCurrentVersion, updateInfo.currentVersion),
        const SizedBox(height: 10),
        _row(context, l10n.appUpdateLatestVersion, updateInfo.latestVersion),
      ],
    );
  }

  Widget _row(BuildContext context, String label, String version) {
    return Row(
      children: [
        Expanded(child: Text(label, style: AppTypography.rowTitle)),
        Text(version, style: AppTypography.rowValue),
      ],
    );
  }
}

class _UpdateActions extends StatelessWidget {
  final AppUpdateSessionState session;
  final String laterLabel;
  final String skipLabel;
  final String updateLabel;
  final String restartLabel;
  final String downloadingLabel;
  final String retryLabel;
  final AppUpdateDialogAction? action;
  final VoidCallback onLater;
  final VoidCallback onSkip;
  final VoidCallback onUpdate;
  final VoidCallback onRestartToUpdate;
  final VoidCallback onRetryDownload;

  const _UpdateActions({
    required this.session,
    required this.laterLabel,
    required this.skipLabel,
    required this.updateLabel,
    required this.restartLabel,
    required this.downloadingLabel,
    required this.retryLabel,
    required this.action,
    required this.onLater,
    required this.onSkip,
    required this.onUpdate,
    required this.onRestartToUpdate,
    required this.onRetryDownload,
  });

  @override
  Widget build(BuildContext context) {
    final installing =
        action == AppUpdateDialogAction.install ||
        session.stage == AppUpdateStage.installing;
    final skipping = action == AppUpdateDialogAction.skip;
    final actions = <Widget>[
      ShadButton.outline(
        height: 48,
        enabled: !installing,
        onPressed: installing ? null : onLater,
        child: Text(laterLabel),
      ),
      ShadButton.outline(
        height: 48,
        enabled: !skipping && !installing,
        onPressed: skipping || installing ? null : onSkip,
        child: ButtonProgress(busy: skipping, child: Text(skipLabel)),
      ),
      if (session.supportsInAppUpdate)
        ..._inAppPrimaryActions(installing)
      else
        ShadButton(height: 48, onPressed: onUpdate, child: Text(updateLabel)),
    ];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 460) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var index = 0; index < actions.length; index++) ...[
                  if (index > 0) const SizedBox(height: 8),
                  actions[index],
                ],
              ],
            );
          }
          return Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: actions,
          );
        },
      ),
    );
  }

  List<Widget> _inAppPrimaryActions(bool installing) {
    return switch (session.stage) {
      AppUpdateStage.readyToRestart || AppUpdateStage.installing => [
        ShadButton(
          height: 48,
          enabled: !installing,
          onPressed: installing ? null : onRestartToUpdate,
          child: ButtonProgress(busy: installing, child: Text(restartLabel)),
        ),
      ],
      AppUpdateStage.downloading || AppUpdateStage.extracting => [
        ShadButton(
          height: 48,
          enabled: false,
          onPressed: null,
          child: ButtonProgress(busy: true, child: Text(downloadingLabel)),
        ),
      ],
      AppUpdateStage.failed => [
        ShadButton.outline(
          height: 48,
          onPressed: onUpdate,
          child: Text(updateLabel),
        ),
        ShadButton(
          height: 48,
          onPressed: onRetryDownload,
          child: Text(retryLabel),
        ),
      ],
      AppUpdateStage.available => [
        ShadButton(
          height: 48,
          onPressed: onRetryDownload,
          child: Text(updateLabel),
        ),
      ],
    };
  }
}
