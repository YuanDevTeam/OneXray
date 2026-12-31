import 'package:onexray/core/tools/json.dart';

/// Flattens legacy single-element Xray outbound `settings.vnext[0]` (VLESS,
/// VMess) and `settings.servers[0]` (Trojan, Shadowsocks, SOCKS, HTTP) to
/// Xray-core v26 flat `settings` on disposable copies.
///
/// Multi-element arrays, malformed containers, and conflicting flat + legacy
/// fields are left untouched so libXray / Xray-core reports the real error.
abstract final class LegacyOutboundCompatibility {
  static const _vlessUserFields = [
    'id',
    'flow',
    'seed',
    'encryption',
    'level',
    'email',
    'reverse',
    'testpre',
    'testseed',
  ];
  static const _vmessUserFields = [
    'id',
    'security',
    'level',
    'email',
    'experiments',
  ];
  static const _trojanServerFields = ['password', 'email', 'level'];
  static const _shadowsocksServerFields = [
    'method',
    'password',
    'email',
    'level',
  ];
  static const _userServerFields = ['user', 'pass', 'level', 'email'];

  /// Returns a normalized deep copy of a single outbound map.
  static Map<String, dynamic> normalizeOutbound(Map<String, dynamic> source) {
    final copy = JsonTool.copyMap(source);
    normalizeOutboundInPlace(copy);
    return copy;
  }

  /// Normalizes all outbound map items in [outbounds] in place.
  static void normalizeOutboundsInPlace(List<dynamic> outbounds) {
    for (final item in outbounds) {
      if (item is Map<String, dynamic>) {
        normalizeOutboundInPlace(item);
      }
    }
  }

  /// Normalizes [outbound] in place. Caller must own the disposable copy.
  static void normalizeOutboundInPlace(Map<String, dynamic> outbound) {
    final protocol = _lookupStringFold(outbound, 'protocol')?.toLowerCase();
    if (protocol == null || protocol.isEmpty) return;
    final settings = _lookupObjectFold(outbound, 'settings');
    if (settings == null) return;

    switch (protocol) {
      case 'vless':
        _normalizeVnext(settings, _vlessUserFields);
      case 'vmess':
        _normalizeVnext(settings, _vmessUserFields);
      case 'trojan':
        _normalizeFlatServers(
          settings,
          serverFields: _trojanServerFields,
          conflictFields: const ['address', 'port', 'password'],
        );
      case 'shadowsocks':
        _normalizeFlatServers(
          settings,
          serverFields: _shadowsocksServerFields,
          conflictFields: const ['address', 'port', 'password', 'method'],
        );
      case 'socks':
      case 'http':
        _normalizeUserServers(settings);
    }
  }

  /// Returns true when a normalized outbound still carries a legacy
  /// `settings.vnext` (VLESS/VMess) or `settings.servers`
  /// (Trojan/Shadowsocks/SOCKS/HTTP) field, which Xray-core v26 rejects.
  static bool hasResidualLegacyContainer(Map<String, dynamic> outbound) {
    final protocol = _lookupStringFold(outbound, 'protocol')?.toLowerCase();
    if (protocol == null || protocol.isEmpty) return false;
    final settings = _lookupObjectFold(outbound, 'settings');
    if (settings == null) return false;
    return switch (protocol) {
      'vless' || 'vmess' => _findKeyFold(settings, 'vnext') != null,
      'trojan' ||
      'shadowsocks' ||
      'socks' ||
      'http' => _findKeyFold(settings, 'servers') != null,
      _ => false,
    };
  }

  static final _asciiDigits = RegExp(r'^[0-9]+$');

  static void _normalizeVnext(
    Map<String, dynamic> settings,
    List<String> userFields,
  ) {
    final entry = _extractSingleEntry(settings, 'vnext');
    if (entry == null) return;

    final rawUsers = _lookupValueFold(entry, 'users');
    if (rawUsers is! List || rawUsers.length != 1) return;
    final user = rawUsers.single;
    if (user is! Map<String, dynamic>) return;

    if (_hasNonEmptyFieldFold(settings, const ['address', 'port', 'id'])) {
      return;
    }

    _copyHostPort(settings, entry);
    _copyFieldsFold(settings, user, userFields);
    _deleteKeysFold(settings, 'vnext');
  }

  static void _normalizeFlatServers(
    Map<String, dynamic> settings, {
    required List<String> serverFields,
    required List<String> conflictFields,
  }) {
    final server = _extractSingleEntry(settings, 'servers');
    if (server == null) return;

    if (_hasNonEmptyFieldFold(settings, conflictFields)) {
      return;
    }

    _copyHostPort(settings, server);
    _copyFieldsFold(settings, server, serverFields);
    _deleteKeysFold(settings, 'servers');
  }

  static void _normalizeUserServers(Map<String, dynamic> settings) {
    final server = _extractSingleEntry(settings, 'servers');
    if (server == null) return;

    if (_hasNonEmptyFieldFold(settings, const [
      'address',
      'port',
      'user',
      'pass',
    ])) {
      return;
    }

    Map<String, dynamic>? singleUser;
    final usersKey = _findKeyFold(server, 'users');
    if (usersKey != null) {
      final rawUsers = server[usersKey];
      if (rawUsers != null) {
        if (rawUsers is! List || rawUsers.length > 1) return;
        if (rawUsers.length == 1) {
          final user = rawUsers.single;
          if (user is! Map<String, dynamic>) return;
          singleUser = user;
        }
      }
    }

    _copyHostPort(settings, server);
    if (singleUser != null) {
      _copyFieldsFold(settings, singleUser, _userServerFields);
    }
    _deleteKeysFold(settings, 'servers');
  }

  static Map<String, dynamic>? _extractSingleEntry(
    Map<String, dynamic> settings,
    String key,
  ) {
    final actualKey = _findKeyFold(settings, key);
    if (actualKey == null) return null;
    final raw = settings[actualKey];
    if (raw == null) {
      // Xray-core's json.RawMessage treats JSON null as non-nil and rejects it.
      _deleteKeysFold(settings, key);
      return null;
    }
    if (raw is! List || raw.length != 1) return null;
    final entry = raw.single;
    if (entry is! Map<String, dynamic>) return null;
    return entry;
  }

  static void _copyHostPort(
    Map<String, dynamic> target,
    Map<String, dynamic> source,
  ) {
    final addrKey = _findKeyFold(source, 'address');
    if (addrKey != null && source[addrKey] != null) {
      _setCanonicalField(target, 'address', source[addrKey]);
    }
    final portKey = _findKeyFold(source, 'port');
    if (portKey != null && source[portKey] != null) {
      final rawPort = source[portKey];
      _setCanonicalField(target, 'port', _parsePortString(rawPort) ?? rawPort);
    }
  }

  static int? _parsePortString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    if (!_asciiDigits.hasMatch(trimmed)) return null;
    final parsed = int.tryParse(trimmed);
    return parsed != null && parsed >= 1 && parsed <= 65535 ? parsed : null;
  }

  static void _deleteKeysFold(Map<String, dynamic> object, String target) {
    object.removeWhere((key, _) => _equalsFold(key, target));
  }

  static void _copyFieldsFold(
    Map<String, dynamic> target,
    Map<String, dynamic> source,
    List<String> fields,
  ) {
    for (final field in fields) {
      final key = _findKeyFold(source, field);
      if (key != null && source[key] != null) {
        _setCanonicalField(target, field, source[key]);
      }
    }
  }

  /// Removes any case-variant empty key before assigning the canonical key so
  /// Go's case-insensitive JSON decoder never observes duplicate field names.
  static void _setCanonicalField(
    Map<String, dynamic> target,
    String canonicalKey,
    Object? value,
  ) {
    target.removeWhere(
      (key, _) => key != canonicalKey && _equalsFold(key, canonicalKey),
    );
    target[canonicalKey] = value;
  }

  static bool _hasNonEmptyFieldFold(
    Map<String, dynamic> object,
    List<String> fields,
  ) {
    for (final field in fields) {
      for (final entry in object.entries) {
        if (_equalsFold(entry.key, field) && !_isEmptyValue(entry.value)) {
          return true;
        }
      }
    }
    return false;
  }

  static bool _isEmptyValue(Object? value) => switch (value) {
    null => true,
    final String text => text.isEmpty,
    final bool flag => !flag,
    final num number => number == 0,
    final List<dynamic> list => list.isEmpty,
    final Map<dynamic, dynamic> map => map.isEmpty,
    _ => false,
  };

  static String? _findKeyFold(Map<String, dynamic> object, String target) {
    if (object.containsKey(target)) return target;
    for (final key in object.keys) {
      if (_equalsFold(key, target)) return key;
    }
    return null;
  }

  static Object? _lookupValueFold(Map<String, dynamic> object, String target) {
    final key = _findKeyFold(object, target);
    return key == null ? null : object[key];
  }

  static Map<String, dynamic>? _lookupObjectFold(
    Map<String, dynamic> object,
    String target,
  ) {
    final value = _lookupValueFold(object, target);
    return value is Map<String, dynamic> ? value : null;
  }

  static String? _lookupStringFold(Map<String, dynamic> object, String target) {
    final value = _lookupValueFold(object, target);
    return value is String ? value : null;
  }

  static bool _equalsFold(String a, String b) =>
      a.length == b.length && a.toLowerCase() == b.toLowerCase();
}
