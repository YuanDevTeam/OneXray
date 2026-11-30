import 'dart:convert';

typedef LanProxyCredentials = ({String username, String password});

enum LanProxyAuthField { username, password }

final _controlCharacter = RegExp(r'[\x00-\x1f\x7f]');

bool _validCredential(String value) =>
    value.trim().isNotEmpty &&
    utf8.encode(value).length <= 255 &&
    !_controlCharacter.hasMatch(value);

/// Use one account for SOCKS5 and the HTTP proxy on the same inbound.
LanProxyAuthField? lanProxyCredentialError({
  required String username,
  required String password,
}) {
  if (!_validCredential(username) || username.contains(':')) {
    return LanProxyAuthField.username;
  }
  if (!_validCredential(password)) return LanProxyAuthField.password;
  return null;
}

void validateLanProxyCredentials(LanProxyCredentials credentials) {
  final error = lanProxyCredentialError(
    username: credentials.username,
    password: credentials.password,
  );
  if (error != null) {
    throw FormatException('Invalid LAN proxy ${error.name}');
  }
}
