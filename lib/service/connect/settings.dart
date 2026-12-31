import 'package:onexray/service/connect/routing/direct_dns_presets.dart';
import 'package:onexray/service/connect/routing/options.dart';

enum ConnectionPlatform { ios, macos, android, windows, linux }

enum SelectionKind { automatic, source, server }

enum TrafficMode { smart, allVpn, custom }

class ServerSelection {
  final SelectionKind kind;
  final int? id;

  const ServerSelection.automatic() : kind = SelectionKind.automatic, id = null;
  const ServerSelection.server(int this.id) : kind = SelectionKind.server;
  const ServerSelection.source(int this.id) : kind = SelectionKind.source;

  factory ServerSelection.fromJson(Map<String, dynamic> value) {
    final kind = SelectionKind.values
        .where((kind) => kind.name == value['kind'])
        .firstOrNull;
    return switch (kind) {
      SelectionKind.automatic => const ServerSelection.automatic(),
      SelectionKind.server => ServerSelection.server(value['id'] as int),
      SelectionKind.source => ServerSelection.source(value['id'] as int),
      null => const ServerSelection.automatic(),
    };
  }

  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    if (id != null) 'id': id,
  };
}

class SmartRoutingSettings {
  final int entryCount;
  final List<String> directRegions;
  final bool directPrivate;
  final bool directApple;
  final bool directWindows;
  final bool proxyGooglePlay;
  final bool directDns;
  final SmartDirectDnsMode directDnsMode;
  final RoutingDnsSettings dns;
  final RoutingSniffingSettings sniffing;
  final RoutingSelectionSettings selection;
  DirectDnsPreset get resolvedDirectDnsPreset =>
      DirectDnsPresets.resolve(directRegions);
  RoutingDnsSettings get effectiveDns =>
      directDnsMode == SmartDirectDnsMode.automatic
      ? dns.copyWith(directResolvers: resolvedDirectDnsPreset.resolvers)
      : dns;
  String get directDnsAddress => effectiveDns.directAddress;
  final bool fakeDns;
  final bool fragment;
  final bool blockAds;

  bool get hasCnDirect =>
      directRegions.any((code) => code.toUpperCase() == 'CN');

  static bool _hasDefaultDirectResolvers(RoutingDnsSettings dns) {
    final resolvers = dns.effectiveDirectResolvers;
    return resolvers.length == 1 &&
        resolvers.single.address.trim() == RoutingDnsSettings.defaultAddress;
  }

  static SmartDirectDnsMode _parseDirectDnsMode(Map<String, dynamic> value) {
    final raw = value['directDnsMode'];
    if (raw != null) {
      if (raw is! String) {
        throw const FormatException('Unsupported direct DNS mode');
      }
      return switch (raw) {
        'automatic' => SmartDirectDnsMode.automatic,
        'custom' => SmartDirectDnsMode.custom,
        _ => throw const FormatException('Unsupported direct DNS mode'),
      };
    }
    // Preserve pre-upgrade configs and backups that stored direct DNS
    // addresses without directDnsMode (an explicit tcp://8.8.8.8 must stay
    // custom rather than silently switching to a regional preset).
    if (value['directDnsAddress'] != null) {
      return SmartDirectDnsMode.custom;
    }
    final dnsJson = value['dns'];
    if (dnsJson is Map &&
        dnsJson['directResolvers'] is List &&
        (dnsJson['directResolvers'] as List).isNotEmpty) {
      return SmartDirectDnsMode.custom;
    }
    return SmartDirectDnsMode.automatic;
  }

  SmartRoutingSettings({
    this.entryCount = 1,
    Iterable<String> directRegions = const ['CN'],
    this.directPrivate = true,
    this.directApple = true,
    this.directWindows = true,
    this.proxyGooglePlay = false,
    this.directDns = true,
    SmartDirectDnsMode? directDnsMode,
    String? directDnsAddress,
    RoutingDnsSettings? dns,
    this.sniffing = const RoutingSniffingSettings(),
    this.selection = const RoutingSelectionSettings(),
    this.fakeDns = false,
    this.fragment = false,
    this.blockAds = false,
  }) : directDnsMode =
           directDnsMode ??
           (directDnsAddress != null ||
                   (dns != null && !_hasDefaultDirectResolvers(dns))
               ? SmartDirectDnsMode.custom
               : SmartDirectDnsMode.automatic),
       dns = directDnsAddress == null
           ? (dns ?? const RoutingDnsSettings())
           : (dns ?? const RoutingDnsSettings()).withDirectAddress(
               directDnsAddress,
             ),
       directRegions = List.unmodifiable(directRegions) {
    if (entryCount < 1 || entryCount > 3) {
      throw const FormatException('Entry count must be 1–3');
    }
  }

  factory SmartRoutingSettings.fromJson(Map<String, dynamic> value) =>
      SmartRoutingSettings(
        entryCount: value['entryCount'] as int? ?? 1,
        directRegions:
            (value['directRegions'] as List?)?.cast<String>() ?? ['CN'],
        directPrivate: value['directPrivate'] as bool? ?? true,
        directApple: value['directApple'] as bool? ?? true,
        directWindows: value['directWindows'] as bool? ?? true,
        proxyGooglePlay: value['proxyGooglePlay'] as bool? ?? false,
        directDns: value['directDns'] as bool? ?? true,
        directDnsMode: _parseDirectDnsMode(value),
        directDnsAddress: value['directDnsAddress'] as String?,
        dns: RoutingDnsSettings.fromJson(
          value['dns'] as Map<String, dynamic>? ?? {},
        ),
        sniffing: RoutingSniffingSettings.fromJson(
          value['sniffing'] as Map<String, dynamic>? ?? {},
        ),
        selection: RoutingSelectionSettings.fromJson(
          value['selection'] as Map<String, dynamic>? ?? {},
        ),
        fakeDns: value['fakeDns'] as bool? ?? false,
        fragment: value['fragment'] as bool? ?? false,
        blockAds: value['blockAds'] as bool? ?? false,
      );

  Map<String, dynamic> toJson() => {
    'entryCount': entryCount,
    'directRegions': directRegions,
    'directPrivate': directPrivate,
    'directApple': directApple,
    'directWindows': directWindows,
    'proxyGooglePlay': proxyGooglePlay,
    'directDns': directDns,
    'directDnsMode': directDnsMode.name,
    'dns': dns.toJson(),
    'sniffing': sniffing.toJson(),
    'selection': selection.toJson(),
    'fakeDns': fakeDns,
    'fragment': fragment,
    'blockAds': blockAds,
  };

  void validate() {
    effectiveDns.validate(directEnabled: directDns);
    sniffing.validate(fakeDns: fakeDns);
    selection.validate();
  }
}

/// Retains the normal selection while Raw is active. The coordinator stores
/// this value together with tunnel/log settings in one database transaction.
class ConnectionSettings {
  final bool expert;
  final int? rawId;
  final ServerSelection selection;

  /// Device-local ordinary intent retained while a provider graph is selected.
  /// It is never an input to compilation or part of connection-asset backups.
  final ServerSelection? rememberedOrdinarySelection;
  final int? configuredFinalExitId;
  final TrafficMode trafficMode;
  final int? customId;
  final SmartRoutingSettings smart;

  ConnectionSettings({
    this.expert = false,
    this.rawId,
    this.selection = const ServerSelection.automatic(),
    this.rememberedOrdinarySelection,
    int? finalExitId,
    this.trafficMode = TrafficMode.smart,
    this.customId,
    SmartRoutingSettings? smart,
  }) : configuredFinalExitId = finalExitId,
       smart = smart ?? SmartRoutingSettings();

  factory ConnectionSettings.fromJson(Map<String, dynamic> value) {
    final smartJson = value['smart'] as Map<String, dynamic>? ?? const {};
    return ConnectionSettings(
      expert: value['expert'] as bool? ?? false,
      rawId: value['rawId'] as int?,
      selection: ServerSelection.fromJson(
        value['selection'] as Map<String, dynamic>? ?? {'kind': 'automatic'},
      ),
      rememberedOrdinarySelection: _readRememberedSelection(
        value['rememberedOrdinarySelection'],
      ),
      finalExitId: value.containsKey('finalExitId')
          ? value['finalExitId'] as int?
          : smartJson['finalExitId'] as int?,
      trafficMode: TrafficMode.values.byName(
        value['trafficMode'] as String? ?? 'smart',
      ),
      customId: value['customId'] as int?,
      smart: SmartRoutingSettings.fromJson(smartJson),
    );
  }

  Map<String, dynamic> toJson() => {
    'expert': expert,
    'rawId': rawId,
    'selection': selection.toJson(),
    if (rememberedOrdinarySelection != null)
      'rememberedOrdinarySelection': rememberedOrdinarySelection!.toJson(),
    'finalExitId': configuredFinalExitId,
    'trafficMode': trafficMode.name,
    'customId': customId,
    'smart': smart.toJson(),
  };

  int requiredEntries({int? customEntryCount}) {
    if (expert) return 0;
    if (selection.kind == SelectionKind.server ||
        trafficMode == TrafficMode.allVpn) {
      return 1;
    }
    return switch (trafficMode) {
      TrafficMode.smart => smart.entryCount,
      TrafficMode.allVpn => 1,
      TrafficMode.custom =>
        customEntryCount ?? (throw StateError('Custom route is required')),
    };
  }

  int? get finalExitId => expert ? null : configuredFinalExitId;

  static ServerSelection? _readRememberedSelection(Object? value) {
    if (value is! Map) return null;
    final kind = value['kind'];
    if (kind == 'automatic') return const ServerSelection.automatic();
    final id = value['id'];
    if (id is! int) return null;
    if (kind == 'source' && id >= 0) return ServerSelection.source(id);
    if (kind == 'server' && id > 0) return ServerSelection.server(id);
    return null;
  }
}
