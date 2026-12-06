import 'dart:io';

import 'package:onexray/core/ffi/linux_ffi_api.dart';
import 'package:onexray/core/ffi/windows/ffi_api.dart';
import 'package:onexray/core/proxy/host.dart';
import 'package:onexray/service/advanced/platform_policy.dart';
import 'package:onexray/service/connect/settings.dart';

/// Checks the platform requirements needed by every normal VPN session.
final class ConnectionPlatformRequirements {
  final ConnectionPlatform platform;

  ConnectionPlatformRequirements({ConnectionPlatform? platform})
    : platform = platform ?? connectionPlatform;

  Future<void> ensureRuntime({bool proxyMode = false}) async {
    if (proxyMode) {
      // Availability is checked by the proxy host without invoking the old
      // TUN/package-provider/capabilities startup path.
      await DesktopProxyHost().ensureRuntime();
      return;
    }
    if (platform == ConnectionPlatform.windows) {
      await WindowsFfiApi().ensureRuntime();
      return;
    }
    if (platform != ConnectionPlatform.linux) return;

    final file = File(LinuxFfiApi().corePath);
    if (!await file.exists() ||
        ((await file.stat()).mode & 0x49) == 0 ||
        !await File('/dev/net/tun').exists()) {
      throw StateError('OneXrayCore / TUN is unavailable');
    }
    final status = await File('/proc/self/status').readAsString();
    if (RegExp(r'^Uid:\s+0\s+0\s+0\s+0$', multiLine: true).hasMatch(status)) {
      return;
    }
    final result = await runGetcap(
      file.path,
      Process.run,
    ).timeout(const Duration(seconds: 5));
    final capabilities = '${result.stdout}';
    if (result.exitCode != 0 ||
        !capabilities.contains('cap_net_admin') ||
        !capabilities.contains('cap_net_raw') ||
        !RegExp(r'=[eip]*e[eip]*\s*$').hasMatch(capabilities)) {
      throw StateError('cap_net_admin / cap_net_raw are unavailable');
    }
  }
}

Future<ProcessResult> runGetcap(
  String path,
  Future<ProcessResult> Function(String, List<String>) runCommand,
) async {
  const enoent = 2;
  const eacces = 13;
  const attempts = [
    ('getcap', [enoent, eacces]),
    ('/usr/sbin/getcap', [enoent]),
    ('/sbin/getcap', [enoent]),
  ];
  ProcessException? unresolved;
  for (final (command, notFound) in attempts) {
    try {
      return await runCommand(command, [path]);
    } on ProcessException catch (error) {
      if (!notFound.contains(error.errorCode)) rethrow;
      unresolved ??= error;
    }
  }
  throw unresolved!;
}
