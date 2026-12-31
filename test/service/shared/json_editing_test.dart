import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/tools/json_document.dart';
import 'package:onexray/service/shared/json_editing.dart';

List<JsonCompletion> completions(
  String marked,
  JsonEditorKind kind, {
  List<String> domains = const [],
  List<String> ips = const [],
}) {
  final offset = marked.indexOf('|');
  assert(offset >= 0);
  return JsonEditing.complete(
    marked.replaceFirst('|', ''),
    offset,
    kind,
    domainSuggestions: domains,
    ipSuggestions: ips,
  );
}

List<String> labels(String marked, JsonEditorKind kind) =>
    completions(marked, kind).map((value) => value.label).toList();

void main() {
  test('advanced loopback completions include its virtual inbound tag', () {
    expect(
      labels(
        '{"outbounds":[{}, {"protocol":"lo|"}]}',
        JsonEditorKind.advancedRouting,
      ),
      ['loopback'],
    );
    const source =
        '{"outbounds":[{}, {"tag":"dns-forward","protocol":"loopback","settings":{"inboundTag":"dns-forward"}}],"routing":{"rules":[{"inboundTag":["dns-|"]}]}}';
    expect(labels(source, JsonEditorKind.advancedRouting), ['dns-forward']);
    expect(
      labels(
        '{"outbounds":[{}, {"protocol":"lo|"}]}',
        JsonEditorKind.customRouting,
      ),
      isEmpty,
    );
  });

  test('ordinary DNS helper completions match the editable record policy', () {
    String source(String rules) =>
        '{"outbounds":[{}, {"tag":"dnsOut","protocol":"dns","settings":{"rules":[$rules]}}]}';
    expect(
      labels(
        source('{"action":"|","qType":"1,28"}'),
        JsonEditorKind.customRouting,
      ),
      ['hijack'],
    );
    expect(
      labels(
        source('{"action":"hijack","qType":"1,28"},{"action":"|"}'),
        JsonEditorKind.customRouting,
      ),
      ['direct', 'return'],
    );
    expect(labels(source('{"action":"|"}'), JsonEditorKind.raw), [
      'hijack',
      'direct',
      'drop',
      'return',
    ]);
  });

  test('completes object keys and protocol enums in both node input forms', () {
    expect(labels('{"pro|"}', JsonEditorKind.outbound), ['protocol']);
    expect(labels('{"protocol":"vl|"}', JsonEditorKind.outbound), ['vless']);
    expect(labels('{"out|"}', JsonEditorKind.outbound), ['outbounds']);
    expect(labels('{"outbounds":[],"|"}', JsonEditorKind.outbound), isEmpty);
    expect(labels('{"outbounds":[{"pro|"}]}', JsonEditorKind.outbound), [
      'protocol',
    ]);
    expect(
      labels('{"outbounds":[{"protocol":"vm|"}]}', JsonEditorKind.outbound),
      ['vmess'],
    );
    expect(
      labels(
        '{"protocol":"vless","settings":{"vn|"}}',
        JsonEditorKind.outbound,
      ),
      isEmpty,
    );
    expect(
      labels(
        '{"protocol":"vless","settings":{"mu|"}}',
        JsonEditorKind.outbound,
      ),
      ['multiplex'],
    );
  });

  test('completes the core TUN DNS and WFP options only in Raw', () {
    String settings(String body, {String protocol = 'tun'}) =>
        '{"inbounds":[{"tag":"tunIn","protocol":"$protocol","settings":{$body}}]}';
    expect(labels(settings('"autoSystem|"'), JsonEditorKind.raw), [
      'autoSystemRoutingTable',
      'autoSystemDnsToGateway',
      'autoSystemWfpBlockLeak',
    ]);
    expect(
      labels(settings('"autoSystemWfpBlockLeak":["|"]'), JsonEditorKind.raw),
      [
        'dns',
        'misconfigtun',
        'windnsclient',
        'all',
        'allexceptlan',
        'tcp',
        'udp',
        'icmp',
        '53',
        '8000-8100',
      ],
    );
    for (final (prefix, expected) in [
      ('mi', ['misconfigtun']),
      ('tcp/', ['tcp/53', 'tcp/853']),
      ('udp/', ['udp/53', 'udp/853']),
      ('192.0.', ['192.0.2.0/24:udp/53']),
      ('[2001:', ['[2001:db8::/32]:icmp']),
    ]) {
      expect(
        labels(
          settings('"autoSystemWfpBlockLeak":["$prefix|"]'),
          JsonEditorKind.raw,
        ),
        expected,
      );
    }
    expect(
      labels(settings('"autoSystem|"'), JsonEditorKind.advancedRouting),
      isEmpty,
    );
    expect(
      labels(settings('"autoSystem|"', protocol: 'socks'), JsonEditorKind.raw),
      isEmpty,
    );
    expect(
      labels(
        settings('"autoSystemWfpBlockLeak":["|"]', protocol: 'socks'),
        JsonEditorKind.raw,
      ),
      isEmpty,
    );
    for (final kind in [
      JsonEditorKind.outbound,
      JsonEditorKind.customRouting,
      JsonEditorKind.advancedRouting,
    ]) {
      expect(labels(settings('"autoSystemWfpBlockLeak":["|"]'), kind), isEmpty);
    }
    expect(
      labels(
        '{"future":{"protocol":"tun","settings":{"autoSystemWfpBlockLeak":["|"]}}}',
        JsonEditorKind.raw,
      ),
      isEmpty,
    );
    expect(
      labels(
        settings('"autoSystemWfpBlockLeak":["tcp/8443|"]'),
        JsonEditorKind.raw,
      ),
      isEmpty,
    );
    final marked = settings('"autoSystemWfpBlockLeak":["tcp/8|"],"mtu":1500');
    final completion = completions(marked, JsonEditorKind.raw).single;
    final text = marked.replaceFirst('|', '');
    final inserted = jsonDecode(
      text.replaceRange(
        completion.start,
        completion.end,
        completion.insertText,
      ),
    );
    expect(inserted['inbounds'].single['settings'], {
      'autoSystemWfpBlockLeak': ['tcp/853'],
      'mtu': 1500,
    });
  });

  test('FakeDNS uses the canonical key and recognizes both pool forms', () {
    for (final kind in [JsonEditorKind.raw, JsonEditorKind.advancedRouting]) {
      expect(labels('{"fake|"}', kind), ['fakeDns']);
      for (final key in ['fakeDns', 'fakedns']) {
        expect(labels('{"$key":{"ip|"}}', kind), ['ipPool']);
        expect(labels('{"$key":[{"pool|"}]}', kind), ['poolSize']);
      }
    }
    expect(labels('{"fake|"}', JsonEditorKind.customRouting), isEmpty);
  });

  test('WireGuard removes only the obsolete settings strategy suggestions', () {
    for (final kind in [JsonEditorKind.outbound, JsonEditorKind.raw]) {
      String source(String body) => kind == JsonEditorKind.outbound
          ? '{"protocol":"wireguard",$body}'
          : '{"outbounds":[{"protocol":"wireguard",$body}]}';
      expect(labels(source('"settings":{"dom|"}'), kind), isEmpty);
      expect(
        labels(source('"settings":{"domainStrategy":"U|"}'), kind),
        isEmpty,
      );
      expect(labels(source('"settings":{"remote|"}'), kind), ['remoteDNS']);
      expect(
        labels(
          source('"streamSettings":{"sockopt":{"domainStrategy":"UseIPv|"}}'),
          kind,
        ),
        ['UseIPv4', 'UseIPv6', 'UseIPv4v6', 'UseIPv6v4'],
      );
    }
    expect(
      labels(
        '{"protocol":"freedom","settings":{"domainStrategy":"UseIPv|"}}',
        JsonEditorKind.outbound,
      ),
      ['UseIPv4', 'UseIPv6', 'UseIPv4v6', 'UseIPv6v4'],
    );
  });

  test('dialing suggestions follow socket, DNS and routing contexts', () {
    for (final kind in [JsonEditorKind.outbound, JsonEditorKind.raw]) {
      String outbound(String body) => kind == JsonEditorKind.outbound
          ? '{$body}'
          : '{"outbounds":[{$body}]}';
      String socket(String body) =>
          outbound('"streamSettings":{"sockopt":{$body}}');
      expect(labels(socket('"hap|"'), kind), ['happyEyeballs']);
      expect(labels(socket('"happyEyeballs":{"|"}'), kind), [
        'prioritizeIPv6',
        'tryDelayMs',
        'interleave',
        'maxConcurrentTry',
      ]);
      expect(labels(socket('"domainStrategy":"Use|"'), kind), [
        'UseIP',
        'UseIPv4',
        'UseIPv6',
        'UseIPv4v6',
        'UseIPv6v4',
      ]);
      expect(labels(socket('"domainStrategy":"Force|"'), kind), [
        'ForceIP',
        'ForceIPv4',
        'ForceIPv6',
        'ForceIPv4v6',
        'ForceIPv6v4',
      ]);
      expect(labels(outbound('"tar|"'), kind), ['targetStrategy']);
      expect(labels(outbound('"targetStrategy":"ForceIPv6v|"'), kind), [
        'ForceIPv6v4',
      ]);
      expect(
        labels(outbound('"protocol":"freedom","settings":{"tar|"}'), kind),
        ['targetStrategy'],
      );
    }
    expect(labels('{"dns":{"queryStrategy":"Use|"}}', JsonEditorKind.raw), [
      'UseIP',
      'UseIPv4',
      'UseIPv6',
      'UseSystem',
    ]);
    expect(
      labels(
        '{"dns":{"servers":[{"queryStrategy":"UseS|"}]}}',
        JsonEditorKind.raw,
      ),
      ['UseSystem'],
    );
    expect(labels('{"routing":{"domainStrategy":"|"}}', JsonEditorKind.raw), [
      'AsIs',
      'IPIfNonMatch',
      'IPOnDemand',
    ]);
    for (final marked in [
      '{"future":{"sockopt":{"hap|"}}}',
      '{"future":{"happyEyeballs":{"in|"}}}',
      '{"future":{"domainStrategy":"Use|"}}',
      '{"future":{"targetStrategy":"Use|"}}',
    ]) {
      expect(labels(marked, JsonEditorKind.raw), isEmpty);
    }
  });

  test('advanced templates only suggest supported dialing fields', () {
    String outbound(String body) => '{"outbounds":[{},{$body}]}';
    for (final body in [
      '"tar|"',
      '"targetStrategy":"Use|"',
      '"streamSettings":{"sockopt":{"hap|"}}',
      '"streamSettings":{"sockopt":{"domainStrategy":"Use|"}}',
      '"streamSettings":{"sockopt":{"happyEyeballs":{"in|"}}}',
    ]) {
      expect(labels(outbound(body), JsonEditorKind.advancedRouting), isEmpty);
    }
    expect(
      labels(
        outbound('"streamSettings":{"sockopt":{"dia|"}}'),
        JsonEditorKind.advancedRouting,
      ),
      ['dialerProxy'],
    );
    expect(
      labels(
        outbound(
          '"protocol":"freedom","settings":{"targetStrategy":"ForceIPv6v|"}}',
        ),
        JsonEditorKind.advancedRouting,
      ),
      ['ForceIPv6v4'],
    );
  });

  test(
    'MASQUE and XDrive suggestions preserve advanced template boundaries',
    () {
      expect(labels('{"protocol":"ma|"}', JsonEditorKind.outbound), ['masque']);
      expect(labels('{"inbounds":[{"protocol":"ma|"}]}', JsonEditorKind.raw), [
        'masque',
      ]);
      expect(labels('{"protocol":"xd|"}', JsonEditorKind.outbound), isEmpty);
      expect(
        labels(
          '{"protocol":"masque","settings":{"remote|"}}',
          JsonEditorKind.outbound,
        ),
        ['remoteDNS'],
      );
      expect(
        labels(
          '{"inbounds":[{"protocol":"masque","settings":{"users":[{"pa|"}]}}]}',
          JsonEditorKind.raw,
        ),
        ['pass'],
      );
      for (final kind in [JsonEditorKind.outbound, JsonEditorKind.raw]) {
        String source(String stream) => kind == JsonEditorKind.outbound
            ? '{"streamSettings":{$stream}}'
            : '{"outbounds":[{"streamSettings":{$stream}}]}';
        expect(labels(source('"network":"ma|"'), kind), ['masque']);
        expect(labels(source('"network":"xd|"'), kind), ['xdrive']);
        expect(labels(source('"masqueSettings":{"pa|"}'), kind), [
          'path',
          'pass',
        ]);
        expect(labels(source('"xdriveSettings":{"se|"}'), kind), [
          'service',
          'secrets',
          'segmentBytes',
          'sessionTtlSeconds',
        ]);
        expect(labels(source('"xdriveSettings":{"service":"G|"}'), kind), [
          'google-drive',
        ]);
        expect(
          labels(source('"xdriveSettings":{"secrets":["|"]}'), kind),
          isEmpty,
        );
      }
      for (final body in [
        '"protocol":"ma|"',
        '"streamSettings":{"ma|"}',
        '"streamSettings":{"xdriveSettings":{"se|"}}',
        '"streamSettings":{"network":"ma|"}',
        '"streamSettings":{"network":"xd|"}',
      ]) {
        expect(
          labels('{"outbounds":[{}, {$body}]}', JsonEditorKind.advancedRouting),
          isEmpty,
        );
      }
    },
  );

  test('S3 and DB completions stay within XDrive and leave values user-owned', () {
    for (final (kind, wrapper) in [
      (JsonEditorKind.outbound, '{"streamSettings":{BODY}}'),
      (JsonEditorKind.outbound, '{"outbounds":[{"streamSettings":{BODY}}]}'),
      (JsonEditorKind.raw, '{"inbounds":[{"streamSettings":{BODY}}]}'),
      (JsonEditorKind.raw, '{"outbounds":[{"streamSettings":{BODY}}]}'),
    ]) {
      String source(String body) =>
          wrapper.replaceFirst('BODY', '"xdriveSettings":{$body}');
      expect(labels(source('"en|"'), kind), ['endpoint']);
      expect(labels(source('"service":"s|"'), kind), ['s3']);
      expect(labels(source('"service":"d|"'), kind), ['db']);
      expect(labels(source('"s|"'), kind), contains('s3'));
      expect(labels(source('"d|"'), kind), ['db']);
      expect(labels(source('"s3":{"|"}'), kind), ['region', 'prefix']);
      expect(
        labels(source('"s3":{"region":"us-east-1","re|"}'), kind),
        isEmpty,
      );
      expect(labels(source('"db":{"|"}'), kind), [
        'prefix',
        'autoCreateTable',
        'deleteBatchSize',
        'prefetchCount',
        'prefetchBytes',
        'disablePrefetch',
        'maxOpenConns',
        'maxIdleConns',
      ]);
      for (final body in [
        '"endpoint":"https://|"',
        '"s3":{"region":"us-|"}',
        '"s3":{"prefix":"xd|"}',
        '"db":{"autoCreateTable":"t|"}',
        '"db":{"disablePrefetch":"f|"}',
        '"secrets":["|"]',
      ]) {
        expect(labels(source(body), kind), isEmpty);
      }
    }
    for (final kind in [
      JsonEditorKind.customRouting,
      JsonEditorKind.advancedRouting,
    ]) {
      expect(
        labels(
          '{"outbounds":[{}, {"streamSettings":{"xdriveSettings":{"service":"s|"}}}]}',
          kind,
        ),
        isEmpty,
      );
      expect(
        labels(
          '{"outbounds":[{}, {"streamSettings":{"xdriveSettings":{"s3":{"re|"}}}}]}',
          kind,
        ),
        isEmpty,
      );
      expect(
        labels(
          '{"outbounds":[{}, {"streamSettings":{"xdriveSettings":{"db":{"pr|"}}}}]}',
          kind,
        ),
        isEmpty,
      );
    }
    for (final marked in [
      '{"future":{"xdriveSettings":{"s3":{"re|"}}}}',
      '{"streamSettings":{"future":{"xdriveSettings":{"db":{"pr|"}}}}}',
      '{"streamSettings":{"masqueSettings":{"s3":{"re|"}}}}',
    ]) {
      expect(labels(marked, JsonEditorKind.outbound), isEmpty);
    }
    const marked =
        '{"protocol":"vless","settings":{"future":{"keep":true}},"streamSettings":{"xdriveSettings":{"service":"s|","endpoint":"https://store.example:8443/fixture","secrets":["fixture-key","fixture-secret"],"s3":{"region":"us-east-1","prefix":"xdrive"},"future":{"keep":[1,2]}}}}';
    final completion = completions(marked, JsonEditorKind.outbound).single;
    final text = marked.replaceFirst('|', '');
    final before = jsonDecode(text) as Map<String, dynamic>;
    final after = jsonDecode(
      text.replaceRange(
        completion.start,
        completion.end,
        completion.insertText,
      ),
    ) as Map<String, dynamic>;
    before['streamSettings']['xdriveSettings']['service'] = 's3';
    expect(after, before);
  });

  test('XMUX and XDrive timing hints follow their transport owner', () {
    for (final (kind, template) in [
      (JsonEditorKind.outbound, '{"streamSettings":{BODY}}'),
      (JsonEditorKind.outbound, '{"outbounds":[{"streamSettings":{BODY}}]}'),
      (JsonEditorKind.raw, '{"outbounds":[{"streamSettings":{BODY}}]}'),
      (JsonEditorKind.raw, '{"inbounds":[{"streamSettings":{BODY}}]}'),
    ]) {
      for (final transport in [
        'masqueSettings',
        'xdriveSettings',
        'xhttpSettings',
        'splithttpSettings',
      ]) {
        String source(String body) =>
            template.replaceFirst('BODY', '"$transport":{$body}');
        expect(labels(source('"xm|"'), kind), ['xmux']);
        expect(labels(source('"xmux":{"max|"}'), kind), [
          'maxConcurrency',
          'maxConnections',
        ]);
        expect(labels(source('"xmux":{"h|"}'), kind), [
          'hMaxRequestTimes',
          'hMaxReusableSecs',
          'hKeepAlivePeriod',
        ]);
        expect(labels(source('"xmux":{"cM|"}'), kind), ['cMaxReuseTimes']);
        expect(labels(source('"xmux":{"maxConnections":"|"}'), kind), isEmpty);
      }
      for (final field in [
        'maxPollIntervalMs',
        'sessionTtlSeconds',
        'eagerWindowMs',
        'holeTimeoutMs',
      ]) {
        final body = '"xdriveSettings":{"${field.substring(0, 4)}|"}';
        expect(labels(template.replaceFirst('BODY', body), kind), [field]);
      }
    }
    for (final kind in [
      JsonEditorKind.customRouting,
      JsonEditorKind.advancedRouting,
    ]) {
      expect(
        labels(
          '{"outbounds":[{"streamSettings":{"xdriveSettings":{"xmux":{"max|"}}}}]}',
          kind,
        ),
        isEmpty,
      );
    }
    for (final marked in [
      '{"future":{"xdriveSettings":{"ser|"}}}',
      '{"future":{"xdriveSettings":{"service":"goo|"}}}',
      '{"future":{"masqueSettings":{"xmux":{"max|"}}}}',
      '{"streamSettings":{"wsSettings":{"xmux":{"max|"}}}}',
    ]) {
      expect(labels(marked, JsonEditorKind.outbound), isEmpty);
    }
  });

  test('XHTTP methods and server parameters follow their transport owner', () {
    for (final (kind, wrapper) in [
      (JsonEditorKind.outbound, '{"streamSettings":{BODY}}'),
      (JsonEditorKind.outbound, '{"outbounds":[{"streamSettings":{BODY}}]}'),
      (JsonEditorKind.raw, '{"outbounds":[{"streamSettings":{BODY}}]}'),
      (JsonEditorKind.raw, '{"inbounds":[{"streamSettings":{BODY}}]}'),
    ]) {
      for (final transport in ['xhttpSettings', 'splithttpSettings']) {
        for (final extra in [false, true]) {
          String source(String body) => wrapper.replaceFirst(
            'BODY',
            '"$transport":{${extra ? '"extra":{$body}' : body}}',
          );
          expect(labels(source('"uplink|"'), kind), [
            'uplinkHTTPMethod',
            'uplinkDataPlacement',
            'uplinkDataKey',
            'uplinkChunkSize',
          ]);
          expect(labels(source('"uplinkHTTPMethod":"|"'), kind), [
            'POST',
            'PUT',
            'OPTIONS',
            'GET',
          ]);
          expect(labels(source('"uplinkHTTPMethod":"O|"'), kind), ['OPTIONS']);
          expect(
            labels(source('"uplinkHTTPMethod":"PUT","uplinkH|"'), kind),
            isEmpty,
          );
          expect(labels(source('"h2|"'), kind), ['h2Params']);
          expect(labels(source('"h2Params":{"Max|"}'), kind), isEmpty);
          expect(labels(source('"h2Params":{},"h2|"'), kind), isEmpty);
        }
      }
    }
    for (final kind in [
      JsonEditorKind.customRouting,
      JsonEditorKind.advancedRouting,
    ]) {
      expect(
        labels(
          '{"inbounds":[{"streamSettings":{"xhttpSettings":{"uplink|"}}}]}',
          kind,
        ),
        isEmpty,
      );
      expect(
        labels(
          '{"outbounds":[{"streamSettings":{"xhttpSettings":{"extra":{"uplinkHTTPMethod":"|"}}}}]}',
          kind,
        ),
        isEmpty,
      );
    }
    for (final marked in [
      '{"future":{"xhttpSettings":{"uplink|"}}}',
      '{"future":{"streamSettings":{"xhttpSettings":{"uplink|"}}}}',
      '{"streamSettings":{"wsSettings":{"uplinkHTTPMethod":"|"}}}',
      '{"streamSettings":{"xhttpSettings":{"future":{"uplinkHTTPMethod":"|"}}}}',
      '{"streamSettings":{"xhttpSettings":{"extra":{"extra":{"uplinkHTTPMethod":"|"}}}}}',
    ]) {
      expect(labels(marked, JsonEditorKind.outbound), isEmpty);
    }
  });

  test('accepting an XHTTP method leaves surrounding JSON intact', () {
    const marked =
        '{"streamSettings":{"xhttpSettings":{"path":"/test","extra":{"uplinkHTTPMethod":"O|","future":123}}}}';
    final completion = completions(marked, JsonEditorKind.outbound).single;
    final text = marked.replaceFirst('|', '');
    final before = jsonDecode(text);
    final after = jsonDecode(
      text.replaceRange(
        completion.start,
        completion.end,
        completion.insertText,
      ),
    );
    before['streamSettings']['xhttpSettings']['extra']['uplinkHTTPMethod'] =
        'OPTIONS';
    expect(after, before);
  });

  test('XDrive template keys and enums follow their exact storage owner', () {
    for (final (kind, wrapper) in [
      (JsonEditorKind.outbound, '{"streamSettings":{BODY}}'),
      (JsonEditorKind.outbound, '{"outbounds":[{"streamSettings":{BODY}}]}'),
      (JsonEditorKind.raw, '{"outbounds":[{"streamSettings":{BODY}}]}'),
      (JsonEditorKind.raw, '{"inbounds":[{"streamSettings":{BODY}}]}'),
    ]) {
      String source(String body) =>
          wrapper.replaceFirst('BODY', '"xdriveSettings":{"template":{$body}}');
      expect(labels(source('"|"'), kind), [
        'flatten',
        'concurrency',
        'auth',
        'put',
        'get',
        'delete',
        'list',
        'retry',
      ]);
      expect(labels(source('"auth":{"|"}'), kind), [
        'type',
        'header',
        'username',
        'password',
        'tokenUrl',
        'form',
        'tokenPath',
        'expiryPath',
      ]);
      expect(labels(source('"auth":{"type":"|"}'), kind), [
        'none',
        'static',
        'oauth2',
        'basic',
      ]);
      expect(labels(source('"retry":{"|"}'), kind), ['status', 'rateReason']);
      for (final operation in ['put', 'get', 'delete', 'list']) {
        expect(labels(source('"$operation":{"|"}'), kind), [
          'method',
          'url',
          'headers',
          'body',
          'namesRegex',
          'nextPagePath',
          'hrefPath',
          'hrefMethod',
        ]);
        for (final field in ['method', 'hrefMethod']) {
          expect(labels(source('"$operation":{"$field":"P|"}'), kind), [
            'POST',
            'PUT',
            'PATCH',
          ]);
        }
      }
      expect(labels(source('"get":{"hrefPath":"reply.url","href|"}'), kind), [
        'hrefMethod',
      ]);
    }
  });

  test(
    'template hints avoid lookalike owners and leave free text unconstrained',
    () {
      String source(String body) =>
          '{"streamSettings":{"xdriveSettings":{"template":{$body}}}}';
      for (final body in [
        '"href|"',
        '"auth":{"href|"}',
        '"retry":{"href|"}',
        '"future":{"href|"}',
        '"future":{"get":{"href|"}}',
        '"get":{"headers":{"href|"}}',
        '"auth":{"header":{"ty|"}}',
        '"auth":{"form":{"ty|"}}',
        '"auth":{"username":"|"}',
        '"auth":{"password":"|"}',
        '"auth":{"tokenPath":"|"}',
        '"get":{"url":"|"}',
        '"get":{"body":"|"}',
        '"list":{"namesRegex":"|"}',
        '"get":{"hrefPath":"|"}',
        '"get":{"headers":{"method":"P|"}}',
        '"auth":{"form":{"type":"o|"}}',
        '"get":{"method":"CUSTOM|"}',
      ]) {
        expect(labels(source(body), JsonEditorKind.outbound), isEmpty);
      }
      for (final kind in [
        JsonEditorKind.customRouting,
        JsonEditorKind.advancedRouting,
      ]) {
        for (final body in [
          '"con|"',
          '"auth":{"type":"o|"}',
          '"get":{"href|"}',
          '"get":{"method":"G|"}',
        ]) {
          expect(labels('{"outbounds":[${source(body)}]}', kind), isEmpty);
        }
      }
      for (final marked in [
        '{"template":{"auth":{"type":"o|"}}}',
        '{"future":{"streamSettings":{"xdriveSettings":{"template":{"get":{"href|"}}}}}}',
        '{"streamSettings":{"future":{"xdriveSettings":{"template":{"get":{"href|"}}}}}}',
        '{"streamSettings":{"masqueSettings":{"template":{"get":{"method":"G|"}}}}}',
      ]) {
        expect(labels(marked, JsonEditorKind.raw), isEmpty);
        expect(labels(marked, JsonEditorKind.outbound), isEmpty);
      }
    },
  );

  test('template completion replaces only the selected key string', () {
    const marked =
        '{"streamSettings":{"xdriveSettings":{"template":{"get":{"hrefP|":"result.url","method":"CUSTOM","url":"https://example.test/{name}","headers":{"Authorization":"{secret0}"},"future":{"keep":true}},"auth":{"type":"static","header":{"X-Token":"{secret0}"}}}}}}';
    final completion = completions(marked, JsonEditorKind.outbound).single;
    final edited = marked
        .replaceFirst('|', '')
        .replaceRange(completion.start, completion.end, completion.insertText);
    expect(edited, marked.replaceFirst('hrefP|', 'hrefPath'));
    expect(JsonDocument(edited).syntaxError, isNull);
  });

  test('XDrive service completion preserves surrounding user JSON', () {
    const marked =
        '{"streamSettings":{"xdriveSettings":{"service":"goo|","secrets":["user-value"],"future":{"a":1}}}}';
    final completion = completions(marked, JsonEditorKind.outbound).single;
    final source = marked.replaceFirst('|', '');
    final edited = source.replaceRange(
      completion.start,
      completion.end,
      completion.insertText,
    );
    expect(edited, marked.replaceFirst('goo|', 'google-drive'));
    expect(JsonDocument(edited).syntaxError, isNull);
    expect(jsonDecode(edited)['streamSettings']['xdriveSettings']['future'], {
      'a': 1,
    });
    expect(
      labels(
        '{"streamSettings":{"xdriveSettings":{"xmux":{"maxConnections":1,"max|"}}}}',
        JsonEditorKind.outbound,
      ),
      ['maxConcurrency'],
    );
  });

  test('TCP Fragment hints follow native mask paths in each JSON editor', () {
    for (final (kind, wrapper) in [
      (JsonEditorKind.outbound, '{"streamSettings":{BODY}}'),
      (JsonEditorKind.outbound, '{"outbounds":[{"streamSettings":{BODY}}]}'),
      (JsonEditorKind.raw, '{"inbounds":[{"streamSettings":{BODY}}]}'),
      (JsonEditorKind.raw, '{"outbounds":[{"streamSettings":{BODY}}]}'),
      (
        JsonEditorKind.advancedRouting,
        '{"outbounds":[{},{"protocol":"freedom","streamSettings":{BODY}}]}',
      ),
    ]) {
      String source(String body) =>
          wrapper.replaceFirst('BODY', '"finalmask":{"tcp":[{$body}]}');
      expect(labels(source('"type":"fr|"'), kind), ['fragment']);
      expect(labels(source('"type":"fragment","se|"'), kind), ['settings']);
      expect(labels(source('"type":"fragment","settings":{"len|"}'), kind), [
        'length',
        'lengths',
      ]);
      expect(labels(source('"type":"fragment","settings":{"del|"}'), kind), [
        'delay',
        'delays',
      ]);
      expect(labels(source('"type":"fragment","settings":{"max|"}'), kind), [
        'maxSplit',
      ]);
      expect(
        labels(source('"type":"fragment","settings":{"packets":"tl|"}'), kind),
        ['tlshello'],
      );
      expect(
        labels(source('"type":"fragment","settings":{"in|"}'), kind),
        isEmpty,
      );
      expect(
        labels(
          source('"type":"fragment","settings":{"length":100,"len|"}'),
          kind,
        ),
        ['lengths'],
      );
      expect(
        labels(source('"type":"future","settings":{"len|"}'), kind),
        isEmpty,
      );
    }
  });

  test('advanced FinalMask hints stay on Freedom helpers', () {
    String source(String body, {String protocol = 'freedom'}) =>
        '{"outbounds":[{},{"protocol":"$protocol","streamSettings":{$body}}]}';
    expect(labels(source('"fi|"'), JsonEditorKind.advancedRouting), [
      'finalmask',
    ]);
    expect(
      labels(
        source(
          '"finalmask":{"udp":[{"type":"noise","settings":{"noise":[{"type":"e|"}]}}]}',
        ),
        JsonEditorKind.advancedRouting,
      ),
      ['exp'],
    );
    for (final body in [
      '"finalmask":{"future":{"wsSettings":{"pa|"}}}',
      '"finalmask":{"future":{"grpcSettings":{"ser|"}}}',
      '"finalmask":{"future":{"mux":{"ena|"}}}',
    ]) {
      expect(labels(source(body), JsonEditorKind.advancedRouting), isEmpty);
    }
    for (final kind in [
      JsonEditorKind.customRouting,
      JsonEditorKind.advancedRouting,
    ]) {
      for (final protocol in ['dns', 'blackhole']) {
        expect(labels(source('"fi|"', protocol: protocol), kind), isEmpty);
        expect(
          labels(
            source('"finalmask":{"tcp":[{"type":"fr|"}]}', protocol: protocol),
            kind,
          ),
          isEmpty,
        );
      }
    }
    for (final marked in [
      '{"future":{"streamSettings":{"finalmask":{"tcp":[{"type":"fr|"}]}}}}',
      '{"streamSettings":{"future":{"finalmask":{"tcp":[{"type":"fr|"}]}}}}',
      '{"streamSettings":{"finalmask":{"udp":[{"type":"fragment","settings":{"len|"}}]}}}',
    ]) {
      expect(labels(marked, JsonEditorKind.outbound), isEmpty);
    }
  });

  test(
    'keepalive hints cover both native values without extending templates',
    () {
      for (final (kind, wrapper) in [
        (JsonEditorKind.outbound, '{"streamSettings":{"sockopt":{BODY}}}'),
        (
          JsonEditorKind.raw,
          '{"outbounds":[{"streamSettings":{"sockopt":{BODY}}}]}',
        ),
        (
          JsonEditorKind.raw,
          '{"inbounds":[{"streamSettings":{"sockopt":{BODY}}}]}',
        ),
      ]) {
        expect(labels(wrapper.replaceFirst('BODY', '"tcpKeepAlive|"'), kind), [
          'tcpKeepAliveIdle',
          'tcpKeepAliveInterval',
        ]);
        expect(
          labels(
            wrapper.replaceFirst(
              'BODY',
              '"tcpKeepAliveIdle":90,"tcpKeepAlive|"',
            ),
            kind,
          ),
          ['tcpKeepAliveInterval'],
        );
      }
      expect(
        labels(
          '{"outbounds":[{},{"protocol":"freedom","streamSettings":{"sockopt":{"tcpKeepAlive|"}}}]}',
          JsonEditorKind.advancedRouting,
        ),
        isEmpty,
      );
    },
  );

  test('MPTCP is a socket key without boolean string value suggestions', () {
    for (final (kind, wrapper) in [
      (JsonEditorKind.outbound, '{"streamSettings":{"sockopt":{BODY}}}'),
      (
        JsonEditorKind.outbound,
        '{"outbounds":[{"streamSettings":{"sockopt":{BODY}}}]}',
      ),
      (
        JsonEditorKind.raw,
        '{"outbounds":[{"streamSettings":{"sockopt":{BODY}}}]}',
      ),
      (
        JsonEditorKind.raw,
        '{"inbounds":[{"streamSettings":{"sockopt":{BODY}}}]}',
      ),
      (
        JsonEditorKind.raw,
        '{"outbounds":[{"streamSettings":{"tlsSettings":{"echSockopt":{BODY}}}}]}',
      ),
    ]) {
      expect(labels(wrapper.replaceFirst('BODY', '"tcpMp|"'), kind), [
        'tcpMptcp',
      ]);
      expect(
        labels(wrapper.replaceFirst('BODY', '"tcpMptcp":true,"tcpMp|"'), kind),
        isEmpty,
      );
      expect(
        labels(wrapper.replaceFirst('BODY', '"tcpMptcp":"|"'), kind),
        isEmpty,
      );
    }
    for (final kind in [
      JsonEditorKind.customRouting,
      JsonEditorKind.advancedRouting,
    ]) {
      expect(
        labels(
          '{"outbounds":[{},{"protocol":"freedom","streamSettings":{"sockopt":{"tcpMp|"}}}]}',
          kind,
        ),
        isEmpty,
      );
    }
    for (final marked in [
      '{"future":{"sockopt":{"tcpMp|"}}}',
      '{"future":{"streamSettings":{"sockopt":{"tcpMp|"}}}}',
    ]) {
      expect(labels(marked, JsonEditorKind.raw), isEmpty);
    }
    const marked =
        '{"streamSettings":{"sockopt":{"tcpMp|":false,"interface":"eth0"}}}';
    final completion = completions(marked, JsonEditorKind.outbound).single;
    final text = marked.replaceFirst('|', '');
    final inserted = jsonDecode(
      text.replaceRange(
        completion.start,
        completion.end,
        completion.insertText,
      ),
    );
    expect(inserted['streamSettings']['sockopt'], {
      'tcpMptcp': false,
      'interface': 'eth0',
    });
  });

  test(
    'Freedom firewall rules get owned fields and native action candidates',
    () {
      for (final (kind, wrapper) in [
        (JsonEditorKind.outbound, '{"protocol":"freedom","settings":{BODY}}'),
        (
          JsonEditorKind.outbound,
          '{"outbounds":[{"protocol":"freedom","settings":{BODY}}]}',
        ),
        (
          JsonEditorKind.raw,
          '{"outbounds":[{"protocol":"freedom","settings":{BODY}}]}',
        ),
        (
          JsonEditorKind.advancedRouting,
          '{"outbounds":[{},{"protocol":"freedom","settings":{BODY}}]}',
        ),
      ]) {
        String source(String body) => wrapper.replaceFirst('BODY', body);
        expect(labels(source('"fi|"'), kind), ['firewall']);
        for (final listKey in ['firewall', 'finalRules']) {
          expect(labels(source('"$listKey":[{"|"}]'), kind), [
            'action',
            'network',
            'port',
            'ip',
            'delay',
            'logLevel',
            'reply',
          ]);
          expect(labels(source('"$listKey":[{"action":"|"}]'), kind), [
            'allow',
            'block',
          ]);
          expect(labels(source('"$listKey":[{"network":"|"}]'), kind), [
            'tcp',
            'udp',
            'tcp,udp',
          ]);
          expect(labels(source('"$listKey":[{"reply":{"|"}}]'), kind), [
            'type',
            'customResponseData',
          ]);
          expect(labels(source('"$listKey":[{"reply":{"type":"|"}}]'), kind), [
            'none',
            'http',
            'custom',
          ]);
          expect(
            labels(source('"$listKey":[{"blockDelay":"|"}]'), kind),
            isEmpty,
          );
          final suggestions = completions(
            source('"$listKey":[{"ip":["private|"]}]'),
            kind,
            domains: ['geosite:PRIVATE'],
            ips: ['geoip:PRIVATE', 'ext:fixture.dat:PRIVATE'],
          );
          expect(
            suggestions.map((s) => s.label),
            unorderedEquals(['geoip:PRIVATE', 'ext:fixture.dat:PRIVATE']),
          );
        }
        expect(labels(source('"frag|"'), kind), ['fragment']);
        expect(labels(source('"noi|"'), kind), ['noises']);
      }
      for (final marked in [
        '{"protocol":"dns","settings":{"firewall":[{"action":"|"}]}}',
        '{"future":{"protocol":"freedom","settings":{"firewall":[{"action":"|"}]}}}',
        '{"inbounds":[{"protocol":"freedom","settings":{"firewall":[{"action":"|"}]}}]}',
      ]) {
        expect(labels(marked, JsonEditorKind.raw), isEmpty);
      }
      expect(
        labels(
          '{"outbounds":[{},{"protocol":"freedom","settings":{"fi|"}}]}',
          JsonEditorKind.customRouting,
        ),
        isEmpty,
      );
      expect(
        completions(
          '{"protocol":"socks","settings":{"firewall":[{"ip":["private|"]}]}}',
          JsonEditorKind.outbound,
          ips: ['geoip:PRIVATE'],
        ),
        isEmpty,
      );
    },
  );

  test('Freedom firewall rules offer delay, logLevel and reply for blocks', () {
    String source(String rules) =>
        '{"outbounds":[{"protocol":"freedom","settings":{"firewall":[$rules]}}]}';

    expect(
      labels(source('{"d|":"100-200","action":"block"}'), JsonEditorKind.raw),
      ['delay'],
    );
    expect(
      labels(source('{"l|":"info","action":"BLOCK"}'), JsonEditorKind.raw),
      ['logLevel'],
    );
    expect(
      labels(source('{"logLevel":"|","action":"block"}'), JsonEditorKind.raw),
      ['debug', 'info', 'warning', 'error', 'none'],
    );
    expect(
      labels(
        source('{"action":"ALLOW","|"},{"action":"block"}'),
        JsonEditorKind.raw,
      ),
      ['network', 'port', 'ip'],
    );
    expect(
      labels(source('{"logLevel":"|","action":"allow"}'), JsonEditorKind.raw),
      isEmpty,
    );
    expect(
      labels(
        source('{"reply":{"type":"|"},"action":"allow"}'),
        JsonEditorKind.raw,
      ),
      isEmpty,
    );
  });

  test('Freedom final rules preserve the legacy blockDelay field', () {
    String source(String body) =>
        '{"protocol":"freedom","settings":{"finalRules":[{$body}]}}';

    const kind = JsonEditorKind.outbound;
    expect(labels(source('"action":"block","blockD|"'), kind), isEmpty);
    expect(labels(source('"action":"block","blockDelay":"50-100","|"'), kind), [
      'network',
      'port',
      'ip',
      'logLevel',
      'reply',
    ]);
    final marked = source('"action":"block","blockDelay":"50-100","l|":"info"');
    final completion = completions(marked, kind).single;
    final text = marked.replaceFirst('|', '');
    final inserted = jsonDecode(
      text.replaceRange(
        completion.start,
        completion.end,
        completion.insertText,
      ),
    );
    expect(inserted['settings']['finalRules'], [
      {'action': 'block', 'blockDelay': '50-100', 'logLevel': 'info'},
    ]);
  });

  test('direct aliases Freedom settings and firewall rules in node and Raw editors', () {
    String source(String body) => '{"protocol":"direct","settings":{$body}}';

    expect(labels(source('"fi|"'), JsonEditorKind.outbound), ['firewall']);
    expect(labels(source('"dom|"'), JsonEditorKind.outbound), [
      'domainStrategy',
    ]);
    expect(
      labels(source('"domainStrategy":"ForceIPv|"'), JsonEditorKind.outbound),
      ['ForceIPv4', 'ForceIPv6', 'ForceIPv4v6', 'ForceIPv6v4'],
    );
    expect(
      labels(
        '{"outbounds":[{},${source('"targetStrategy":"UseIPv|"')}]}',
        JsonEditorKind.raw,
      ),
      ['UseIPv4', 'UseIPv6', 'UseIPv4v6', 'UseIPv6v4'],
    );
    final outbound = source('"firewall":[{"action":"block","logLevel":"wa|"}]');
    expect(labels(outbound, JsonEditorKind.outbound), ['warning']);
    final config = '{"outbounds":[{},$outbound]}';
    expect(labels(config, JsonEditorKind.raw), ['warning']);
    expect(labels(config, JsonEditorKind.advancedRouting), isEmpty);
    expect(
      labels(
        '{"outbounds":[{},${source('"domainStrategy":"|"')}]}',
        JsonEditorKind.advancedRouting,
      ),
      isEmpty,
    );
    expect(labels(config, JsonEditorKind.customRouting), isEmpty);
    expect(labels('{"inbounds":[$outbound]}', JsonEditorKind.raw), isEmpty);
    expect(labels('{"future":$outbound}', JsonEditorKind.raw), isEmpty);
  });

  test('XDNS completes names and addrs in UDP masks without old fields', () {
    String source(String settings) =>
        '{"outbounds":[{"streamSettings":{"finalmask":{"udp":[{"type":"XDNS","settings":{$settings}}]}}}]}';
    expect(labels(source('"ex|"'), JsonEditorKind.raw), ['extraPoll']);
    expect(labels(source('"domains":[{"na|"}]'), JsonEditorKind.raw), [
      'names',
    ]);
    expect(labels(source('"domains":[{"len|"}]'), JsonEditorKind.raw), [
      'lenLimit',
    ]);
    expect(labels(source('"resolvers":[{"ad|"}]'), JsonEditorKind.raw), [
      'addrs',
    ]);
    expect(
      labels(source('"resolvers":[{"ty|"}]'), JsonEditorKind.raw),
      isEmpty,
    );
    expect(
      labels(source('"resolvers":[{"type":"u|"}]'), JsonEditorKind.raw),
      isEmpty,
    );
    expect(
      labels(
        source('"resolvers":[{"type":"tcp","settings":{"ad|"}}]'),
        JsonEditorKind.raw,
      ),
      isEmpty,
    );
    expect(
      labels('{"future":{"domains":[{"na|"}]}}', JsonEditorKind.raw),
      isEmpty,
    );
    expect(labels(source('"ex|"'), JsonEditorKind.advancedRouting), isEmpty);
  });

  test('noise expressions and UDPHop fields follow their UDP mask owner', () {
    String source(String type, String settings, {String network = 'udp'}) =>
        '{"streamSettings":{"finalmask":{"$network":[{"type":"$type","settings":{$settings}}]}}}';
    expect(
      labels(source('noise', '"noise":[{"ty|"}]'), JsonEditorKind.outbound),
      ['type'],
    );
    expect(
      labels(
        source('noise', '"noise":[{"type":"e|"}]'),
        JsonEditorKind.outbound,
      ),
      ['exp'],
    );
    expect(
      labels(
        source('noise', '"noise":[{"packet":"<|"}]'),
        JsonEditorKind.outbound,
      ),
      isEmpty,
    );
    expect(
      labels(
        source('xdns', '"noise":[{"type":"e|"}]'),
        JsonEditorKind.outbound,
      ),
      isEmpty,
    );
    expect(
      labels(
        source('noise', '"noise":[{"type":"e|"}]', network: 'tcp'),
        JsonEditorKind.outbound,
      ),
      isEmpty,
    );
    expect(labels(source('UDPHOP', '"re|"'), JsonEditorKind.outbound), [
      'remoteIPs',
      'remotePorts',
    ]);
    expect(labels(source('UDPHOP', '"so|"'), JsonEditorKind.outbound), isEmpty);
    expect(
      labels(source('UDPHOP', '"sockopt":{"in|"}'), JsonEditorKind.outbound),
      isEmpty,
    );
  });

  test('XDNS resolves nested TLS ECH and QUIC completion contexts', () {
    for (final (kind, wrapper) in [
      (JsonEditorKind.outbound, '{"streamSettings":{BODY}}'),
      (JsonEditorKind.outbound, '{"outbounds":[{"streamSettings":{BODY}}]}'),
      (JsonEditorKind.raw, '{"inbounds":[{"streamSettings":{BODY}}]}'),
      (JsonEditorKind.raw, '{"outbounds":[{"streamSettings":{BODY}}]}'),
    ]) {
      String resolver(
        String body, {
        String type = 'XDNS',
        String net = 'udp',
      }) => wrapper.replaceFirst(
        'BODY',
        '"finalmask":{"$net":[{"type":"$type","settings":{"resolvers":[{$body}]}}]}',
      );
      expect(labels(resolver('"|"'), kind), [
        'addrs',
        'worker',
        'tlsConfig',
        'quicConfig',
      ]);
      expect(labels(resolver('"tlsConfig":{"ech|"}'), kind), [
        'echConfigList',
        'echSockopt',
      ]);
      expect(labels(resolver('"tlsConfig":{"alpn":["h|"]}'), kind), [
        'h2',
        'http/1.1',
        'h3',
      ]);
      expect(labels(resolver('"tlsConfig":{"echSockopt":{"hap|"}}'), kind), [
        'happyEyeballs',
      ]);
      expect(
        labels(
          resolver('"tlsConfig":{"echSockopt":{"domainStrategy":"ForceI|"}}'),
          kind,
        ),
        containsAll(['ForceIP', 'ForceIPv4', 'ForceIPv6']),
      );
      expect(
        labels(
          resolver('"tlsConfig":{"echSockopt":{"happyEyeballs":{"try|"}}}'),
          kind,
        ),
        ['tryDelayMs'],
      );
      expect(labels(resolver('"quicConfig":{"disable|"}'), kind), [
        'disablePathMTUDiscovery',
        'disableChromeParrot',
        'disableGSO',
        'disableStatelessReset',
      ]);
      expect(labels(resolver('"quicConfig":{"congestion":"b|"}'), kind), [
        'bbr',
        'brutal',
      ]);
      expect(labels(resolver('"quicConfig":{"bbrProfile":"a|"}'), kind), [
        'aggressive',
      ]);
      expect(labels(resolver('"quicConfig":{"maxIncoming|"}'), kind), [
        'maxIncomingStreams',
      ]);
      expect(
        labels(resolver('"tlsConfig":{"|"}', type: 'noise'), kind),
        isEmpty,
      );
      expect(labels(resolver('"wo|"', net: 'tcp'), kind), isEmpty);
    }
    for (final kind in [
      JsonEditorKind.customRouting,
      JsonEditorKind.advancedRouting,
    ]) {
      expect(
        labels(
          '{"outbounds":[{"streamSettings":{"finalmask":{"quicParams":{"con|"}}}}]}',
          kind,
        ),
        isEmpty,
      );
    }
    for (final marked in [
      '{"future":{"tlsConfig":{"ech|"}}}',
      '{"future":{"streamSettings":{"finalmask":{"quicParams":{"con|"}}}}}',
      '{"streamSettings":{"future":{"resolvers":[{"wo|"}]}}}',
      '{"streamSettings":{"tlsSettings":{"future":{"echSockopt":{"hap|"}}}}}',
      '{"future":{"realitySettings":{"mld|"}}}',
    ]) {
      expect(labels(marked, JsonEditorKind.outbound), isEmpty);
    }
  });

  test('stream TLS and QUIC reuse nested field and value suggestions', () {
    expect(
      labels(
        '{"streamSettings":{"tlsSettings":{"echSockopt":{"hap|"}}}}',
        JsonEditorKind.outbound,
      ),
      ['happyEyeballs'],
    );
    expect(
      labels(
        '{"streamSettings":{"realitySettings":{"mld|"}}}',
        JsonEditorKind.outbound,
      ),
      ['mldsa65Verify'],
    );
    expect(
      labels(
        '{"streamSettings":{"finalmask":{"quicParams":{"congestion":"r|"}}}}',
        JsonEditorKind.outbound,
      ),
      ['reno'],
    );
    expect(
      labels(
        '{"streamSettings":{"finalmask":{"quicParams":{"disableG|"}}}}',
        JsonEditorKind.outbound,
      ),
      ['disableGSO'],
    );
  });

  test('TLS and MASQUE WARP keys follow the stream owner and editor mode', () {
    for (final kind in [JsonEditorKind.outbound, JsonEditorKind.raw]) {
      String source(String stream) => kind == JsonEditorKind.outbound
          ? '{"streamSettings":{$stream}}'
          : '{"outbounds":[{"streamSettings":{$stream}}]}';
      expect(labels(source('"tlsSettings":{"use|"}'), kind), ['useSystemCA']);
      expect(labels(source('"tlsSettings":{"pin|"}'), kind), [
        'pinnedPeerCertSha256',
      ]);
      expect(labels(source('"tlsSettings":{"ver|"}'), kind), [
        'verifyPeerCertByName',
      ]);
      expect(labels(source('"tlsSettings":{"allow|"}'), kind), isEmpty);
      expect(labels(source('"masqueSettings":{"wa|"}'), kind), ['warp']);
      expect(labels(source('"masqueSettings":{"warp":{"|"}}'), kind), [
        'privateKey',
        'publicKey',
        'address',
      ]);
    }
    for (final body in [
      '"tlsSettings":{"use|"}',
      '"masqueSettings":{"wa|"}',
      '"masqueSettings":{"warp":{"pri|"}}',
      '"hysteriaSettings":{"ver|"}',
    ]) {
      expect(labels('{"future":{$body}}', JsonEditorKind.raw), isEmpty);
      expect(
        labels(
          '{"outbounds":[{}, {"streamSettings":{$body}}]}',
          JsonEditorKind.advancedRouting,
        ),
        isEmpty,
      );
    }
    const original =
        '{"streamSettings":{"tlsSettings":{"allowInsecure":true}}}';
    expect(JsonDocument(original).syntaxError, isNull);
  });

  test('Hysteria protocol transport and settings complete in node and Raw', () {
    for (final kind in [JsonEditorKind.outbound, JsonEditorKind.raw]) {
      String source(String body) => kind == JsonEditorKind.outbound
          ? '{$body}'
          : '{"outbounds":[{$body}]}';
      expect(labels(source('"protocol":"hy|"'), kind), ['hysteria']);
      expect(labels(source('"streamSettings":{"network":"hy|"}'), kind), [
        'hysteria',
      ]);
      expect(labels(source('"streamSettings":{"hy|"}'), kind), [
        'hysteriaSettings',
      ]);
      expect(labels(source('"protocol":"hysteria","settings":{"|"}'), kind), [
        'version',
        'address',
        'port',
      ]);
      expect(
        labels(source('"streamSettings":{"hysteriaSettings":{"|"}}'), kind),
        ['version', 'auth', 'udpIdleTimeout', 'masquerade'],
      );
      expect(
        labels(
          source(
            '"streamSettings":{"hysteriaSettings":{"masquerade":{"type":"p|"}}}',
          ),
          kind,
        ),
        ['proxy'],
      );
    }
    expect(labels('{"inbounds":[{"protocol":"hy|"}]}', JsonEditorKind.raw), [
      'hysteria',
    ]);
    expect(
      labels(
        '{"inbounds":[{"protocol":"hysteria","settings":{"|"}}]}',
        JsonEditorKind.raw,
      ),
      ['version', 'users'],
    );
    expect(
      labels(
        '{"inbounds":[{"protocol":"hysteria","settings":{"users":[{"|"}]}}]}',
        JsonEditorKind.raw,
      ),
      ['auth', 'level', 'email'],
    );
    expect(
      labels(
        '{"outbounds":[{}, {"protocol":"hy|"}]}',
        JsonEditorKind.advancedRouting,
      ),
      isEmpty,
    );
  });

  test(
    'DNS cache and answer filters follow the normal and advanced contracts',
    () {
      for (final kind in [
        JsonEditorKind.customRouting,
        JsonEditorKind.advancedRouting,
        JsonEditorKind.raw,
      ]) {
        expect(labels('{"dns":{"serve|"}}', kind), [
          'servers',
          'serveStale',
          'serveExpiredTTL',
        ]);
        expect(labels('{"dns":{"enable|"}}', kind), ['enableParallelQuery']);
        expect(labels('{"dns":{"servers":[{"time|"}]}}', kind), ['timeoutMs']);
        expect(labels('{"dns":{"servers":[{"ex|"}]}}', kind), ['expectedIPs']);
        expect(labels('{"dns":{"servers":[{"un|"}]}}', kind), [
          'unexpectedIPs',
        ]);
        expect(labels('{"dns":{"servers":[{"serve|"}]}}', kind), [
          'serveStale',
          'serveExpiredTTL',
        ]);
        for (final field in ['expectedIPs', 'expectIPs', 'unexpectedIPs']) {
          expect(
            completions(
              '{"dns":{"servers":[{"$field":["cn|"]}]}}',
              kind,
              domains: ['geosite:CN'],
              ips: ['geoip:CN'],
            ).map((value) => value.label),
            ['geoip:CN'],
          );
        }
        expect(labels('{"dns":{"scr|"}}', kind), isEmpty);
        expect(labels('{"dns":{"servers":[{"id|"}]}}', kind), isEmpty);
      }
      for (final prefix in ['dom', 'fin', 'qu', 'skip', 'host']) {
        expect(
          labels(
            '{"dns":{"servers":[{"$prefix|"}]}}',
            JsonEditorKind.customRouting,
          ),
          isEmpty,
        );
      }
      expect(
        labels('{"dns":{"qu|"}}', JsonEditorKind.advancedRouting),
        isEmpty,
      );
      expect(
        labels('{"dns":{"servers":[{"qu|"}]}}', JsonEditorKind.advancedRouting),
        isEmpty,
      );
      expect(
        completions(
          '{"future":{"expectedIPs":["cn|"]}}',
          JsonEditorKind.raw,
          ips: ['geoip:CN'],
        ),
        isEmpty,
      );
    },
  );

  test('managed selectors and observation subjects remain generated by App', () {
    for (final kind in [
      JsonEditorKind.customRouting,
      JsonEditorKind.advancedRouting,
    ]) {
      expect(labels('{"ob|"}', kind), ['observatory']);
      expect(labels('{"routing":{"ba|"}}', kind), ['balancers']);
      expect(labels('{"routing":{"balancers":[{"tag":"p|"}]}}', kind), [
        'proxy',
      ]);
      expect(
        labels('{"routing":{"balancers":[{"tag":"proxy","str|"}]}}', kind),
        ['strategy'],
      );
      expect(
        labels(
          '{"routing":{"balancers":[{"tag":"proxy","strategy":{"type":"|"}}]}}',
          kind,
        ),
        ['roundRobin', 'leastPing'],
      );
      expect(labels('{"observatory":{"|"}}', kind), [
        'probeURL',
        'probeInterval',
        'enableConcurrency',
      ]);
      for (final prefix in ['sel', 'fall']) {
        expect(
          labels(
            '{"routing":{"balancers":[{"tag":"proxy","$prefix|"}]}}',
            kind,
          ),
          isEmpty,
        );
      }
      expect(
        labels(
          '{"routing":{"balancers":[{"tag":"proxy","strategy":{"se|"}}]}}',
          kind,
        ),
        isEmpty,
      );
      expect(labels('{"observatory":{"sub|"}}', kind), isEmpty);
      expect(
        labels(
          '{"routing":{"balancers":[{"tag":"other","strategy":{"type":"|"}}]}}',
          kind,
        ),
        isEmpty,
      );
    }
    expect(labels('{"in|"}', JsonEditorKind.customRouting), ['inbounds']);
    expect(labels('{"inbounds":[{"|"}]}', JsonEditorKind.customRouting), [
      'tag',
      'sniffing',
    ]);
    expect(
      labels('{"inbounds":[{"tag":"t|"}]}', JsonEditorKind.customRouting),
      ['tunIn'],
    );
    expect(
      labels('{"inbounds":[{"pro|"}]}', JsonEditorKind.customRouting),
      isEmpty,
    );
    expect(
      labels(
        '{"inbounds":[{"tag":"tunIn","sniffing":{"meta|"}}]}',
        JsonEditorKind.customRouting,
      ),
      ['metadataOnly'],
    );
    expect(
      labels(
        '{"outbounds":[{"streamSettings":{"tlsSettings":{"use|"}}}]}',
        JsonEditorKind.customRouting,
      ),
      isEmpty,
    );
    expect(
      labels(
        '{"routing":{"balancers":[{"strategy":{"type":"least|"}}]}}',
        JsonEditorKind.raw,
      ),
      ['leastPing', 'leastLoad'],
    );
    expect(labels('{"observatory":{"sub|"}}', JsonEditorKind.raw), [
      'subjectSelector',
    ]);
  });

  test('offers only token-end replacements, including unfinished strings', () {
    const source = '{"中文😀":true,\r\n"protocol":"vl|';
    final suggestion = completions(source, JsonEditorKind.outbound).single;
    final text = source.replaceFirst('|', '');
    expect(text.substring(suggestion.start, suggestion.end), 'vl');
    expect(suggestion.end, text.length);
    expect(suggestion.insertText, 'vless');
    expect(labels('{"protocol":"v|less"}', JsonEditorKind.outbound), isEmpty);
    expect(labels('{"pro|tocol":"vless"}', JsonEditorKind.outbound), isEmpty);
    expect(labels('{"protocol":"vl"|}', JsonEditorKind.outbound), isEmpty);
    expect(labels('{"protocol":"vl|\n}', JsonEditorKind.outbound), isEmpty);
    expect(labels(r'{"protocol":"v\|', JsonEditorKind.outbound), isEmpty);
    expect(labels(r'{"prot\u006fcol":"vl|"}', JsonEditorKind.outbound), [
      'vless',
    ]);
  });

  test(
    'does not suggest passwords, addresses, UUIDs or unknown value fields',
    () {
      for (final field in [
        'id',
        'password',
        'address',
        'serverName',
        'futureField',
      ]) {
        expect(labels('{"$field":"v|"}', JsonEditorKind.outbound), isEmpty);
      }
      expect(
        labels('{"futureField":{"anything":"|"}}', JsonEditorKind.raw),
        isEmpty,
      );
      expect(
        JsonDocument('{"futureField":{"anything":"manual"}}').syntaxError,
        isNull,
      );
    },
  );

  test(
    'custom and advanced dictionaries follow existing editor boundaries',
    () {
      expect(labels('{"lo|"}', JsonEditorKind.advancedRouting), isEmpty);
      expect(labels('{"lo|"}', JsonEditorKind.raw), ['log']);
      expect(labels('{"routing":{"ba|"}}', JsonEditorKind.advancedRouting), [
        'balancers',
      ]);
      expect(
        labels('{"routing":{"rules":[{"in|"}]}}', JsonEditorKind.customRouting),
        isEmpty,
      );
      expect(
        labels(
          '{"routing":{"rules":[{"in|"}]}}',
          JsonEditorKind.advancedRouting,
        ),
        ['inboundTag'],
      );
      expect(
        labels('{"routing":{"rules":[{"pr|"}]}}', JsonEditorKind.customRouting),
        ['protocol'],
      );
      expect(
        labels(
          '{"routing":{"rules":[{"pr|"}]}}',
          JsonEditorKind.advancedRouting,
        ),
        ['protocol', 'process'],
      );
      expect(labels('{"routing":{"rules":[{"pr|"}]}}', JsonEditorKind.raw), [
        'protocol',
        'process',
      ]);
      expect(
        labels(
          '{"outbounds":[{}, {"protocol":"v|"}]}',
          JsonEditorKind.advancedRouting,
        ),
        isEmpty,
      );
      expect(
        labels(
          '{"outbounds":[{}, {"protocol":"fr|"}]}',
          JsonEditorKind.advancedRouting,
        ),
        ['freedom'],
      );
      expect(
        labels(
          '{"inbounds":[{"protocol":"s|"}]}',
          JsonEditorKind.advancedRouting,
        ),
        ['socks'],
      );
      expect(
        labels(
          '{"inbounds":[{"tag":"tunIn","pro|"}]}',
          JsonEditorKind.advancedRouting,
        ),
        isEmpty,
      );
      expect(
        labels('{"dns":{"qu|"}}', JsonEditorKind.advancedRouting),
        isEmpty,
      );
      expect(
        labels(
          '{"routing":{"rules":[{"protocol":["ht|"]}]}}',
          JsonEditorKind.raw,
        ),
        ['http'],
      );
    },
  );

  test('tag namespaces and generated tags stay distinct', () {
    String source(String field) =>
        '{"outbounds":[{"tag":"exit-a"}],"inbounds":[{"tag":"entry-a"}],"routing":{"balancers":[{"tag":"pool-a"}],"rules":[{"$field":"|"}]}}';
    expect(labels(source('outboundTag'), JsonEditorKind.raw), ['exit-a']);
    expect(labels(source('balancerTag'), JsonEditorKind.raw), ['pool-a']);
    expect(labels(source('inboundTag'), JsonEditorKind.raw), ['entry-a']);
    expect(labels(source('dialerProxy'), JsonEditorKind.raw), ['exit-a']);
    expect(labels(source('outboundTag'), JsonEditorKind.advancedRouting), [
      'direct',
      'block',
      'exit-a',
    ]);
    expect(labels(source('balancerTag'), JsonEditorKind.advancedRouting), [
      'proxy',
    ]);
    expect(labels(source('dialerProxy'), JsonEditorKind.advancedRouting), [
      'direct',
      'block',
      'exit-a',
    ]);
    expect(labels(source('outboundTag'), JsonEditorKind.customRouting), [
      'direct',
      'block',
    ]);
    expect(
      labels('{"routing":{"rules":[{"outboundTag":"|"}]}}', JsonEditorKind.raw),
      isEmpty,
    );
    expect(
      labels(
        '{"outbounds":[{"tag":"app-entry-0"},{"tag":"proxy"}],"routing":{"rules":[{"outboundTag":"|"}]}}',
        JsonEditorKind.advancedRouting,
      ),
      ['direct', 'block'],
    );
  });

  test(
    'DNS outbound candidates use current rules without mixing legacy policy',
    () {
      String settings(String body) =>
          '{"outbounds":[{}, {"protocol":"dns","settings":{$body}}]}';
      expect(labels(settings('"r|"'), JsonEditorKind.advancedRouting), [
        'rules',
        'rewriteNetwork',
        'rewriteAddress',
        'rewritePort',
      ]);
      expect(
        labels(
          settings('"rules":[{"action":"hijack"}],"non|"'),
          JsonEditorKind.advancedRouting,
        ),
        isEmpty,
      );
      expect(
        labels(settings('"rules":[{"q|"}]'), JsonEditorKind.advancedRouting),
        ['qType'],
      );
      expect(
        labels(
          settings('"rules":[{"action":"dr|"}]'),
          JsonEditorKind.advancedRouting,
        ),
        ['drop'],
      );
      expect(
        labels(settings('"rules":[{"action":"re|"}]'), JsonEditorKind.raw),
        ['return'],
      );
      expect(
        labels(
          settings('"rewriteNetwork":"u|"'),
          JsonEditorKind.advancedRouting,
        ),
        ['udp'],
      );
      expect(
        labels(
          '{"protocol":"dns","settings":{"ru|"}}',
          JsonEditorKind.outbound,
        ),
        ['rules'],
      );
      final domain = completions(
        settings('"rules":[{"domain":["geo|"]}]'),
        JsonEditorKind.advancedRouting,
        domains: ['geosite:CN'],
        ips: ['geoip:CN'],
      );
      expect(domain.map((value) => value.label), ['geosite:CN']);
      expect(
        JsonDocument('{"protocol":"dns","settings":{"nonIPQuery":"drop"}}')
            .syntaxError,
        isNull,
      );
    },
  );

  test('account fields follow flat v26 outbound settings and inbound users', () {
    for (final protocol in ['socks', 'http']) {
      for (final field in ['users', 'accounts']) {
        expect(
          labels(
            '{"inbounds":[{"protocol":"$protocol","settings":{"$field":[{"|"}]}}]}',
            JsonEditorKind.advancedRouting,
          ),
          ['user', 'pass'],
        );
      }
      expect(
        labels(
          '{"outbounds":[{"protocol":"$protocol","settings":{"us|"}}]}',
          JsonEditorKind.raw,
        ),
        ['user'],
      );
      expect(
        labels(
          '{"outbounds":[{"protocol":"$protocol","settings":{"pa|"}}]}',
          JsonEditorKind.raw,
        ),
        ['pass'],
      );
    }
    expect(
      labels('{"protocol":"vless","settings":{"|"}}', JsonEditorKind.outbound),
      [
        'address',
        'port',
        'id',
        'encryption',
        'flow',
        'level',
        'email',
        'multiplex',
        'reverse',
        'testpre',
      ],
    );
    expect(
      labels(
        '{"protocol":"vless","settings":{"flow":"xt|"}}',
        JsonEditorKind.outbound,
      ),
      ['xtls-rprx-vision', 'xtls-rprx-vision-udp443'],
    );
    expect(
      labels(
        '{"inbounds":[{"protocol":"vless","settings":{"flow":"xt|"}}]}',
        JsonEditorKind.raw,
      ),
      ['xtls-rprx-vision'],
    );
    expect(
      labels(
        '{"protocol":"vless","settings":{"encryption":"n|"}}',
        JsonEditorKind.outbound,
      ),
      ['none'],
    );
    expect(
      labels(
        '{"protocol":"vless","settings":{"multiplex":{"|"}}}}',
        JsonEditorKind.outbound,
      ),
      [
        'maxInnerConns',
        'xudpMaxInnerConns',
        'xudpProxyUDP443',
        'maxReuseTimes',
        'xudpMaxReuseTimes',
      ],
    );
    expect(
      labels(
        '{"protocol":"vless","settings":{"multiplex":{"xudpProxyUDP443":"|"}}}',
        JsonEditorKind.outbound,
      ),
      ['reject', 'allow', 'skip'],
    );
    expect(
      labels(
        '{"protocol":"vless","settings":{"reverse":{"sniffing":{"destOverride":["|"]}}}}',
        JsonEditorKind.outbound,
      ),
      ['http', 'tls', 'quic', 'fakedns'],
    );
    expect(
      labels('{"protocol":"vmess","settings":{"|"}}', JsonEditorKind.outbound),
      [
        'address',
        'port',
        'id',
        'security',
        'experiments',
        'level',
        'email',
        'multiplex',
      ],
    );
    expect(
      labels(
        '{"protocol":"vmess","settings":{"security":"a|"}}',
        JsonEditorKind.outbound,
      ),
      ['auto', 'aes-128-gcm'],
    );
    expect(
      labels(
        '{"protocol":"shadowsocks","settings":{"method":"2022|"}}',
        JsonEditorKind.outbound,
      ),
      [
        '2022-blake3-aes-128-gcm',
        '2022-blake3-aes-256-gcm',
        '2022-blake3-chacha20-poly1305',
      ],
    );
    expect(
      labels('{"protocol":"trojan","settings":{"|"}}', JsonEditorKind.outbound),
      ['address', 'port', 'password', 'level', 'email'],
    );
    expect(
      labels(
        '{"inbounds":[{"protocol":"vless","settings":{"users":[{"|"}]}}]}',
        JsonEditorKind.raw,
      ),
      ['id', 'flow', 'level', 'email', 'reverse', 'testseed'],
    );
    expect(
      labels(
        '{"inbounds":[{"protocol":"shadowsocks","settings":{"users":[{"method":"2022|"}]}}]}',
        JsonEditorKind.raw,
      ),
      [
        '2022-blake3-aes-128-gcm',
        '2022-blake3-aes-256-gcm',
        '2022-blake3-chacha20-poly1305',
      ],
    );
    expect(labels('{"future":{"users":[{"|"}]}}', JsonEditorKind.raw), isEmpty);
    expect(
      labels(
        '{"inbounds":[{"protocol":"socks","settings":{"users":[{"security":"a|"}]}}]}',
        JsonEditorKind.advancedRouting,
      ),
      isEmpty,
    );
  });

  test('removes obsolete Xray v26 fields and completes new v26.12.22 features', () {
    // Removed legacy fields must not be suggested.
    expect(labels('{"tran|"}', JsonEditorKind.raw), isEmpty);
    expect(labels('{"inbounds":[{"all|"}]}', JsonEditorKind.raw), isEmpty);
    expect(labels('{"routing":{"domainM|"}}', JsonEditorKind.raw), isEmpty);
    expect(
      labels('{"routing":{"rules":[{"domainM|"}]}}', JsonEditorKind.raw),
      isEmpty,
    );
    expect(
      labels('{"routing":{"rules":[{"ty|"}]}}', JsonEditorKind.raw),
      isEmpty,
    );
    expect(labels('{"mu|"}', JsonEditorKind.outbound), isEmpty);
    expect(labels('{"proxyS|"}', JsonEditorKind.outbound), isEmpty);
    expect(
      labels(
        '{"streamSettings":{"sockopt":{"tcpNo|"}}}',
        JsonEditorKind.outbound,
      ),
      isEmpty,
    );
    expect(
      labels(
        '{"protocol":"trojan","settings":{"ser|"}}',
        JsonEditorKind.outbound,
      ),
      isEmpty,
    );

    // New v26.12.22/v26.12.31 masks, transports, TLS/REALITY, sockopt, TUN & routing fields.
    expect(
      labels(
        '{"streamSettings":{"finalmask":{"tcp":[{"type":"|"}]}}}',
        JsonEditorKind.outbound,
      ),
      [
        'fragment',
        'header-custom',
        'tsudoku',
        'xmc',
        'proxy-protocol',
        'filter',
      ],
    );
    expect(
      labels(
        '{"streamSettings":{"finalmask":{"tcp":[{"type":"xmc","settings":{"yggdrasil":{"allow":[{"|"}]}}}]}}}',
        JsonEditorKind.outbound,
      ),
      ['uuid', 'name'],
    );
    expect(
      labels(
        '{"streamSettings":{"finalmask":{"tcp":[{"type":"xmc","settings":{"paddings":[{"direction":"|"}]}}]}}}',
        JsonEditorKind.outbound,
      ),
      ['c2s', 's2c'],
    );
    expect(
      labels(
        '{"streamSettings":{"finalmask":{"udp":[{"type":"ts|"}]}}}',
        JsonEditorKind.outbound,
      ),
      ['tsudoku'],
    );
    expect(
      labels(
        '{"streamSettings":{"finalmask":{"udp":[{"type":"su|"}]}}}',
        JsonEditorKind.outbound,
      ),
      isEmpty,
    );
    for (final network in ['tcp', 'udp']) {
      expect(
        labels(
          '{"streamSettings":{"finalmask":{"$network":[{"type":"tsudoku","settings":{"|"}}]}}}',
          JsonEditorKind.outbound,
        ),
        ['password', 'paddingRate', 'lowEntropy'],
      );
      expect(
        labels(
          '{"streamSettings":{"finalmask":{"$network":[{"type":"sudoku","settings":{"|"}}]}}}',
          JsonEditorKind.outbound,
        ),
        isEmpty,
      );
    }
    expect(labels('{"routing":{"rules":[{"us|"}]}}', JsonEditorKind.raw), [
      'user',
      'userLevel',
    ]);
    for (final kind in [
      JsonEditorKind.customRouting,
      JsonEditorKind.advancedRouting,
    ]) {
      expect(labels('{"routing":{"rules":[{"us|"}]}}', kind), isEmpty);
    }
    expect(
      labels(
        '{"streamSettings":{"finalmask":{"udp":[{"type":"udphop","settings":{"mode":"|"}}]}}}',
        JsonEditorKind.outbound,
      ),
      ['intervalLocal', 'intervalRemote', 'perConnRemote'],
    );
    expect(
      labels(
        '{"streamSettings":{"finalmask":{"udp":[{"type":"realm","settings":{"tlsConfig":{"ech|"}}}]}}}',
        JsonEditorKind.outbound,
      ),
      ['echConfigList', 'echSockopt'],
    );
    expect(
      labels(
        '{"streamSettings":{"finalmask":{"udp":[{"type":"realm","settings":{"ipMode":"|"}}]}}}',
        JsonEditorKind.outbound,
      ),
      ['dual', 'v4', 'v6'],
    );
    expect(
      labels(
        '{"streamSettings":{"finalmask":{"udp":[{"type":"turn","settings":{"servers":[{"|"}]}}]}}}',
        JsonEditorKind.outbound,
      ),
      ['server', 'username', 'password'],
    );
    expect(
      labels(
        '{"streamSettings":{"finalmask":{"udp":[{"type":"xdns","settings":{"domains":[{"al|"}]}}]}}}',
        JsonEditorKind.outbound,
      ),
      ['alphabet'],
    );
    expect(
      completions(
        '{"streamSettings":{"finalmask":{"tcp":[{"type":"filter","settings":{"blockedSourceIPs":["cn|"]}}]}}}',
        JsonEditorKind.outbound,
        ips: ['geoip:CN'],
      ).map((c) => c.label),
      ['geoip:CN'],
    );
    expect(
      labels(
        '{"streamSettings":{"xhttpSettings":{"mode":"|"}}}}',
        JsonEditorKind.outbound,
      ),
      ['auto', 'packet-up', 'stream-up', 'stream-one'],
    );
    expect(
      labels(
        '{"streamSettings":{"xhttpSettings":{"extra":{"downloadSettings":{"sec|"}}}}}',
        JsonEditorKind.outbound,
      ),
      ['security'],
    );
    expect(
      labels(
        '{"streamSettings":{"tlsSettings":{"fingerprint":"ch|"}}}',
        JsonEditorKind.outbound,
      ),
      ['chrome'],
    );
    expect(
      labels(
        '{"inbounds":[{"streamSettings":{"tlsSettings":{"ech|"}}}]}',
        JsonEditorKind.raw,
      ),
      ['echConfigList', 'echSockopt', 'echServerKeys'],
    );
    expect(
      labels(
        '{"streamSettings":{"sockopt":{"addressPortStrategy":"srv|"}}}',
        JsonEditorKind.outbound,
      ),
      ['srvPortOnly', 'srvAddressOnly', 'srvPortAndAddress'],
    );
    expect(
      labels(
        '{"inbounds":[{"protocol":"tun","settings":{"gu|"}}]}',
        JsonEditorKind.raw,
      ),
      ['guid'],
    );
    expect(
      labels(
        '{"protocol":"wireguard","settings":{"no|"}}',
        JsonEditorKind.outbound,
      ),
      ['noKernelTun'],
    );
    expect(
      labels(
        '{"protocol":"wireguard","settings":{"peers":[{"pre|"}]}}',
        JsonEditorKind.outbound,
      ),
      ['preSharedKey'],
    );
    expect(labels('{"routing":{"rules":[{"web|"}]}}', JsonEditorKind.raw), [
      'webhook',
    ]);
    expect(
      labels('{"routing":{"rules":[{"webhook":{"|"}}]}}', JsonEditorKind.raw),
      ['url', 'deduplication', 'headers'],
    );
    expect(labels('{"dns":{"use|"}}', JsonEditorKind.advancedRouting), [
      'useSystemHosts',
    ]);
    expect(labels('{"ver|"}', JsonEditorKind.raw), ['version']);
    expect(labels('{"version":{"|"}}', JsonEditorKind.raw), ['min', 'max']);
    expect(labels('{"en|"}', JsonEditorKind.raw), ['env']);
    expect(labels('{"log":{"lo|"}}', JsonEditorKind.raw), ['logLevel']);
    expect(labels('{"log":{"logLevel":"wa|"}}', JsonEditorKind.raw), [
      'warning',
    ]);
    expect(labels('{"log":{"loglevel":"wa|"}}', JsonEditorKind.raw), [
      'warning',
    ]);
    expect(labels('{"api":{"services":["Sta|"]}}', JsonEditorKind.raw), [
      'StatsService',
    ]);
    expect(labels('{"metrics":{"|"}}', JsonEditorKind.raw), ['tag', 'listen']);
    expect(labels('{"policy":{"levels":{"0":{"con|"}}}}', JsonEditorKind.raw), [
      'connIdle',
    ]);
    expect(
      labels(
        '{"burstObservatory":{"pingConfig":{"ht|"}}}}',
        JsonEditorKind.raw,
      ),
      ['httpMethod'],
    );
    expect(
      labels(
        '{"streamSettings":{"kcpSettings":{"|"}}}}',
        JsonEditorKind.outbound,
      ),
      [
        'mtu',
        'tti',
        'uplinkCapacity',
        'downlinkCapacity',
        'cwndMultiplier',
        'maxSendingWindow',
      ],
    );
    expect(
      labels(
        '{"streamSettings":{"rawSettings":{"header":{"type":"|"}}}}',
        JsonEditorKind.outbound,
      ),
      ['none', 'http'],
    );
    expect(
      labels(
        '{"inbounds":[{"streamSettings":{"tlsSettings":{"certificates":[{"usage":"|"}]}}}]}',
        JsonEditorKind.raw,
      ),
      ['encipherment', 'verify', 'issue'],
    );
    expect(
      labels(
        '{"inbounds":[{"streamSettings":{"realitySettings":{"limitFallbackUpload":{"|"}}}}]}',
        JsonEditorKind.raw,
      ),
      ['afterBytes', 'bytesPerSec', 'burstBytesPerSec'],
    );
    expect(
      labels(
        '{"inbounds":[{"protocol":"vless","settings":{"fallbacks":[{"|"}]}}]}',
        JsonEditorKind.raw,
      ),
      ['name', 'alpn', 'path', 'type', 'dest', 'xver'],
    );
    expect(
      labels(
        '{"inbounds":[{"protocol":"vless","settings":{"clients":[{"fl|"}]}}]}',
        JsonEditorKind.raw,
      ),
      ['flow'],
    );
    expect(
      labels(
        '{"inbounds":[{"protocol":"vless","settings":{"users":[{"|"}]}}]}',
        JsonEditorKind.raw,
      ),
      ['id', 'flow', 'level', 'email', 'reverse', 'testseed'],
    );
    expect(
      labels(
        '{"inbounds":[{"protocol":"vless","settings":{"users":[{"reverse":{"|"}}]}}]}',
        JsonEditorKind.raw,
      ),
      ['tag'],
    );
    expect(
      labels(
        '{"streamSettings":{"tlsSettings":{"fingerprint":"un|"}}}',
        JsonEditorKind.outbound,
      ),
      ['unsafe'],
    );
    expect(
      labels(
        '{"streamSettings":{"realitySettings":{"fingerprint":"un|"}}}',
        JsonEditorKind.outbound,
      ),
      isEmpty,
    );
    expect(
      labels(
        '{"streamSettings":{"realitySettings":{"fingerprint":"ch|"}}}',
        JsonEditorKind.outbound,
      ),
      ['chrome'],
    );
    expect(
      labels(
        '{"streamSettings":{"finalmask":{"udp":[{"type":"noise","settings":{"|"}}]}}}',
        JsonEditorKind.outbound,
      ),
      ['reset', 'noise', 'script'],
    );
    expect(
      labels(
        '{"streamSettings":{"xdriveSettings":{"template":{"list":{"next|"}}}}}',
        JsonEditorKind.outbound,
      ),
      ['nextPagePath'],
    );
    expect(
      labels(
        '{"protocol":"vmess","settings":{"security":"|"}}',
        JsonEditorKind.outbound,
      ),
      ['auto', 'aes-128-gcm', 'chacha20-poly1305'],
    );
  });

  test('discovers later definitions and escapes inserted tag contents', () {
    const source =
        r'{"routing":{"rules":[{"outboundTag":"出|"}]},"outbounds":[{"tag":"出口\"😀"}]}';
    final result = completions(source, JsonEditorKind.raw).single;
    expect(result.label, '出口"😀');
    expect(result.insertText, r'出口\"😀');
    final updated = source
        .replaceFirst('|', '')
        .replaceRange(result.start, result.end, result.insertText);
    expect(JsonDocument(updated).syntaxError, isNull);
  });

  test(
    'geodata uses supplied installed candidates only in matching positions',
    () {
      const domains = ['geosite:CN', 'ext:domains.dat:LOCAL'];
      const ips = ['geoip:CN', 'ext:ips.dat:LOCAL'];
      final domain = completions(
        '{"routing":{"rules":[{"domain":["geo|"]}]}}',
        JsonEditorKind.raw,
        domains: domains,
        ips: ips,
      );
      expect(domain.map((value) => value.label), ['geosite:CN']);
      final ip = completions(
        '{"routing":{"rules":[{"ip":["geo|"]}]}}',
        JsonEditorKind.raw,
        domains: domains,
        ips: ips,
      );
      expect(ip.map((value) => value.label), ['geoip:CN']);
      expect(
        completions(
          '{"address":"geo|"}',
          JsonEditorKind.raw,
          domains: domains,
          ips: ips,
        ),
        isEmpty,
      );
      expect(
        completions(
          '{"routing":{"rules":[{"domain":["geo|"]}]}}',
          JsonEditorKind.raw,
        ),
        isEmpty,
      );
      final many = completions(
        '{"routing":{"rules":[{"domain":["geo|"]}]}}',
        JsonEditorKind.raw,
        domains: List.generate(30, (i) => 'geosite:C$i'),
      );
      expect(many.length, 10);
      final byCategory = completions(
        '{"routing":{"rules":[{"domain":["cn|"]}]}}',
        JsonEditorKind.raw,
        domains: ['geosite:BRAND@CN', 'geosite:CN', 'ext:other.dat:CN'],
      );
      expect(byCategory.map((value) => value.label), [
        'ext:other.dat:CN',
        'geosite:CN',
        'geosite:BRAND@CN',
      ]);
      final ipCategory = completions(
        '{"routing":{"rules":[{"ip":["cn|"]}]}}',
        JsonEditorKind.raw,
        domains: domains,
        ips: ['geoip:CN'],
      );
      expect(ipCategory.single.label, 'geoip:CN');
      expect(
        labels(
          '{"outbounds":[{"tag":"exit-cn"}],"routing":{"rules":[{"outboundTag":"cn|"}]}}',
          JsonEditorKind.raw,
        ),
        isEmpty,
      );
    },
  );
}
