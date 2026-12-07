import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:onexray/core/pigeon/constants.dart';
import 'package:path/path.dart' as p;

/// Last dispatched probe for each backend. Runtime files stay out of backups.
class StartupProbeSessions {
  const StartupProbeSessions({this.directory});
  final Directory? directory;

  bool claim(String sessionId, {required bool proxy}) {
    final root = directory ?? Directory(VpnConstants.runDir);
    if (!root.isAbsolute) return false;
    root.createSync(recursive: true);
    final file = File(
      p.join(root.path, proxy ? 'proxy-startup-probe' : 'tun-startup-probe'),
    );
    final handle = file.openSync(mode: FileMode.append);
    try {
      // Another App may be attaching to the same tunnel. Closing releases the lock.
      handle.lockSync(FileLock.exclusive);
      final key = utf8.encode(sessionId);
      handle.setPositionSync(0);
      if (handle.lengthSync() == key.length &&
          listEquals(handle.readSync(key.length), key)) {
        return false;
      }
      handle.truncateSync(0);
      handle.setPositionSync(0);
      handle.writeFromSync(key);
      return true;
    } finally {
      handle.closeSync();
    }
  }
}
