import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/connect/routing/widgets.dart';
import 'package:onexray/pages/shared/widgets/dns_text_field.dart';
import 'package:onexray/pages/shared/widgets/menu_picker.dart';
import 'package:onexray/pages/theme/color.dart';
import 'package:onexray/pages/theme/font.dart';
import 'package:onexray/pages/theme/layout.dart';
import 'package:onexray/service/connect/routing/direct_dns_presets.dart';
import 'package:onexray/service/connect/routing/options.dart';
import 'package:onexray/pages/shared/widgets/app_switch.dart';
import 'package:onexray/pages/shared/widgets/page_help.dart';

/// Ordinary routing forms edit business values, never generated Core JSON.
class RoutingDnsSettingsForm extends StatelessWidget {
  final RoutingDnsSettings value;
  final ValueChanged<RoutingDnsSettings> onChanged;
  final bool enabled;
  final bool directEnabled;
  final SmartDirectDnsMode? directDnsMode;
  final DirectDnsPreset? automaticDirectPreset;
  final ValueChanged<SmartDirectDnsMode>? onDirectDnsModeChanged;
  final Widget? leading;

  const RoutingDnsSettingsForm({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.directEnabled = true,
    this.directDnsMode,
    this.automaticDirectPreset,
    this.onDirectDnsModeChanged,
    this.leading,
  });

  void _updateResolver(bool direct, int index, RoutingDnsResolver resolver) {
    final resolvers = List<RoutingDnsResolver>.of(
      direct ? value.effectiveDirectResolvers : value.effectiveProxyResolvers,
    );
    resolvers[index] = resolver;
    onChanged(
      direct
          ? value.copyWith(directResolvers: resolvers)
          : value.copyWith(proxyResolvers: resolvers),
    );
  }

  void _removeResolver(bool direct, int index) {
    final resolvers = List<RoutingDnsResolver>.of(
      direct ? value.effectiveDirectResolvers : value.effectiveProxyResolvers,
    )..removeAt(index);
    onChanged(
      direct
          ? value.copyWith(directResolvers: resolvers)
          : value.copyWith(proxyResolvers: resolvers),
    );
  }

  void _addResolver(bool direct) {
    final resolvers = [
      ...(direct
          ? value.effectiveDirectResolvers
          : value.effectiveProxyResolvers),
      const RoutingDnsResolver(address: ''),
    ];
    onChanged(
      direct
          ? value.copyWith(directResolvers: resolvers)
          : value.copyWith(proxyResolvers: resolvers),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return RoutingCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RoutingCardHeader(
            title: l.routingDnsSettings,
            icon: LucideIcons.network,
            help: [
              l.routingDnsSettingsHint,
              if (directDnsMode != null) l.routingDnsDirectAutomaticHint,
              l.routingDnsSameExitOnlyHint,
            ],
          ),
          ?leading,
          _resolvers(context, direct: false),
          if (directEnabled) _resolvers(context, direct: true),
          RoutingSettingRow(
            key: const ValueKey('dns-non-address-policy'),
            icon: LucideIcons.listFilter,
            title: l.routingDnsNonAddress,
            help: l.routingDnsNonAddressHint,
            enabled: enabled,
            below: _OptionPicker(
              semanticLabel: l.routingDnsNonAddress,
              value: value.nonAddressPolicy.name,
              labels: {
                NonAddressDnsPolicy.proxy.name: l.routingDnsNonAddressProxy,
                NonAddressDnsPolicy.direct.name: l.routingDnsNonAddressDirect,
                NonAddressDnsPolicy.empty.name: l.routingDnsNonAddressEmpty,
              },
              enabled: enabled,
              onChanged: (selected) => onChanged(
                value.copyWith(
                  nonAddressPolicy: NonAddressDnsPolicy.values.byName(selected),
                ),
              ),
            ),
          ),
          _OptionSwitch(
            icon: LucideIcons.route,
            title: l.routingDnsSameExitOnly,
            value: value.sameExitOnly,
            enabled: enabled,
            onChanged: (selected) =>
                onChanged(value.copyWith(sameExitOnly: selected)),
          ),
          _OptionSwitch(
            icon: LucideIcons.database,
            title: l.routingDnsCache,
            value: !value.disableCache,
            enabled: enabled,
            onChanged: (selected) =>
                onChanged(value.copyWith(disableCache: !selected)),
            divider: false,
          ),
        ],
      ),
    );
  }

  Widget _resolvers(BuildContext context, {required bool direct}) {
    final l = AppLocalizations.of(context)!;
    final palette = ColorManager.palette(context);
    final resolvers = direct
        ? value.effectiveDirectResolvers
        : value.effectiveProxyResolvers;
    final active = enabled && (!direct || directEnabled);
    final mode = direct ? directDnsMode : null;
    final automatic = mode == SmartDirectDnsMode.automatic;
    final preset = automaticDirectPreset ?? DirectDnsPresets.globalFallback;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(18, 14, 18, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Text(
            direct ? l.routingDnsDirect : l.routingDnsProxy,
            style: AppTypography.routingRowTitle,
          ),
          if (mode != null)
            _OptionPicker(
              key: const ValueKey('dns-direct-mode'),
              semanticLabel: l.routingDnsDirectMode,
              value: mode.name,
              labels: {
                SmartDirectDnsMode.automatic.name:
                    l.routingDnsDirectModeAutomatic,
                SmartDirectDnsMode.custom.name: l.routingDnsDirectModeCustom,
              },
              enabled: active && onDirectDnsModeChanged != null,
              onChanged: (selected) => onDirectDnsModeChanged?.call(
                SmartDirectDnsMode.values.byName(selected),
              ),
            ),
          if (automatic)
            Container(
              key: const ValueKey('dns-direct-automatic-summary'),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: palette.secondary.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(AppRadii.control),
                border: Border.all(color: palette.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 4,
                children: [
                  Text(
                    preset.providerName,
                    style: AppTypography.fieldLabel.copyWith(
                      color: palette.foreground,
                    ),
                  ),
                  Text(
                    preset.addressesSummary,
                    textDirection: TextDirection.ltr,
                    textAlign: Directionality.of(context) == TextDirection.rtl
                        ? TextAlign.right
                        : TextAlign.left,
                    style: AppTypography.rowValue.copyWith(
                      color: palette.foreground,
                    ),
                  ),
                ],
              ),
            )
          else ...[
            for (final (index, resolver) in resolvers.indexed)
              _ResolverForm(
                key: ValueKey('dns-${direct ? 'direct' : 'proxy'}-$index'),
                value: resolver,
                primary: index == 0,
                enabled: active,
                onChanged: (updated) => _updateResolver(direct, index, updated),
                onRemove: index == 0
                    ? null
                    : () => _removeResolver(direct, index),
              ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: active ? () => _addResolver(direct) : null,
                icon: const Icon(LucideIcons.plus, size: 16),
                label: Text(l.routingDnsAddFallback),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ResolverForm extends StatelessWidget {
  final RoutingDnsResolver value;
  final ValueChanged<RoutingDnsResolver> onChanged;
  final VoidCallback? onRemove;
  final bool primary;
  final bool enabled;

  const _ResolverForm({
    super.key,
    required this.value,
    required this.onChanged,
    required this.primary,
    required this.enabled,
    this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: DnsTextField(
            label: primary ? l.routingDnsPrimary : l.routingDnsFallback,
            value: value.address,
            enabled: enabled,
            onChanged: (text) => onChanged(value.copyWith(address: text)),
          ),
        ),
        if (onRemove != null)
          IconButton(
            tooltip: l.prototypeDelete,
            onPressed: enabled ? onRemove : null,
            icon: const Icon(LucideIcons.trash2, size: 18),
          ),
      ],
    );
  }
}

class RoutingSniffingSettingsForm extends StatelessWidget {
  final RoutingSniffingSettings value;
  final ValueChanged<RoutingSniffingSettings> onChanged;
  final bool enabled;
  final bool fakeDns;
  final Widget? leading;

  const RoutingSniffingSettingsForm({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.fakeDns = false,
    this.leading,
  });

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return RoutingCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RoutingCardHeader(
            title: l.routingSniffingSettings,
            icon: LucideIcons.scanSearch,
            help: [
              l.routingSniffingHint,
              l.routingSniffingRouteOnlyHint,
              l.routingSniffingMetadataOnlyHint,
            ],
          ),
          ?leading,
          _OptionSwitch(
            icon: LucideIcons.scanSearch,
            title: l.routingSniffingEnabled,
            value: value.enabled,
            enabled: enabled && !fakeDns,
            onChanged: (selected) =>
                onChanged(value.copyWith(enabled: selected)),
          ),
          if (fakeDns) _HelpPadding(text: l.routingSniffingFakeDnsHint),
          _OptionSwitch(
            icon: LucideIcons.route,
            title: l.routingSniffingRouteOnly,
            value: value.routeOnly,
            enabled: enabled && value.enabled,
            onChanged: (selected) =>
                onChanged(value.copyWith(routeOnly: selected)),
            divider: false,
          ),
          _RoutingDetails(
            title: l.routingSniffingMore,
            child: _OptionSwitch(
              icon: LucideIcons.fileSearch,
              title: l.routingSniffingMetadataOnly,
              value: value.metadataOnly,
              enabled: enabled && value.enabled,
              onChanged: (selected) =>
                  onChanged(value.copyWith(metadataOnly: selected)),
              divider: false,
            ),
          ),
        ],
      ),
    );
  }
}

class RoutingSelectionSettingsForm extends StatelessWidget {
  final RoutingSelectionSettings value;
  final ValueChanged<RoutingSelectionSettings> onChanged;
  final bool enabled;
  final int entryCount;
  final bool fullWidth;

  const RoutingSelectionSettingsForm({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.entryCount = 1,
    this.fullWidth = false,
  });

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final choices = {
      'roundRobin': l.routingSelectionRoundRobin,
      'leastPing': l.routingSelectionLeastPing,
    };
    final picker = _OptionPicker(
      semanticLabel: fullWidth ? l.routingSelectionModeLabel : null,
      value: value.type,
      labels: choices,
      enabled: enabled,
      onChanged: (selected) => onChanged(value.copyWith(type: selected)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (fullWidth)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l.routingSelectionModeLabel,
                        style: AppTypography.fieldLabel.copyWith(
                          color: ColorManager.palette(context).foreground,
                        ),
                      ),
                    ),
                    PageHelpButton(
                      title: l.routingSelectionModeLabel,
                      messages: [l.routingSelectionHint],
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                picker,
              ],
            ),
          )
        else
          RoutingSettingRow(
            icon: LucideIcons.gitBranch,
            title: l.routingSelectionStrategy,
            help: l.routingSelectionHint,
            below: picker,
          ),
        if (value.type == 'leastPing') ...[
          if (entryCount < 2) _HelpPadding(text: l.routingSelectionSingleHint),
          _RoutingDetails(
            title: l.routingSelectionProbeSettings,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                DnsTextField(
                  label: l.routingSelectionProbeUrl,
                  value: value.probeURL,
                  enabled: enabled,
                  onChanged: (text) =>
                      onChanged(value.copyWith(probeURL: text)),
                ),
                _OptionPicker(
                  label: l.routingSelectionProbeInterval,
                  value: value.probeInterval,
                  enabled: enabled,
                  labels: {
                    '30s': l.routingSelectionInterval30,
                    '60s': l.routingSelectionInterval60,
                    '300s': l.routingSelectionInterval300,
                    if (!const [
                      '30s',
                      '60s',
                      '300s',
                    ].contains(value.probeInterval))
                      value.probeInterval: value.probeInterval,
                  },
                  onChanged: (selected) =>
                      onChanged(value.copyWith(probeInterval: selected)),
                ),
                _OptionSwitch(
                  icon: LucideIcons.gitFork,
                  title: l.routingSelectionProbeConcurrency,
                  value: value.enableConcurrency,
                  enabled: enabled,
                  onChanged: (selected) =>
                      onChanged(value.copyWith(enableConcurrency: selected)),
                  divider: false,
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _OptionSwitch extends StatelessWidget {
  final IconData icon;
  final String title;
  final bool value;
  final bool enabled;
  final bool divider;
  final ValueChanged<bool> onChanged;
  const _OptionSwitch({
    required this.icon,
    required this.title,
    required this.value,
    required this.enabled,
    required this.onChanged,
    this.divider = true,
  });
  @override
  Widget build(BuildContext context) => RoutingSettingRow(
    icon: icon,
    title: title,
    enabled: enabled,
    divider: divider,
    leading: Semantics(
      label: title,
      child: AppSwitch(value: value, enabled: enabled, onChanged: onChanged),
    ),
  );
}

class _RoutingDetails extends StatefulWidget {
  final String title;
  final Widget child;
  const _RoutingDetails({required this.title, required this.child});
  @override
  State<_RoutingDetails> createState() => _RoutingDetailsState();
}

class _RoutingDetailsState extends State<_RoutingDetails> {
  bool open = false;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Semantics(
        button: true,
        expanded: open,
        child: TextButton(
          onPressed: () => setState(() => open = !open),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
          ),
          child: Row(
            children: [
              Expanded(child: Text(widget.title, textAlign: TextAlign.start)),
              Icon(
                open ? LucideIcons.chevronDown : LucideIcons.chevronRightDir,
                size: 18,
              ),
            ],
          ),
        ),
      ),
      Offstage(
        offstage: !open,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(18, 8, 18, 16),
          child: widget.child,
        ),
      ),
    ],
  );
}

class _OptionPicker extends StatelessWidget {
  final String? label;
  final String? semanticLabel;
  final String value;
  final Map<String, String> labels;
  final bool enabled;
  final ValueChanged<String> onChanged;
  const _OptionPicker({
    super.key,
    this.label,
    this.semanticLabel,
    required this.value,
    required this.labels,
    required this.enabled,
    required this.onChanged,
  });
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 6,
    children: [
      if (label != null)
        Text(
          label!,
          style: AppTypography.fieldLabel.copyWith(
            color: ColorManager.palette(context).foreground,
          ),
        ),
      AppMenuButton<String>(
        entries: [
          for (final option in labels.entries)
            AppMenuEntry.item(value: option.key, title: option.value),
        ],
        onSelected: onChanged,
        triggerBuilder: (open) => OutlinedButton(
          onPressed: enabled ? open : null,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  labels[value] ?? value,
                  style: AppTypography.rowValue,
                  semanticsLabel: semanticLabel == null
                      ? null
                      : '$semanticLabel: ${labels[value] ?? value}',
                  textAlign: TextAlign.start,
                ),
              ),
              const Icon(LucideIcons.chevronDown, size: 16),
            ],
          ),
        ),
      ),
    ],
  );
}

class _HelpPadding extends StatelessWidget {
  final String text;
  const _HelpPadding({required this.text});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(18, 0, 18, 12),
    child: Text(
      text,
      style: AppTypography.routingRowDescription.copyWith(
        color: ColorManager.palette(context).mutedForeground,
      ),
    ),
  );
}
