import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

const _privateDirectoryMode = 0x1c0; // 0700
const _permissionMask = 0xfff;
const _worldWritableBit = 0x002;
const _stickyBit = 0x200;
const _sIfmt = 0xf000;
const _sIfdir = 0x4000;
const _sIflnk = 0xa000;
const _overflowUid = 65534;

const _oRdonly = 0x0;
const _oCloexec = 0x80000;
const _atFdcwd = -100;
const _atSymlinkNofollow = 0x100;
const _atEmptyPath = 0x1000;
const _statxType = 0x1;
const _statxMode = 0x2;
const _statxUid = 0x8;
const _statxBasicMask = _statxType | _statxMode | _statxUid;
const _statxSize = 256;
const _statxMaskOffset = 0;
const _statxUidOffset = 20;
const _statxModeOffset = 28;

const _enoent = 2;
const _eintr = 4;
const _eio = 5;
const _eexist = 17;
const _enotdir = 20;
const _eloop = 40;

enum LinuxDataDirectoryProtection {
  protected,
  notADirectoryOrSymlink,
  untrustedParent,
  wrongOwner,
  permissionFailed,
  unsupportedPlatform,
}

final class LinuxDataDirectoryResult {
  const LinuxDataDirectoryResult({
    required this.path,
    required this.protection,
    this.detail,
  });

  final String path;
  final LinuxDataDirectoryProtection protection;
  final String? detail;

  bool get isProtected => protection == LinuxDataDirectoryProtection.protected;

  /// Symlinks, non-directories, foreign-owned roots and untrusted parents must
  /// not receive sensitive database or runtime files.
  bool get blocksSensitiveWrites => switch (protection) {
    LinuxDataDirectoryProtection.notADirectoryOrSymlink ||
    LinuxDataDirectoryProtection.untrustedParent ||
    LinuxDataDirectoryProtection.wrongOwner => true,
    LinuxDataDirectoryProtection.protected ||
    LinuxDataDirectoryProtection.permissionFailed ||
    LinuxDataDirectoryProtection.unsupportedPlatform => false,
  };
}

final class LinuxPathStat {
  const LinuxPathStat({required this.mode, required this.uid});

  final int mode;
  final int uid;

  bool get isDirectory => (mode & _sIfmt) == _sIfdir;
  bool get isSymlink => (mode & _sIfmt) == _sIflnk;
  int get permissionBits => mode & _permissionMask;
}

final class LinuxStatResult {
  const LinuxStatResult({this.stat, this.errno});

  final LinuxPathStat? stat;
  final int? errno;
}

final class LinuxOpenResult {
  const LinuxOpenResult({this.fd, this.errno});

  final int? fd;
  final int? errno;
}

abstract interface class LinuxDirectoryOps {
  bool get isSupported;
  int getEffectiveUid();
  int setUmask(int mask);
  LinuxStatResult statNoFollow(String path);
  String? resolveRealPath(String path);
  int createDirectory(String path, int mode);
  LinuxOpenResult openDirectoryNoFollow(String path);
  LinuxStatResult statFd(int fd);
  int fchmod(int fd, int mode);
  void closeFd(int fd);
}

final _libc = DynamicLibrary.open('libc.so.6');
final _geteuid = _libc.lookupFunction<Uint32 Function(), int Function()>(
  'geteuid',
);
final _umask = _libc.lookupFunction<Uint32 Function(Uint32), int Function(int)>(
  'umask',
);
final _mkdir = _libc
    .lookupFunction<
      Int32 Function(Pointer<Utf8>, Uint32),
      int Function(Pointer<Utf8>, int)
    >('mkdir');
final _open = _libc
    .lookupFunction<
      Int32 Function(Pointer<Utf8>, Int32, VarArgs<(Uint32,)>),
      int Function(Pointer<Utf8>, int, int)
    >('open');
final _close = _libc.lookupFunction<Int32 Function(Int32), int Function(int)>(
  'close',
);
final _fchmod = _libc
    .lookupFunction<Int32 Function(Int32, Uint32), int Function(int, int)>(
      'fchmod',
    );
final _statx = _libc
    .lookupFunction<
      Int32 Function(Int32, Pointer<Utf8>, Int32, Uint32, Pointer<Uint8>),
      int Function(int, Pointer<Utf8>, int, int, Pointer<Uint8>)
    >('statx');
final _errno = _libc
    .lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
      '__errno_location',
    );

int? _openDirectoryFlags() => switch (Abi.current()) {
  Abi.linuxX64 || Abi.linuxIA32 || Abi.linuxRiscv64 =>
    _oRdonly | 0x10000 | 0x20000 | _oCloexec,
  Abi.linuxArm64 || Abi.linuxArm => _oRdonly | 0x4000 | 0x8000 | _oCloexec,
  _ => null,
};

final class PosixLinuxDirectoryOps implements LinuxDirectoryOps {
  const PosixLinuxDirectoryOps();

  @override
  bool get isSupported => Platform.isLinux && _openDirectoryFlags() != null;

  @override
  int getEffectiveUid() => _geteuid();

  @override
  int setUmask(int mask) => _umask(mask);

  @override
  LinuxStatResult statNoFollow(String path) =>
      _statxCall(_atFdcwd, path, _atSymlinkNofollow);

  @override
  String? resolveRealPath(String path) {
    try {
      return Directory(path).resolveSymbolicLinksSync();
    } on FileSystemException {
      return null;
    }
  }

  @override
  int createDirectory(String path, int mode) => using((arena) {
    final pathPtr = path.toNativeUtf8(allocator: arena);
    if (_mkdir(pathPtr, mode) == 0) return 0;
    return _errno().value;
  });

  @override
  LinuxOpenResult openDirectoryNoFollow(String path) {
    final flags = _openDirectoryFlags();
    if (flags == null) {
      return const LinuxOpenResult(errno: _eio);
    }
    return using((arena) {
      final pathPtr = path.toNativeUtf8(allocator: arena);
      final errno = _errno();
      while (true) {
        final fd = _open(pathPtr, flags, 0);
        if (fd >= 0) return LinuxOpenResult(fd: fd);
        final error = errno.value;
        if (error == _eintr) continue;
        return LinuxOpenResult(errno: error);
      }
    });
  }

  @override
  LinuxStatResult statFd(int fd) => _statxCall(fd, '', _atEmptyPath);

  @override
  int fchmod(int fd, int mode) {
    final errno = _errno();
    while (true) {
      if (_fchmod(fd, mode) == 0) return 0;
      final error = errno.value;
      if (error == _eintr) continue;
      return error;
    }
  }

  @override
  void closeFd(int fd) {
    _close(fd);
  }

  LinuxStatResult _statxCall(int dirFd, String path, int flags) =>
      using((arena) {
        final pathPtr = path.toNativeUtf8(allocator: arena);
        final buffer = arena<Uint8>(_statxSize);
        final errno = _errno();
        if (_statx(dirFd, pathPtr, flags, _statxBasicMask, buffer) != 0) {
          return LinuxStatResult(errno: errno.value);
        }
        final bytes = buffer.asTypedList(_statxSize);
        final view = ByteData.sublistView(bytes);
        final mask = view.getUint32(_statxMaskOffset, Endian.host);
        if ((mask & _statxBasicMask) != _statxBasicMask) {
          return const LinuxStatResult(errno: _eio);
        }
        return LinuxStatResult(
          stat: LinuxPathStat(
            uid: view.getUint32(_statxUidOffset, Endian.host),
            mode: view.getUint16(_statxModeOffset, Endian.host),
          ),
        );
      });
}

/// Ensures [path] is a private `0700` directory owned by the current effective
/// user under trusted ancestors, without following a trailing symlink.
LinuxDataDirectoryResult prepareLinuxDataDirectory(
  String path, {
  LinuxDirectoryOps ops = const PosixLinuxDirectoryOps(),
}) {
  if (!ops.isSupported) {
    return LinuxDataDirectoryResult(
      path: path,
      protection: LinuxDataDirectoryProtection.unsupportedPlatform,
      detail: 'POSIX Linux directory protection is unavailable.',
    );
  }
  if (path.isEmpty || !p.posix.isAbsolute(path)) {
    return LinuxDataDirectoryResult(
      path: path,
      protection: LinuxDataDirectoryProtection.notADirectoryOrSymlink,
      detail: 'Linux data directory path must be absolute.',
    );
  }
  final normalized = p.posix.normalize(path);
  final parent = p.posix.dirname(normalized);
  if (normalized == parent) {
    return LinuxDataDirectoryResult(
      path: normalized,
      protection: LinuxDataDirectoryProtection.untrustedParent,
      detail: 'Refusing to use filesystem root as the data directory.',
    );
  }

  final euid = ops.getEffectiveUid();
  final parentFailure = _ensureTrustedParentChain(
    normalized,
    parent,
    euid,
    ops,
  );
  if (parentFailure != null) {
    return parentFailure;
  }

  var openResult = ops.openDirectoryNoFollow(normalized);
  if (openResult.fd == null && openResult.errno == _enoent) {
    final createError = ops.createDirectory(normalized, _privateDirectoryMode);
    if (createError != 0 && createError != _eexist) {
      final protection = createError == _enotdir || createError == _eloop
          ? LinuxDataDirectoryProtection.notADirectoryOrSymlink
          : LinuxDataDirectoryProtection.permissionFailed;
      return LinuxDataDirectoryResult(
        path: normalized,
        protection: protection,
        detail:
            'Unable to create Linux data directory (errno=$createError).',
      );
    }
    openResult = ops.openDirectoryNoFollow(normalized);
  }

  final fd = openResult.fd;
  if (fd == null) {
    final error = openResult.errno;
    final protection = error == _eloop || error == _enotdir
        ? LinuxDataDirectoryProtection.notADirectoryOrSymlink
        : LinuxDataDirectoryProtection.permissionFailed;
    return LinuxDataDirectoryResult(
      path: normalized,
      protection: protection,
      detail:
          'Unable to open Linux data directory without following symlinks '
          '(errno=${error ?? -1}).',
    );
  }

  try {
    final initial = ops.statFd(fd).stat;
    if (initial == null) {
      return LinuxDataDirectoryResult(
        path: normalized,
        protection: LinuxDataDirectoryProtection.permissionFailed,
        detail: 'Unable to inspect opened Linux data directory.',
      );
    }
    if (!initial.isDirectory) {
      return LinuxDataDirectoryResult(
        path: normalized,
        protection: LinuxDataDirectoryProtection.notADirectoryOrSymlink,
        detail: 'Linux data path is not a directory.',
      );
    }
    if (initial.uid != euid) {
      return LinuxDataDirectoryResult(
        path: normalized,
        protection: LinuxDataDirectoryProtection.wrongOwner,
        detail:
            'Linux data directory is owned by uid ${initial.uid}, '
            'expected $euid.',
      );
    }
    if (initial.permissionBits != _privateDirectoryMode) {
      final chmodError = ops.fchmod(fd, _privateDirectoryMode);
      if (chmodError != 0) {
        return LinuxDataDirectoryResult(
          path: normalized,
          protection: LinuxDataDirectoryProtection.permissionFailed,
          detail:
              'fchmod(0700) failed on Linux data directory '
              '(errno=$chmodError).',
        );
      }
      final verified = ops.statFd(fd).stat;
      if (verified == null ||
          !verified.isDirectory ||
          verified.uid != euid ||
          verified.permissionBits != _privateDirectoryMode) {
        final mode = verified == null
            ? 'unknown'
            : verified.permissionBits.toRadixString(8).padLeft(4, '0');
        return LinuxDataDirectoryResult(
          path: normalized,
          protection: LinuxDataDirectoryProtection.permissionFailed,
          detail:
              'Linux data directory permissions remained $mode after '
              'fchmod(0700).',
        );
      }
    }
    return LinuxDataDirectoryResult(
      path: normalized,
      protection: LinuxDataDirectoryProtection.protected,
    );
  } finally {
    ops.closeFd(fd);
  }
}

LinuxDataDirectoryResult? _ensureTrustedParentChain(
  String targetPath,
  String parentPath,
  int euid,
  LinuxDirectoryOps ops,
) {
  for (final ancestor in _ancestorsOf(parentPath)) {
    var statResult = ops.statNoFollow(ancestor);
    if (statResult.stat == null) {
      if (statResult.errno != _enoent) {
        final protection =
            statResult.errno == _enotdir || statResult.errno == _eloop
            ? LinuxDataDirectoryProtection.notADirectoryOrSymlink
            : LinuxDataDirectoryProtection.permissionFailed;
        return LinuxDataDirectoryResult(
          path: targetPath,
          protection: protection,
          detail:
              'Unable to inspect ancestor directory $ancestor '
              '(errno=${statResult.errno ?? -1}).',
        );
      }
      final createError = ops.createDirectory(ancestor, _privateDirectoryMode);
      if (createError != 0 && createError != _eexist) {
        return LinuxDataDirectoryResult(
          path: targetPath,
          protection: LinuxDataDirectoryProtection.permissionFailed,
          detail:
              'Unable to create ancestor directory $ancestor '
              '(errno=$createError).',
        );
      }
      statResult = ops.statNoFollow(ancestor);
    }
    final stat = statResult.stat;
    if (stat == null) {
      return LinuxDataDirectoryResult(
        path: targetPath,
        protection: LinuxDataDirectoryProtection.permissionFailed,
        detail: 'Unable to verify ancestor directory $ancestor.',
      );
    }
    if (stat.isSymlink) {
      if (stat.uid != euid && stat.uid != 0) {
        return LinuxDataDirectoryResult(
          path: targetPath,
          protection: LinuxDataDirectoryProtection.untrustedParent,
          detail:
              'Ancestor symlink $ancestor is owned by uid ${stat.uid}, '
              'expected $euid or 0.',
        );
      }
      final resolved = ops.resolveRealPath(ancestor);
      if (resolved == null) {
        return LinuxDataDirectoryResult(
          path: targetPath,
          protection: LinuxDataDirectoryProtection.untrustedParent,
          detail: 'Unable to resolve ancestor symlink $ancestor.',
        );
      }
      final resolvedFailure = _verifyExistingAncestors(
        targetPath,
        p.posix.normalize(resolved),
        euid,
        ops,
      );
      if (resolvedFailure != null) {
        return resolvedFailure;
      }
      continue;
    }
    if (!stat.isDirectory) {
      return LinuxDataDirectoryResult(
        path: targetPath,
        protection: LinuxDataDirectoryProtection.notADirectoryOrSymlink,
        detail: 'Ancestor path $ancestor is not a directory.',
      );
    }
    if (!_isTrustedAncestorDir(stat, euid)) {
      final mode = stat.permissionBits.toRadixString(8).padLeft(4, '0');
      return LinuxDataDirectoryResult(
        path: targetPath,
        protection: LinuxDataDirectoryProtection.untrustedParent,
        detail:
            'Ancestor directory $ancestor has untrusted owner ${stat.uid} '
            'or mode $mode.',
      );
    }
  }

  final resolvedParent = ops.resolveRealPath(parentPath);
  if (resolvedParent == null) {
    return LinuxDataDirectoryResult(
      path: targetPath,
      protection: LinuxDataDirectoryProtection.untrustedParent,
      detail: 'Unable to resolve canonical parent directory $parentPath.',
    );
  }
  final normalizedResolved = p.posix.normalize(resolvedParent);
  if (normalizedResolved != parentPath) {
    return _verifyExistingAncestors(targetPath, normalizedResolved, euid, ops);
  }
  return null;
}

LinuxDataDirectoryResult? _verifyExistingAncestors(
  String targetPath,
  String canonicalPath,
  int euid,
  LinuxDirectoryOps ops,
) {
  for (final ancestor in _ancestorsOf(canonicalPath)) {
    final stat = ops.statNoFollow(ancestor).stat;
    if (stat == null ||
        !stat.isDirectory ||
        !_isTrustedAncestorDir(stat, euid)) {
      return LinuxDataDirectoryResult(
        path: targetPath,
        protection: LinuxDataDirectoryProtection.untrustedParent,
        detail: 'Resolved ancestor directory $ancestor is untrusted.',
      );
    }
  }
  return null;
}

bool _isTrustedAncestorDir(LinuxPathStat stat, int euid) {
  final mode = stat.permissionBits;
  final worldWritable = (mode & _worldWritableBit) != 0;
  final sticky = (mode & _stickyBit) != 0;
  if (worldWritable && !sticky) {
    return false;
  }
  if (stat.uid == euid || stat.uid == 0) {
    return true;
  }
  // Rootless Linux user namespaces map host root on sticky /tmp to
  // overflowuid (65534). Other foreign owners can still rename entries inside
  // directories they own.
  return stat.uid == _overflowUid && sticky && worldWritable;
}

List<String> _ancestorsOf(String path) {
  final normalized = p.posix.normalize(path);
  final parts = p.posix.split(normalized);
  if (parts.isEmpty) return const [];
  final ancestors = <String>[];
  var current = parts.first;
  ancestors.add(current);
  for (var i = 1; i < parts.length; i++) {
    current = p.posix.join(current, parts[i]);
    ancestors.add(current);
  }
  return ancestors;
}
