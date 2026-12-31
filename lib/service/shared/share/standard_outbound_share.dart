import 'package:onexray/core/pigeon/host_api.dart';
import 'package:onexray/service/shared/xray/legacy_outbound.dart';

/// The standard-link projection must never mutate the stored outbound graph.
final class StandardOutboundShareService {
  StandardOutboundShareService({
    Future<String> Function(Map<String, dynamic>)? encoder,
  }) : _encoder = encoder ?? AppHostApi().convertXrayJsonToShareLinks;

  final Future<String> Function(Map<String, dynamic>) _encoder;

  Future<String> encode(Map<String, dynamic> outbound) async {
    final copy = LegacyOutboundCompatibility.normalizeOutbound(outbound);
    final socks = _isSocks(copy);
    if (LegacyOutboundCompatibility.hasResidualLegacyContainer(copy)) {
      throw socks ? _unsupportedSocks : _unsupportedLegacy;
    }
    if (socks) {
      _validateSocksSettings(copy);
    }
    final result = await _encoder({
      'outbounds': [copy],
    });
    if (socks) {
      _validateSocksLink(result);
    }
    return result;
  }

  static bool _isSocks(Map<String, dynamic> outbound) {
    final protocol = _lookupFieldFold(outbound, 'protocol');
    return protocol is String && protocol.toLowerCase() == 'socks';
  }

  static void _validateSocksSettings(Map<String, dynamic> outbound) {
    final settings = _lookupFieldFold(outbound, 'settings');
    if (settings is! Map<String, dynamic>) {
      throw _unsupportedSocks;
    }
    final address = _lookupFieldFold(settings, 'address');
    final port = _lookupFieldFold(settings, 'port');
    final user = _lookupFieldFold(settings, 'user');
    final pass = _lookupFieldFold(settings, 'pass');
    if (address is! String ||
        address.isEmpty ||
        _invalidHost.hasMatch(address) ||
        port is! int ||
        port < 1 ||
        port > 65535 ||
        (user != null && user is! String) ||
        (pass != null && pass is! String)) {
      throw _unsupportedSocks;
    }
  }

  static Object? _lookupFieldFold(Map<String, dynamic> map, String lowerKey) {
    if (map.containsKey(lowerKey)) return map[lowerKey];
    for (final entry in map.entries) {
      if (entry.key.toLowerCase() == lowerKey) return entry.value;
    }
    return null;
  }

  static void _validateSocksLink(String text) {
    try {
      final uri = Uri.parse(text);
      final host = Uri.decodeComponent(uri.host);
      if (text.trim() != text ||
          text.contains(RegExp(r'[\r\n]')) ||
          uri.scheme != 'socks' ||
          !uri.hasAuthority ||
          host.isEmpty ||
          _invalidHost.hasMatch(host) ||
          !uri.hasPort ||
          uri.port < 1 ||
          uri.port > 65535) {
        throw _invalidSocksLink;
      }
    } on FormatException {
      // Do not include generated credentials or a server address in diagnostics.
      throw _invalidSocksLink;
    }
  }

  static final _invalidHost = RegExp(r'[\s<>\x00-\x1f\x7f]');
  static const _unsupportedLegacy = FormatException(
    'This outbound configuration cannot be represented as a standard link. '
    'Use the OneXray link to preserve the configuration.',
  );
  static const _unsupportedSocks = FormatException(
    'This SOCKS configuration cannot be represented as a standard link. '
    'Use the OneXray link to preserve the configuration.',
  );
  static const _invalidSocksLink = FormatException(
    'The generated SOCKS link has no valid server address or port. '
    'Use the OneXray link instead.',
  );
}
