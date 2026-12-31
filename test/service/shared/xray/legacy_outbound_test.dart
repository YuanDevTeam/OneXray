import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/service/shared/xray/legacy_outbound.dart';

const _uuid = '11111111-1111-4111-8111-111111111111';

void main() {
  test('flattens single-element legacy vnext for vless and vmess without mutating source', () {
    final vless = <String, dynamic>{
      'tag': 'proxy-nl-via-ru-vds16',
      'protocol': 'vless',
      'settings': {
        'vnext': [
          {
            'address': 'nl.example.test',
            'port': 443,
            'users': [
              {
                'id': _uuid,
                'encryption': 'none',
                'flow': 'xtls-rprx-vision',
                'level': 0,
                'email': 'u@example.test',
                'seed': 'seed-value',
                'reverse': {'tag': 'rev'},
                'testpre': 2,
                'testseed': [1, 2, 3, 4],
              },
            ],
          },
        ],
        'multiplex': {'maxInnerConns': 8},
      },
      'streamSettings': {
        'network': 'raw',
        'security': 'reality',
        'sockopt': {'dialerProxy': 'ru-vds16'},
      },
      'mux': {'enabled': false},
    };
    final vlessBefore = jsonEncode(vless);
    final flatVless = LegacyOutboundCompatibility.normalizeOutbound(vless);
    expect(flatVless['settings'], {
      'address': 'nl.example.test',
      'port': 443,
      'id': _uuid,
      'encryption': 'none',
      'flow': 'xtls-rprx-vision',
      'level': 0,
      'email': 'u@example.test',
      'seed': 'seed-value',
      'reverse': {'tag': 'rev'},
      'testpre': 2,
      'testseed': [1, 2, 3, 4],
      'multiplex': {'maxInnerConns': 8},
    });
    expect(flatVless['streamSettings'], vless['streamSettings']);
    expect(flatVless['mux'], vless['mux']);
    expect(jsonEncode(vless), vlessBefore);
    // Normalization is idempotent.
    expect(LegacyOutboundCompatibility.normalizeOutbound(flatVless), flatVless);

    final vmess = <String, dynamic>{
      'tag': 'legacy-vmess',
      'protocol': 'vmess',
      'settings': {
        'vnext': [
          {
            'address': 'vmess.example.test',
            'port': '8443',
            'users': [
              {
                'id': _uuid,
                'security': 'auto',
                'alterId': 0,
                'level': 1,
                'email': 'vm@example.test',
                'experiments': 'TimeDrift',
              },
            ],
          },
        ],
      },
    };
    final flatVmess = LegacyOutboundCompatibility.normalizeOutbound(vmess);
    expect(flatVmess['settings'], {
      'address': 'vmess.example.test',
      'port': 8443,
      'id': _uuid,
      'security': 'auto',
      'level': 1,
      'email': 'vm@example.test',
      'experiments': 'TimeDrift',
    });
  });

  test('flattens single-element legacy servers for trojan, shadowsocks, socks, and http', () {
    final trojan = LegacyOutboundCompatibility.normalizeOutbound({
      'protocol': 'trojan',
      'settings': {
        'servers': [
          {
            'address': 'trojan.example.test',
            'port': 443,
            'password': 'secret',
            'email': 't@example.test',
            'level': 2,
          },
        ],
      },
    });
    expect(trojan['settings'], {
      'address': 'trojan.example.test',
      'port': 443,
      'password': 'secret',
      'email': 't@example.test',
      'level': 2,
    });

    final shadowsocks = LegacyOutboundCompatibility.normalizeOutbound({
      'protocol': 'shadowsocks',
      'settings': {
        'servers': [
          {
            'address': 'ss.example.test',
            'port': 8388,
            'method': 'aes-256-gcm',
            'password': 'pw',
            'email': 'ss@example.test',
            'level': 0,
          },
        ],
      },
    });
    expect(shadowsocks['settings'], {
      'address': 'ss.example.test',
      'port': 8388,
      'method': 'aes-256-gcm',
      'password': 'pw',
      'email': 'ss@example.test',
      'level': 0,
    });

    final socksAnon = LegacyOutboundCompatibility.normalizeOutbound({
      'protocol': 'socks',
      'settings': {
        'servers': [
          {'address': '127.0.0.1', 'port': 1080},
        ],
      },
    });
    expect(socksAnon['settings'], {'address': '127.0.0.1', 'port': 1080});

    final socksEmptyUsers = LegacyOutboundCompatibility.normalizeOutbound({
      'protocol': 'socks',
      'settings': {
        'servers': [
          {'address': '127.0.0.1', 'port': 1080, 'users': <dynamic>[]},
        ],
      },
    });
    expect(socksEmptyUsers['settings'], {'address': '127.0.0.1', 'port': 1080});

    final httpAuth = LegacyOutboundCompatibility.normalizeOutbound({
      'protocol': 'http',
      'settings': {
        'headers': {'User-Agent': 'Custom'},
        'servers': [
          {
            'address': 'proxy.example.test',
            'port': '8080',
            'users': [
              {
                'user': 'alice',
                'pass': 'bob',
                'level': 1,
                'email': 'a@example.test',
              },
            ],
          },
        ],
      },
    });
    expect(httpAuth['settings'], {
      'headers': {'User-Agent': 'Custom'},
      'address': 'proxy.example.test',
      'port': 8080,
      'user': 'alice',
      'pass': 'bob',
      'level': 1,
      'email': 'a@example.test',
    });
  });

  test(
    'handles case-insensitive keys, null legacy keys, and invalid ports safely',
    () {
      final mixedCase = LegacyOutboundCompatibility.normalizeOutbound({
        'Protocol': 'VLESS',
        'Settings': {
          'Address': '',
          'Port': 0,
          'Vnext': [
            {
              'Address': 'mixed.example.test',
              'Port': ' 443 ',
              'Users': [
                {'ID': _uuid, 'Encryption': 'none'},
              ],
            },
          ],
        },
      });
      expect(mixedCase['Settings'], {
        'address': 'mixed.example.test',
        'port': 443,
        'id': _uuid,
        'encryption': 'none',
      });

      final nullVnext = LegacyOutboundCompatibility.normalizeOutbound({
        'protocol': 'vless',
        'settings': {
          'address': 'flat.example.test',
          'port': 443,
          'id': _uuid,
          'encryption': 'none',
          'vnext': null,
        },
      });
      expect(nullVnext['settings'], {
        'address': 'flat.example.test',
        'port': 443,
        'id': _uuid,
        'encryption': 'none',
      });

      for (final badPort in ['+443', '0', '70000', 'abc']) {
        final kept = LegacyOutboundCompatibility.normalizeOutbound({
          'protocol': 'trojan',
          'settings': {
            'servers': [
              {
                'address': 'trojan.example.test',
                'port': badPort,
                'password': 'pw',
              },
            ],
          },
        });
        expect(kept['settings']['port'], badPort);
      }
    },
  );

  test('leaves multi-element arrays and conflicting flat+legacy settings untouched for Core', () {
    final multiVnext = <String, dynamic>{
      'protocol': 'vless',
      'settings': {
        'vnext': [
          {
            'address': 'a.example.test',
            'port': 443,
            'users': [
              {'id': _uuid, 'encryption': 'none'},
            ],
          },
          {
            'address': 'b.example.test',
            'port': 443,
            'users': [
              {'id': _uuid, 'encryption': 'none'},
            ],
          },
        ],
      },
    };
    expect(
      LegacyOutboundCompatibility.normalizeOutbound(multiVnext),
      multiVnext,
    );

    final multiUsers = <String, dynamic>{
      'protocol': 'vless',
      'settings': {
        'vnext': [
          {
            'address': 'a.example.test',
            'port': 443,
            'users': [
              {'id': _uuid, 'encryption': 'none'},
              {'id': _uuid, 'encryption': 'none'},
            ],
          },
        ],
      },
    };
    expect(
      LegacyOutboundCompatibility.normalizeOutbound(multiUsers),
      multiUsers,
    );

    final multiServers = <String, dynamic>{
      'protocol': 'trojan',
      'settings': {
        'servers': [
          {'address': 'a.example.test', 'port': 443, 'password': 'p1'},
          {'address': 'b.example.test', 'port': 443, 'password': 'p2'},
        ],
      },
    };
    expect(
      LegacyOutboundCompatibility.normalizeOutbound(multiServers),
      multiServers,
    );

    final multiSocksUsers = <String, dynamic>{
      'protocol': 'socks',
      'settings': {
        'servers': [
          {
            'address': '127.0.0.1',
            'port': 1080,
            'users': [
              {'user': 'a', 'pass': '1'},
              {'user': 'b', 'pass': '2'},
            ],
          },
        ],
      },
    };
    expect(
      LegacyOutboundCompatibility.normalizeOutbound(multiSocksUsers),
      multiSocksUsers,
    );

    final conflicting = <String, dynamic>{
      'protocol': 'vless',
      'settings': {
        'address': 'flat.example.test',
        'vnext': [
          {
            'address': 'legacy.example.test',
            'port': 443,
            'users': [
              {'id': _uuid, 'encryption': 'none'},
            ],
          },
        ],
      },
    };
    expect(
      LegacyOutboundCompatibility.normalizeOutbound(conflicting),
      conflicting,
    );
    expect(
      LegacyOutboundCompatibility.hasResidualLegacyContainer(
        LegacyOutboundCompatibility.normalizeOutbound(multiUsers),
      ),
      isTrue,
    );
    expect(
      LegacyOutboundCompatibility.hasResidualLegacyContainer(
        LegacyOutboundCompatibility.normalizeOutbound(multiServers),
      ),
      isTrue,
    );
    expect(
      LegacyOutboundCompatibility.hasResidualLegacyContainer(
        LegacyOutboundCompatibility.normalizeOutbound(multiSocksUsers),
      ),
      isTrue,
    );
    expect(
      LegacyOutboundCompatibility.hasResidualLegacyContainer(
        LegacyOutboundCompatibility.normalizeOutbound(conflicting),
      ),
      isTrue,
    );
    expect(
      LegacyOutboundCompatibility.hasResidualLegacyContainer(
        LegacyOutboundCompatibility.normalizeOutbound({
          'Protocol': 'VLESS',
          'Settings': {'Vnext': 'malformed'},
        }),
      ),
      isTrue,
    );
    expect(
      LegacyOutboundCompatibility.hasResidualLegacyContainer(
        LegacyOutboundCompatibility.normalizeOutbound({
          'protocol': 'socks',
          'settings': {
            'address': 'flat.example.test',
            'port': 1080,
            'servers': null,
          },
        }),
      ),
      isFalse,
    );
  });
}
