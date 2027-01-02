import 'package:onexray/core/model/xray_json.dart';

XrayOutbound createFreedomOutbound({required String tag}) =>
    XrayOutbound(tag: tag, protocol: 'freedom');

XrayOutbound createBlackholeOutbound({required String tag}) =>
    XrayOutbound(tag: tag, protocol: 'blackhole');

XrayOutbound createDnsOutbound({
  required String tag,
  required String? dialerProxy,
  bool returnNonAddress = false,
}) => XrayOutbound(
  tag: tag,
  protocol: 'dns',
  settings: {
    'rewriteNetwork': 'tcp',
    'rules': [
      // Reject RFC 9462 DDR (_dns.resolver.arpa SVCB) with NXDOMAIN so the OS
      // does not auto-upgrade tunnel DNS out of port 53 and bypass split DNS.
      const XrayOutboundDnsRule(
        action: 'return',
        qType: '64',
        domain: ['domain:_dns.resolver.arpa'],
        rCode: 3,
      ),
      const XrayOutboundDnsRule(action: 'hijack', qType: '1,28'),
      XrayOutboundDnsRule(action: returnNonAddress ? 'return' : 'direct'),
    ].map((rule) => rule.toJson()).toList(),
  },
  streamSettings: dialerProxy == null
      ? null
      : XrayStreamSettings(sockopt: XraySockopt(dialerProxy: dialerProxy)),
);
