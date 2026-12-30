import 'package:onexray/service/connect/routing/options.dart';

/// Controls whether Smart Routing resolves direct domains using the bundled
/// regional preset or explicit user-configured direct DNS resolvers.
enum SmartDirectDnsMode { automatic, custom }

/// One verified regional or global Direct DNS preset.
final class DirectDnsPreset {
  final String? regionCode;
  final String providerName;
  final List<RoutingDnsResolver> resolvers;

  const DirectDnsPreset({
    required this.regionCode,
    required this.providerName,
    required this.resolvers,
  });

  String get primaryAddress => resolvers.first.address;

  String get addressesSummary =>
      resolvers.map((resolver) => resolver.address).join(', ');
}

/// Bundled regional Direct DNS presets for Smart Routing Automatic mode.
///
/// Addresses use explicit TCP transport (`tcp://`) to stay consistent with
/// OneXray's managed resolver defaults and avoid plaintext UDP/53 interception.
abstract final class DirectDnsPresets {
  static const globalFallback = DirectDnsPreset(
    regionCode: null,
    providerName: 'Google Public DNS',
    resolvers: RoutingDnsSettings.defaultResolvers,
  );

  static const Map<String, DirectDnsPreset> byRegion = {
    'CN': DirectDnsPreset(
      regionCode: 'CN',
      providerName: 'AliDNS',
      resolvers: [
        RoutingDnsResolver(address: 'tcp://223.5.5.5'),
        RoutingDnsResolver(address: 'tcp://223.6.6.6'),
      ],
    ),
    'RU': DirectDnsPreset(
      regionCode: 'RU',
      providerName: 'Yandex DNS Basic',
      resolvers: [
        RoutingDnsResolver(address: 'tcp://77.88.8.8'),
        RoutingDnsResolver(address: 'tcp://77.88.8.1'),
      ],
    ),
    'TW': DirectDnsPreset(
      regionCode: 'TW',
      providerName: 'TWNIC Quad101',
      resolvers: [
        RoutingDnsResolver(address: 'tcp://101.101.101.101'),
        RoutingDnsResolver(address: 'tcp://101.102.103.104'),
      ],
    ),
    'CA': DirectDnsPreset(
      regionCode: 'CA',
      providerName: 'CIRA Canadian Shield Private',
      resolvers: [
        RoutingDnsResolver(address: 'tcp://149.112.121.10'),
        RoutingDnsResolver(address: 'tcp://149.112.122.10'),
      ],
    ),
    'CZ': DirectDnsPreset(
      regionCode: 'CZ',
      providerName: 'CZ.NIC ODVR',
      resolvers: [
        RoutingDnsResolver(address: 'tcp://193.17.47.1'),
        RoutingDnsResolver(address: 'tcp://185.43.135.1'),
      ],
    ),
  };

  /// Resolves the effective preset for an unordered set of [directRegions].
  ///
  /// Uses a regional preset only when the selected regions match exactly one
  /// preset so region selection order never changes DNS behavior.
  static DirectDnsPreset resolve(Iterable<String> directRegions) {
    DirectDnsPreset? matched;
    for (final rawCode in directRegions) {
      final preset = byRegion[rawCode.trim().toUpperCase()];
      if (preset == null) continue;
      if (matched != null && matched.regionCode != preset.regionCode) {
        return globalFallback;
      }
      matched = preset;
    }
    return matched ?? globalFallback;
  }
}
