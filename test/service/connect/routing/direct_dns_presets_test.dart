import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/service/connect/compiler.dart';
import 'package:onexray/service/connect/routing/direct_dns_presets.dart';
import 'package:onexray/service/connect/routing/options.dart';
import 'package:onexray/service/connect/routing/region_catalog.dart';
import 'package:onexray/service/connect/routing/smart/editor.dart';
import 'package:onexray/service/connect/settings.dart';

RegionCatalog _regions() => RegionCatalog.fromJson(
  {
    'geosite': {
      'CN': ['CN'],
      'RU': ['CATEGORY-RU'],
    },
    'geoip': {
      'CN': ['CN'],
      'HK': ['HK'],
      'RU': ['RU'],
      'US': ['US'],
    },
  },
  geositeCodes: ['CN', 'CATEGORY-RU'],
  geoipCodes: ['CN', 'HK', 'RU', 'US'],
);

ResolvedServer _node() => ResolvedServer(
  id: 1,
  sourceId: 0,
  outbound: {
    'tag': 'Node',
    'protocol': 'socks',
    'settings': {'address': '192.0.2.1', 'port': 1080},
  },
);

RuntimeOptions _runtimeOptions() => RuntimeOptions(
  platform: ConnectionPlatform.ios,
  sessionDirectory: '/tmp/onexray-test',
  metricsPort: 18001,
  socksPort: 18002,
);

void main() {
  test('bundled regional presets validate and resolve deterministically', () {
    for (final preset in [
      DirectDnsPresets.globalFallback,
      ...DirectDnsPresets.byRegion.values,
    ]) {
      expect(preset.resolvers, isNotEmpty);
      for (final resolver in preset.resolvers) {
        expect(() => resolver.validate(), returnsNormally);
      }
    }

    expect(DirectDnsPresets.resolve(['CN']).providerName, 'AliDNS');
    expect(DirectDnsPresets.resolve([' cn ']).resolvers.map((r) => r.address), [
      'tcp://223.5.5.5',
      'tcp://223.6.6.6',
    ]);
    expect(DirectDnsPresets.resolve(['RU']).providerName, 'Yandex DNS Basic');
    expect(DirectDnsPresets.resolve(['ru']).resolvers.map((r) => r.address), [
      'tcp://77.88.8.8',
      'tcp://77.88.8.1',
    ]);
    expect(DirectDnsPresets.resolve(['TW']).providerName, 'TWNIC Quad101');
    expect(
      DirectDnsPresets.resolve(['CA']).providerName,
      'CIRA Canadian Shield Private',
    );
    expect(DirectDnsPresets.resolve(['CZ']).providerName, 'CZ.NIC ODVR');

    // Multiple regions with a single matching preset use that preset.
    expect(DirectDnsPresets.resolve(['CN', 'HK']).providerName, 'AliDNS');
    expect(
      DirectDnsPresets.resolve(['BY', 'RU']).providerName,
      'Yandex DNS Basic',
    );
    // Duplicate matching region codes still resolve to the single preset.
    expect(DirectDnsPresets.resolve(['CN', 'cn']).providerName, 'AliDNS');

    // Empty, unmapped, or multi-preset selections fall back independent of order.
    for (final regions in [
      const <String>[],
      const ['US'],
      const ['CN', 'RU'],
      const ['RU', 'CN'],
    ]) {
      expect(
        DirectDnsPresets.resolve(regions),
        same(DirectDnsPresets.globalFallback),
      );
    }
  });

  test('SmartRoutingSettings preserves pre-upgrade custom DNS and defaults fresh configs to automatic', () {
    final fresh = SmartRoutingSettings.fromJson({});
    expect(fresh.directDnsMode, SmartDirectDnsMode.automatic);
    expect(fresh.directDnsAddress, 'tcp://223.5.5.5');
    expect(fresh.effectiveDns.effectiveDirectResolvers.map((r) => r.address), [
      'tcp://223.5.5.5',
      'tcp://223.6.6.6',
    ]);

    // Pre-upgrade DB/backup with explicit tcp://8.8.8.8 stays custom.
    final preUpgradeDefault = SmartRoutingSettings.fromJson({
      'directRegions': ['CN'],
      'dns': const RoutingDnsSettings().toJson(),
    });
    expect(preUpgradeDefault.directDnsMode, SmartDirectDnsMode.custom);
    expect(preUpgradeDefault.directDnsAddress, 'tcp://8.8.8.8');
    expect(
      preUpgradeDefault.effectiveDns.effectiveDirectResolvers.map(
        (r) => r.address,
      ),
      ['tcp://8.8.8.8'],
    );

    // Legacy directDnsAddress without directDnsMode stays custom.
    final legacyAddress = SmartRoutingSettings.fromJson({
      'directRegions': ['RU'],
      'directDnsAddress': '8.8.8.8',
    });
    expect(legacyAddress.directDnsMode, SmartDirectDnsMode.custom);
    expect(legacyAddress.directDnsAddress, '8.8.8.8');

    // Explicit automatic mode overrides stored custom directResolvers while
    // retaining them for switching back to custom.
    final toggledAutomatic = SmartRoutingSettings.fromJson({
      'directRegions': ['RU'],
      'directDnsMode': 'automatic',
      'dns': const RoutingDnsSettings(
        directResolvers: [RoutingDnsResolver(address: '1.1.1.1')],
      ).toJson(),
    });
    expect(toggledAutomatic.directDnsMode, SmartDirectDnsMode.automatic);
    expect(toggledAutomatic.directDnsAddress, 'tcp://77.88.8.8');
    expect(toggledAutomatic.dns.directAddress, '1.1.1.1');

    final roundTrip = SmartRoutingSettings.fromJson(toggledAutomatic.toJson());
    expect(roundTrip.directDnsMode, SmartDirectDnsMode.automatic);
    expect(roundTrip.directDnsAddress, 'tcp://77.88.8.8');
    expect(roundTrip.dns.directAddress, '1.1.1.1');

    // Inactive invalid custom draft does not block validation in automatic mode.
    final automaticWithDraft = SmartRoutingSettings(
      directRegions: const ['CN'],
      directDnsMode: SmartDirectDnsMode.automatic,
      dns: const RoutingDnsSettings(
        directResolvers: [RoutingDnsResolver(address: '')],
      ),
    );
    expect(() => automaticWithDraft.validate(), returnsNormally);

    expect(
      () => SmartRoutingSettings.fromJson({'directDnsMode': 'invalid'}),
      throwsFormatException,
    );
  });

  test('Smart Routing compiler uses regional Direct DNS in automatic mode and keeps Proxy DNS independent', () {
    List<String> directServerAddresses(SmartRoutingSettings smart) {
      final compiled = ConnectionCompiler.compile(
        settings: ConnectionSettings(
          trafficMode: TrafficMode.smart,
          smart: smart,
        ),
        entries: [_node()],
        regions: _regions(),
        options: _runtimeOptions(),
      ).config;
      final servers = (compiled['dns']['servers'] as List).cast<Map>();
      expect(
        servers
            .where((server) => server['tag'] == RoutingDnsSettings.proxyTag)
            .map((server) => server['address']),
        everyElement('tcp://8.8.8.8'),
      );
      return [
        for (final server in servers)
          if (server['tag'] == RoutingDnsSettings.directTag)
            server['address'] as String,
      ];
    }

    expect(
      directServerAddresses(SmartRoutingSettings(directRegions: const ['CN'])),
      ['tcp://223.5.5.5', 'tcp://223.6.6.6'],
    );
    expect(
      directServerAddresses(SmartRoutingSettings(directRegions: const ['RU'])),
      ['tcp://77.88.8.8', 'tcp://77.88.8.1'],
    );
    expect(
      directServerAddresses(SmartRoutingSettings(directRegions: const ['US'])),
      ['tcp://8.8.8.8'],
    );
    expect(
      directServerAddresses(
        SmartRoutingSettings(
          directRegions: const ['RU'],
          directDnsMode: SmartDirectDnsMode.custom,
          directDnsAddress: '1.1.1.1',
        ),
      ),
      ['1.1.1.1'],
    );
  });

  test('SmartRoutingEditorService.sameRuntime tracks effective direct DNS changes', () {
    final cnAuto = SmartRoutingSettings(directRegions: const ['CN']);
    final ruAuto = SmartRoutingSettings(directRegions: const ['RU']);
    expect(
      SmartRoutingEditorService.sameRuntime(
        ConnectionSettings(smart: cnAuto),
        ruAuto,
        _regions(),
      ),
      isFalse,
    );

    // Same effective fallback resolver (tcp://8.8.8.8) requires no reconnect.
    final usAuto = SmartRoutingSettings(directRegions: const ['US']);
    final usCustomDefault = SmartRoutingSettings(
      directRegions: const ['US'],
      directDnsMode: SmartDirectDnsMode.custom,
    );
    expect(
      SmartRoutingEditorService.sameRuntime(
        ConnectionSettings(smart: usAuto),
        usCustomDefault,
        _regions(),
      ),
      isTrue,
    );

    // Editing stored custom resolvers while staying in automatic mode does not
    // change runtime.
    final cnAutoEditedCustom = SmartRoutingSettings.fromJson({
      ...cnAuto.toJson(),
      'dns': cnAuto.dns.withDirectAddress('1.1.1.1').toJson(),
    });
    expect(
      SmartRoutingEditorService.sameRuntime(
        ConnectionSettings(smart: cnAuto),
        cnAutoEditedCustom,
        _regions(),
      ),
      isTrue,
    );
  });
}
