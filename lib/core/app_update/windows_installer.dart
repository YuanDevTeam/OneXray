import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:onexray/core/ffi/windows/mode.dart';
import 'package:onexray/core/tools/logger.dart';
import 'package:path/path.dart' as p;

/// Detects whether the running Windows binary is an Inno Setup EXE installation
/// (eligible for silent in-app updates) vs MSIX (Microsoft Store) or portable ZIP.
final class WindowsInstallerEnvironment {
  static const innoAppId = '835d7bbd-85bb-4c73-97f8-ce0740f151a7';
  static const innoUninstallSubkey =
      r'Software\Microsoft\Windows\CurrentVersion\Uninstall\{835d7bbd-85bb-4c73-97f8-ce0740f151a7}_is1';
  static const relaunchFlag = '/ONEXRAY_RELAUNCH=1';

  final WindowsMode _windowsMode;
  final String _resolvedExecutable;
  final bool Function(String path) _fileExists;
  final String? Function() _readInstallLocation;
  final Abi _abi;

  WindowsInstallerEnvironment({
    WindowsMode? windowsMode,
    String? resolvedExecutable,
    bool Function(String path)? fileExists,
    String? Function()? readInstallLocation,
    Abi? abi,
  }) : _windowsMode = windowsMode ?? windowsBuildMode,
       _resolvedExecutable = resolvedExecutable ?? Platform.resolvedExecutable,
       _fileExists = fileExists ?? ((path) => File(path).existsSync()),
       _readInstallLocation =
           readInstallLocation ?? _readHkcuInnoInstallLocation,
       _abi = abi ?? Abi.current();

  bool get isMsix => _windowsMode == WindowsMode.msix;

  String get appcastOs =>
      _abi == Abi.windowsArm64 ? 'windows-arm64' : 'windows-x64';

  String get installerAssetName => _abi == Abi.windowsArm64
      ? 'OneXray-windows-arm64.exe'
      : 'OneXray-windows-amd64.exe';

  /// True only when running an EXE build installed via OneXray's Inno Setup
  /// installer (both `unins000.exe` next to `OneXray.exe` and the per-user
  /// Uninstall registry entry point to this exact installation directory).
  bool isInnoInstalled() {
    if (_windowsMode != WindowsMode.exe) return false;
    final installDir = _normalizeWindowsDir(
      p.windows.dirname(_resolvedExecutable),
    );
    if (installDir.isEmpty) return false;

    final uninstaller = p.windows.join(installDir, 'unins000.exe');
    if (!_fileExists(uninstaller)) return false;

    final registeredLocation = _readInstallLocation();
    if (registeredLocation == null || registeredLocation.trim().isEmpty) {
      return false;
    }
    return p.windows.equals(
      installDir,
      _normalizeWindowsDir(registeredLocation),
    );
  }

  static List<String> silentUpdateArguments() => const [
    '/SILENT',
    '/SUPPRESSMSGBOXES',
    '/NORESTART',
    '/CLOSEAPPLICATIONS',
    '/SP-',
    relaunchFlag,
  ];

  static Future<void> launchSilentInstaller(String installerPath) async {
    await Process.start(
      installerPath,
      silentUpdateArguments(),
      mode: ProcessStartMode.detached,
    );
  }

  static String _normalizeWindowsDir(String dir) {
    final trimmed = dir.trim();
    if (trimmed.isEmpty) return '';
    return p.windows.normalize(trimmed);
  }

  static String? _readHkcuInnoInstallLocation() {
    if (!Platform.isWindows) return null;
    try {
      return _WindowsRegistryReader().readString(
        _WindowsRegistryReader.hkeyCurrentUser,
        innoUninstallSubkey,
        'InstallLocation',
      );
    } catch (error) {
      ygLogger('read Inno Setup InstallLocation failed: $error');
      return null;
    }
  }
}

final class _WindowsRegistryReader {
  static const hkeyCurrentUser = 0xffffffff80000001;
  static const _rrfRtRegSz = 0x00000002;
  static const _errorSuccess = 0;
  static const _errorFileNotFound = 2;
  static const _errorPathNotFound = 3;

  final _registry = DynamicLibrary.open('advapi32.dll');

  late final _regGetValueW = _registry
      .lookupFunction<
        Int32 Function(
          Pointer<Void>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          Uint32,
          Pointer<Uint32>,
          Pointer<Void>,
          Pointer<Uint32>,
        ),
        int Function(
          Pointer<Void>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          int,
          Pointer<Uint32>,
          Pointer<Void>,
          Pointer<Uint32>,
        )
      >('RegGetValueW');

  String? readString(int hive, String subkey, String valueName) {
    return using((arena) {
      final subkeyPtr = subkey.toNativeUtf16(allocator: arena);
      final valuePtr = valueName.toNativeUtf16(allocator: arena);
      final sizePtr = arena<Uint32>();
      final hivePtr = Pointer<Void>.fromAddress(hive);

      final probe = _regGetValueW(
        hivePtr,
        subkeyPtr,
        valuePtr,
        _rrfRtRegSz,
        nullptr,
        nullptr,
        sizePtr,
      );
      if (probe == _errorFileNotFound || probe == _errorPathNotFound) {
        return null;
      }
      if (probe != _errorSuccess || sizePtr.value == 0) {
        return null;
      }

      final byteCount = sizePtr.value;
      final buffer = arena<Uint8>(byteCount);
      final read = _regGetValueW(
        hivePtr,
        subkeyPtr,
        valuePtr,
        _rrfRtRegSz,
        nullptr,
        buffer.cast(),
        sizePtr,
      );
      if (read != _errorSuccess) return null;
      return buffer.cast<Utf16>().toDartString();
    });
  }
}
