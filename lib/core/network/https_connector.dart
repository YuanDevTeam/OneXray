import 'dart:async';
import 'dart:collection';
import 'dart:io';

typedef HostAddressLookup = Future<List<InternetAddress>> Function(
  String host, {
  InternetAddressType type,
});

typedef TcpConnectStarter = Future<ConnectionTask<Socket>> Function(
  InternetAddress address,
  int port,
);

typedef TlsSocketUpgrader = Future<Socket> Function(
  Socket socket, {
  required String host,
});

enum _AttemptErrorPriority { lookup, unreachable, tcp, tls }

Future<ConnectionTask<Socket>> _defaultStartTcpConnect(
  InternetAddress address,
  int port,
) => Socket.startConnect(address, port);

Future<SecureSocket> _defaultUpgradeTls(
  Socket socket, {
  required String host,
}) => SecureSocket.secure(socket, host: host);

/// Establishes direct HTTPS connections with RFC 8305 dual-stack interleaving
/// and full TCP + TLS handshake fallback across resolved AAAA/A addresses.
///
/// Dart's built-in [SecureSocket.startConnect] delays IPv6 lookups and stops
/// falling back once TCP connects, so an IPv4 middlebox reset after ClientHello
/// fails immediately even when another A or AAAA address works.
final class HttpsFallbackConnector {
  const HttpsFallbackConnector({
    this.lookup = InternetAddress.lookup,
    this.startTcpConnect = _defaultStartTcpConnect,
    this.upgradeTls = _defaultUpgradeTls,
    this.resolutionDelay = const Duration(milliseconds: 50),
    this.attemptDelay = const Duration(milliseconds: 250),
    this.maxAddressesPerFamily = 4,
    this.maxTotalAddresses = 8,
  });

  final HostAddressLookup lookup;
  final TcpConnectStarter startTcpConnect;
  final TlsSocketUpgrader upgradeTls;
  final Duration resolutionDelay;
  final Duration attemptDelay;
  final int maxAddressesPerFamily;
  final int maxTotalAddresses;

  Future<ConnectionTask<Socket>> connect(
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) {
    if (proxyHost != null && proxyPort != null) {
      return Socket.startConnect(proxyHost, proxyPort);
    }
    if (!uri.isScheme('https')) {
      final port = uri.hasPort && uri.port > 0
          ? uri.port
          : HttpClient.defaultHttpPort;
      return Socket.startConnect(uri.host, port);
    }
    final port = uri.hasPort && uri.port > 0
        ? uri.port
        : HttpClient.defaultHttpsPort;
    final host = _normalizeHost(uri.host);
    final literal = InternetAddress.tryParse(host);
    if (literal != null) {
      return Future.value(_connectSingleAddress(literal, port, host));
    }
    if (host.isEmpty) {
      return SecureSocket.startConnect(uri.host, port);
    }
    return Future.value(_connectDualStack(host, port));
  }

  ConnectionTask<Socket> _connectSingleAddress(
    InternetAddress address,
    int port,
    String host,
  ) {
    final result = Completer<Socket>();
    var cancelled = false;
    ConnectionTask<Socket>? tcpTask;
    Socket? tcpSocket;

    bool finished() => cancelled || result.isCompleted;

    void cancel() {
      if (finished()) return;
      cancelled = true;
      tcpTask?.cancel();
      tcpTask = null;
      final socket = tcpSocket;
      tcpSocket = null;
      if (socket != null) _destroyQuietly(socket);
      result.completeError(
        const SocketException('Connection attempt cancelled'),
      );
    }

    unawaited(() async {
      try {
        final task = await startTcpConnect(address, port);
        if (finished()) {
          task.cancel();
          unawaited(task.socket.then(_destroyQuietly, onError: (_, _) {}));
          return;
        }
        tcpTask = task;
        final raw = await task.socket;
        tcpTask = null;
        if (finished()) {
          _destroyQuietly(raw);
          return;
        }
        tcpSocket = raw;
        final secure = await upgradeTls(raw, host: host);
        tcpSocket = null;
        if (finished()) {
          _destroyQuietly(secure);
          return;
        }
        result.complete(secure);
      } catch (error, stackTrace) {
        tcpTask = null;
        final socket = tcpSocket;
        tcpSocket = null;
        if (socket != null) _destroyQuietly(socket);
        if (!finished()) {
          result.completeError(error, stackTrace);
        }
      }
    }());

    return ConnectionTask.fromSocket(result.future, cancel);
  }

  ConnectionTask<Socket> _connectDualStack(String host, int port) {
    final result = Completer<Socket>();
    var cancelled = false;
    var ipv6Done = false;
    var ipv4Done = false;
    var nextPreferIpv6 = true;
    var attemptedCount = 0;
    var activeAttempts = 0;
    var latestAttemptId = 0;

    final ipv6Queue = Queue<InternetAddress>();
    final ipv4Queue = Queue<InternetAddress>();
    final seen = <String>{};
    final activeTcpTasks = <ConnectionTask<Socket>>{};
    final activeTlsSockets = <Socket>{};

    Timer? resolutionTimer;
    Timer? attemptTimer;

    Object? bestError;
    StackTrace? bestStack;
    _AttemptErrorPriority? bestPriority;

    bool finished() => cancelled || result.isCompleted;

    void recordError(
      Object error,
      StackTrace stackTrace, {
      required _AttemptErrorPriority priority,
    }) {
      if (bestPriority == null || priority.index > bestPriority!.index) {
        bestPriority = priority;
        bestError = error;
        bestStack = stackTrace;
      }
    }

    void cleanupPending() {
      resolutionTimer?.cancel();
      resolutionTimer = null;
      attemptTimer?.cancel();
      attemptTimer = null;
      for (final task in activeTcpTasks.toList()) {
        task.cancel();
      }
      activeTcpTasks.clear();
      for (final socket in activeTlsSockets.toList()) {
        _destroyQuietly(socket);
      }
      activeTlsSockets.clear();
    }

    void completeWithWinner(Socket winner) {
      if (finished()) {
        _destroyQuietly(winner);
        return;
      }
      cleanupPending();
      result.complete(winner);
    }

    void cancel() {
      if (finished()) return;
      cancelled = true;
      cleanupPending();
      result.completeError(
        const SocketException('Connection attempt cancelled'),
      );
    }

    void enqueueFamily(
      List<InternetAddress> addresses,
      Queue<InternetAddress> target,
    ) {
      var added = 0;
      for (final address in addresses) {
        if (added >= maxAddressesPerFamily) break;
        final key = '${address.type.name}:${address.address}';
        if (seen.add(key)) {
          target.add(address);
          added++;
        }
      }
    }

    InternetAddress? takeNextAddress() {
      if (attemptedCount >= maxTotalAddresses) return null;
      if (nextPreferIpv6) {
        if (ipv6Queue.isNotEmpty) {
          nextPreferIpv6 = false;
          attemptedCount++;
          return ipv6Queue.removeFirst();
        }
        if (ipv4Queue.isNotEmpty) {
          nextPreferIpv6 = true;
          attemptedCount++;
          return ipv4Queue.removeFirst();
        }
      } else {
        if (ipv4Queue.isNotEmpty) {
          nextPreferIpv6 = true;
          attemptedCount++;
          return ipv4Queue.removeFirst();
        }
        if (ipv6Queue.isNotEmpty) {
          nextPreferIpv6 = false;
          attemptedCount++;
          return ipv6Queue.removeFirst();
        }
      }
      return null;
    }

    bool hasMoreCandidatePotential() =>
        attemptedCount < maxTotalAddresses &&
        (ipv6Queue.isNotEmpty ||
            ipv4Queue.isNotEmpty ||
            !ipv6Done ||
            !ipv4Done);

    late void Function() pump;

    Future<void> runAttempt(InternetAddress address, int attemptId) async {
      ConnectionTask<Socket>? tcpTask;
      Socket? tcpSocket;
      var reachedTls = false;
      try {
        tcpTask = await startTcpConnect(address, port);
        if (finished()) {
          tcpTask.cancel();
          unawaited(tcpTask.socket.then(_destroyQuietly, onError: (_, _) {}));
          return;
        }
        activeTcpTasks.add(tcpTask);
        tcpSocket = await tcpTask.socket;
        activeTcpTasks.remove(tcpTask);
        tcpTask = null;

        if (finished()) {
          _destroyQuietly(tcpSocket);
          tcpSocket = null;
          return;
        }

        reachedTls = true;
        activeTlsSockets.add(tcpSocket);
        final secure = await upgradeTls(tcpSocket, host: host);
        activeTlsSockets.remove(tcpSocket);
        tcpSocket = null;

        completeWithWinner(secure);
      } catch (error, stackTrace) {
        if (tcpTask != null) {
          activeTcpTasks.remove(tcpTask);
        }
        if (tcpSocket != null) {
          activeTlsSockets.remove(tcpSocket);
          _destroyQuietly(tcpSocket);
        }
        if (finished()) return;
        recordError(
          error,
          stackTrace,
          priority: _errorPriority(error, reachedTls: reachedTls),
        );
      } finally {
        activeAttempts--;
        if (!finished()) {
          if (activeAttempts == 0 || attemptId == latestAttemptId) {
            attemptTimer?.cancel();
            attemptTimer = null;
          }
          pump();
        }
      }
    }

    pump = () {
      if (finished() || resolutionTimer != null) return;
      if (attemptTimer == null) {
        final next = takeNextAddress();
        if (next != null) {
          activeAttempts++;
          final attemptId = ++latestAttemptId;
          unawaited(runAttempt(next, attemptId));
          if (hasMoreCandidatePotential()) {
            attemptTimer = Timer(attemptDelay, () {
              attemptTimer = null;
              pump();
            });
          }
          return;
        }
      }
      final exhausted =
          attemptedCount >= maxTotalAddresses ||
          (ipv6Done && ipv4Done && ipv6Queue.isEmpty && ipv4Queue.isEmpty);
      if (activeAttempts == 0 && exhausted) {
        cleanupPending();
        result.completeError(
          bestError ?? SocketException('Failed host lookup: \'$host\''),
          bestStack ?? StackTrace.current,
        );
      }
    };

    Future<void> runLookup(InternetAddressType type) async {
      try {
        final resolved = await lookup(host, type: type);
        if (finished()) return;
        if (type == InternetAddressType.IPv6) {
          enqueueFamily(resolved, ipv6Queue);
          ipv6Done = true;
          resolutionTimer?.cancel();
          resolutionTimer = null;
          pump();
        } else {
          enqueueFamily(resolved, ipv4Queue);
          ipv4Done = true;
          if (ipv6Done || resolutionDelay <= Duration.zero) {
            pump();
          } else if (ipv4Queue.isNotEmpty &&
              activeAttempts == 0 &&
              attemptTimer == null) {
            resolutionTimer ??= Timer(resolutionDelay, () {
              resolutionTimer = null;
              pump();
            });
          }
        }
      } catch (error, stackTrace) {
        if (finished()) return;
        recordError(error, stackTrace, priority: _AttemptErrorPriority.lookup);
        if (type == InternetAddressType.IPv6) {
          ipv6Done = true;
          resolutionTimer?.cancel();
          resolutionTimer = null;
          pump();
        } else {
          ipv4Done = true;
          if (ipv6Done) {
            pump();
          }
        }
      }
    }

    unawaited(runLookup(InternetAddressType.IPv6));
    unawaited(runLookup(InternetAddressType.IPv4));

    return ConnectionTask.fromSocket(result.future, cancel);
  }

  static String _normalizeHost(String host) {
    var normalized = host.trim();
    if (normalized.startsWith('[') && normalized.endsWith(']')) {
      normalized = normalized.substring(1, normalized.length - 1);
    }
    return normalized;
  }

  static _AttemptErrorPriority _errorPriority(
    Object error, {
    required bool reachedTls,
  }) {
    if (reachedTls || error is HandshakeException || error is TlsException) {
      return _AttemptErrorPriority.tls;
    }
    if (error is SocketException && _isUnreachableOsError(error.osError)) {
      return _AttemptErrorPriority.unreachable;
    }
    return _AttemptErrorPriority.tcp;
  }

  static bool _isUnreachableOsError(OSError? osError) {
    final code = osError?.errorCode;
    return switch (code) {
      // ENETUNREACH / EHOSTUNREACH / EAFNOSUPPORT across Linux, Apple, Windows.
      51 || 65 || 47 || 101 || 113 || 97 || 10051 || 10065 || 10047 => true,
      _ => false,
    };
  }

  static void _destroyQuietly(Socket socket) {
    try {
      socket.destroy();
    } catch (_) {}
  }
}
