import 'dart:async';

import 'package:onexray/pages/shared/widgets/page_app_bar.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/connect/settings.dart';
import 'package:onexray/service/advanced/platform_policy.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:onexray/pages/shared/widgets/app_activity.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/connect/controller.dart';
import 'package:onexray/pages/connect/view.dart';
import 'package:onexray/pages/main/page_visibility.dart';

class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key});
  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  final controller = ConnectController();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) controller.initialize();
    });
  }

  @override
  void dispose() {
    unawaited(controller.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BlocProvider.value(
    value: controller,
    child: PageVisibility(
      onChanged: controller.setPageVisible,
      child: Scaffold(
        appBar: PageAppBar(
          title: Text(AppLocalizations.of(context)!.prototypeConnect),
          actions: const [AppActivityIndicator()],
        ),
        body: SafeArea(
          child: BlocBuilder<ConnectController, ConnectPageState>(
            buildWhen: (previous, next) => !previous.sameContentAs(next),
            builder: (context, state) {
              final l = AppLocalizations.of(context)!;
              if (state.failed) {
                return Center(
                  child: FilledButton(
                    onPressed: () => controller.initialize(),
                    child: Text(l.prototypeRetry),
                  ),
                );
              }
              if (!state.ready) {
                return Center(
                  child: Semantics(
                    label: l.prototypePleaseWait,
                    child: const CircularProgressIndicator(),
                  ),
                );
              }
              return ConnectView(
                view: state.connectionView,
                showCaptureMode:
                    connectionPlatform == ConnectionPlatform.macos ||
                    connectionPlatform == ConnectionPlatform.windows ||
                    connectionPlatform == ConnectionPlatform.linux,
                proxyMode: state.configuration.policy.usesProxy(
                  connectionPlatform,
                ),
                proxyPort: state.configuration.policy.proxyPort,
                trafficBuilder: (desktop) =>
                    BlocSelector<
                      ConnectController,
                      ConnectPageState,
                      ConnectionView
                    >(
                      selector: (state) => state.connectionView,
                      builder: (context, view) =>
                          TrafficReadout(view: view, desktop: desktop),
                    ),
                hasServers: state.servers.isNotEmpty,
                expert: state.configuration.connection.expert,
                raws: state.raws,
                pendingChange: state.pendingChange,
                activeRawId: state.configuration.connection.expert
                    ? state.configuration.connection.rawId
                    : null,
                location: controller.selectionTitle(l),
                targetKind: controller.selectionKindLabel(l),
                runningPath: controller.runningRoute?.path,
                fallbackMessage: controller.fallbackMessage(l),
                locationDetail: controller.selectionDetail(l),
                locationHealth: controller.selectionHealth(l),
                showFinalExit:
                    !state.configuration.connection.expert &&
                    !controller.providerConfiguration,
                finalExit: controller.finalExitTitle(l),
                finalExitDetail: controller.finalExitDetail(l),
                method: controller.homeMethodTitle(l),
                methodDetail:
                    state.configuration.connection.expert ||
                        controller.providerConfiguration ||
                        state.configuration.connection.trafficMode ==
                            TrafficMode.custom
                    ? controller.methodDescription(l)
                    : null,
                methodEnabled:
                    !state.configuration.connection.expert &&
                    !controller.providerConfiguration,
                onConnection: () => controller.connectionAction(context),
                onAddServers: () => controller.addServers(context),
                onServer: () => controller.chooseServer(context),
                onFinalExit: () => controller.chooseFinalExit(context),
                providerConfigurationCount:
                    state.catalog.providerConfigurations.length,
                onProviderConfigurations: () =>
                    controller.chooseProviderConfigurations(context),
                onMethod: () => controller.chooseTrafficMethod(context),
              );
            },
          ),
        ),
      ),
    ),
  );
}
