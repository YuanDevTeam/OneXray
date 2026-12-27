import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/network/client.dart';
import 'package:onexray/core/network/https_connector.dart';
import 'package:package_info_plus/package_info_plus.dart';

final class _FakeSocket extends Fake implements Socket {
  _FakeSocket(this.label);

  final String label;
  bool destroyed = false;

  @override
  void destroy() {
    destroyed = true;
  }

  @override
  String toString() => '_FakeSocket($label, destroyed: $destroyed)';
}

final class _FakeSecureSocket extends Fake implements SecureSocket {
  _FakeSecureSocket(this.label);

  final String label;
  bool destroyed = false;

  @override
  void destroy() {
    destroyed = true;
  }

  @override
  String toString() => '_FakeSecureSocket($label, destroyed: $destroyed)';
}

ConnectionTask<Socket> _pendingTcpTask({
  required Completer<Socket> completer,
  void Function()? onCancel,
}) {
  return ConnectionTask.fromSocket(completer.future, () {
    onCancel?.call();
    if (!completer.isCompleted) {
      completer.completeError(
        const SocketException('Connection attempt cancelled'),
      );
    }
  });
}

void main() {
  setUpAll(() {
    PackageInfo.setMockInitialValues(
      appName: 'OneXray',
      packageName: 'net.yuandev.onexray',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
  });

  group('HttpsFallbackConnector dual-stack ordering and resolution delay', () {
    test(
      'interleaves IPv6 and IPv4 candidates preferring IPv6 first',
      () async {
        final attempts = <String>[];
        final tlsHosts = <String>[];
        final rawSockets = <String, _FakeSocket>{};

        final connector = HttpsFallbackConnector(
          resolutionDelay: const Duration(milliseconds: 50),
          attemptDelay: const Duration(milliseconds: 250),
          lookup: (host, {type = InternetAddressType.any}) async {
            expect(host, 'sub.example.test');
            if (type == InternetAddressType.IPv6) {
              return [
                InternetAddress('2001:db8::1'),
                InternetAddress('2001:db8::2'),
              ];
            }
            return [
              InternetAddress('198.51.100.1'),
              InternetAddress('198.51.100.2'),
            ];
          },
          startTcpConnect: (address, port) async {
            expect(port, 443);
            attempts.add(address.address);
            final raw = _FakeSocket(address.address);
            rawSockets[address.address] = raw;
            return ConnectionTask.fromSocket(Future.value(raw), () {});
          },
          upgradeTls: (socket, {required host}) async {
            tlsHosts.add(host);
            final fake = socket as _FakeSocket;
            if (fake.label == '198.51.100.2') {
              return _FakeSecureSocket(fake.label);
            }
            throw const HandshakeException(
              'Connection terminated during handshake',
            );
          },
        );

        final task = await connector.connect(
          Uri.parse('https://sub.example.test/sub'),
          null,
          null,
        );
        final winner = await task.socket as _FakeSecureSocket;

        expect(winner.label, '198.51.100.2');
        expect(winner.destroyed, isFalse);
        expect(attempts, [
          '2001:db8::1',
          '198.51.100.1',
          '2001:db8::2',
          '198.51.100.2',
        ]);
        expect(tlsHosts, everyElement('sub.example.test'));
        expect(rawSockets['2001:db8::1']!.destroyed, isTrue);
        expect(rawSockets['198.51.100.1']!.destroyed, isTrue);
        expect(rawSockets['2001:db8::2']!.destroyed, isTrue);
        expect(rawSockets['198.51.100.2']!.destroyed, isFalse);
      },
    );

    test(
      'holds IPv4 briefly so IPv6 arriving within resolutionDelay goes first',
      () async {
        final attempts = <String>[];
        final connector = HttpsFallbackConnector(
          resolutionDelay: const Duration(milliseconds: 120),
          attemptDelay: const Duration(milliseconds: 250),
          lookup: (host, {type = InternetAddressType.any}) async {
            if (type == InternetAddressType.IPv6) {
              await Future<void>.delayed(const Duration(milliseconds: 20));
              return [InternetAddress('2001:db8::1')];
            }
            return [InternetAddress('198.51.100.1')];
          },
          startTcpConnect: (address, port) async {
            attempts.add(address.address);
            return ConnectionTask.fromSocket(
              Future.value(_FakeSocket(address.address)),
              () {},
            );
          },
          upgradeTls: (socket, {required host}) async {
            return _FakeSecureSocket((socket as _FakeSocket).label);
          },
        );

        final task = await connector.connect(
          Uri.parse('https://sub.example.test/sub'),
          null,
          null,
        );
        final winner = await task.socket as _FakeSecureSocket;

        expect(winner.label, '2001:db8::1');
        expect(attempts, ['2001:db8::1']);
      },
    );

    test('starts IPv4 after resolutionDelay when AAAA stalls and uses late IPv6 on failure', () async {
      final attempts = <String>[];
      final ipv6Lookup = Completer<List<InternetAddress>>();

      final connector = HttpsFallbackConnector(
        resolutionDelay: const Duration(milliseconds: 30),
        attemptDelay: const Duration(milliseconds: 250),
        lookup: (host, {type = InternetAddressType.any}) {
          if (type == InternetAddressType.IPv6) {
            return ipv6Lookup.future;
          }
          return Future.value([InternetAddress('198.51.100.1')]);
        },
        startTcpConnect: (address, port) async {
          attempts.add(address.address);
          if (address.address == '198.51.100.1') {
            // Release IPv6 only after IPv4 has started and failed.
            Timer(const Duration(milliseconds: 20), () {
              if (!ipv6Lookup.isCompleted) {
                ipv6Lookup.complete([InternetAddress('2001:db8::1')]);
              }
            });
          }
          return ConnectionTask.fromSocket(
            Future.value(_FakeSocket(address.address)),
            () {},
          );
        },
        upgradeTls: (socket, {required host}) async {
          final fake = socket as _FakeSocket;
          if (fake.label == '198.51.100.1') {
            throw const SocketException('Connection reset by peer');
          }
          return _FakeSecureSocket(fake.label);
        },
      );

      final task = await connector.connect(
        Uri.parse('https://sub.example.test/sub'),
        null,
        null,
      );
      final winner = await task.socket as _FakeSecureSocket;

      expect(winner.label, '2001:db8::1');
      expect(attempts, ['198.51.100.1', '2001:db8::1']);
    });

    test('starts IPv4 immediately without waiting for resolutionDelay when IPv6 lookup fails fast', () async {
      final stopwatch = Stopwatch()..start();
      final connector = HttpsFallbackConnector(
        resolutionDelay: const Duration(milliseconds: 600),
        attemptDelay: const Duration(milliseconds: 250),
        lookup: (host, {type = InternetAddressType.any}) async {
          if (type == InternetAddressType.IPv6) {
            throw const SocketException('No AAAA records');
          }
          return [InternetAddress('198.51.100.1')];
        },
        startTcpConnect: (address, port) async {
          return ConnectionTask.fromSocket(
            Future.value(_FakeSocket(address.address)),
            () {},
          );
        },
        upgradeTls: (socket, {required host}) async {
          return _FakeSecureSocket((socket as _FakeSocket).label);
        },
      );

      final task = await connector.connect(
        Uri.parse('https://sub.example.test/sub'),
        null,
        null,
      );
      final winner = await task.socket as _FakeSecureSocket;
      stopwatch.stop();

      expect(winner.label, '198.51.100.1');
      expect(stopwatch.elapsedMilliseconds, lessThan(400));
    });
  });

  group('HttpsFallbackConnector fallback, staggering, and caps', () {
    test(
      'falls back immediately on TLS failure without waiting for attemptDelay',
      () async {
        final stopwatch = Stopwatch()..start();
        final attempts = <String>[];
        final connector = HttpsFallbackConnector(
          resolutionDelay: Duration.zero,
          attemptDelay: const Duration(milliseconds: 800),
          lookup: (host, {type = InternetAddressType.any}) async {
            if (type == InternetAddressType.IPv6) return const [];
            return [
              InternetAddress('198.51.100.1'),
              InternetAddress('198.51.100.2'),
            ];
          },
          startTcpConnect: (address, port) async {
            attempts.add(address.address);
            return ConnectionTask.fromSocket(
              Future.value(_FakeSocket(address.address)),
              () {},
            );
          },
          upgradeTls: (socket, {required host}) async {
            final fake = socket as _FakeSocket;
            if (fake.label == '198.51.100.1') {
              throw const HandshakeException(
                'Connection terminated during handshake',
              );
            }
            return _FakeSecureSocket(fake.label);
          },
        );

        final task = await connector.connect(
          Uri.parse('https://sub.example.test/sub'),
          null,
          null,
        );
        final winner = await task.socket as _FakeSecureSocket;
        stopwatch.stop();

        expect(winner.label, '198.51.100.2');
        expect(attempts, ['198.51.100.1', '198.51.100.2']);
        expect(stopwatch.elapsedMilliseconds, lessThan(400));
      },
    );

    test('staggers onto next candidate after attemptDelay when first TCP stalls and cancels loser', () async {
      final stalledTcp = Completer<Socket>();
      var stalledCancelled = false;
      final attempts = <String>[];

      final connector = HttpsFallbackConnector(
        resolutionDelay: Duration.zero,
        attemptDelay: const Duration(milliseconds: 40),
        lookup: (host, {type = InternetAddressType.any}) async {
          if (type == InternetAddressType.IPv6) {
            return [InternetAddress('2001:db8::1')];
          }
          return [InternetAddress('198.51.100.1')];
        },
        startTcpConnect: (address, port) async {
          attempts.add(address.address);
          if (address.address == '2001:db8::1') {
            return _pendingTcpTask(
              completer: stalledTcp,
              onCancel: () => stalledCancelled = true,
            );
          }
          return ConnectionTask.fromSocket(
            Future.value(_FakeSocket(address.address)),
            () {},
          );
        },
        upgradeTls: (socket, {required host}) async {
          return _FakeSecureSocket((socket as _FakeSocket).label);
        },
      );

      final task = await connector.connect(
        Uri.parse('https://sub.example.test/sub'),
        null,
        null,
      );
      final winner = await task.socket as _FakeSecureSocket;

      expect(winner.label, '198.51.100.1');
      expect(attempts, ['2001:db8::1', '198.51.100.1']);
      expect(stalledCancelled, isTrue);
    });

    test('staggers when first TLS stalls and destroys both stalled TCP and late TLS socket', () async {
      final stalledTls = Completer<Socket>();
      late _FakeSocket firstRaw;

      final connector = HttpsFallbackConnector(
        resolutionDelay: Duration.zero,
        attemptDelay: const Duration(milliseconds: 40),
        lookup: (host, {type = InternetAddressType.any}) async {
          if (type == InternetAddressType.IPv6) {
            return [InternetAddress('2001:db8::1')];
          }
          return [InternetAddress('198.51.100.1')];
        },
        startTcpConnect: (address, port) async {
          final raw = _FakeSocket(address.address);
          if (address.address == '2001:db8::1') {
            firstRaw = raw;
          }
          return ConnectionTask.fromSocket(Future.value(raw), () {});
        },
        upgradeTls: (socket, {required host}) {
          final fake = socket as _FakeSocket;
          if (fake.label == '2001:db8::1') {
            return stalledTls.future;
          }
          return Future.value(_FakeSecureSocket(fake.label));
        },
      );

      final task = await connector.connect(
        Uri.parse('https://sub.example.test/sub'),
        null,
        null,
      );
      final winner = await task.socket as _FakeSecureSocket;

      expect(winner.label, '198.51.100.1');
      expect(firstRaw.destroyed, isTrue);

      // If the losing TLS handshake still resolves after the winner completed,
      // the connector must destroy it immediately without leaking.
      final lateSecure = _FakeSecureSocket('2001:db8::1-late');
      stalledTls.complete(lateSecure);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(lateSecure.destroyed, isTrue);
    });

    test('does not cancel newer candidate stagger window when an older stalled attempt fails', () async {
      final firstTls = Completer<Socket>();
      final secondTls = Completer<Socket>();
      final attempts = <String>[];

      final connector = HttpsFallbackConnector(
        resolutionDelay: Duration.zero,
        attemptDelay: const Duration(milliseconds: 50),
        lookup: (host, {type = InternetAddressType.any}) async {
          if (type == InternetAddressType.IPv6) {
            return [
              InternetAddress('2001:db8::1'),
              InternetAddress('2001:db8::2'),
            ];
          }
          return [InternetAddress('198.51.100.1')];
        },
        startTcpConnect: (address, port) async {
          attempts.add(address.address);
          return ConnectionTask.fromSocket(
            Future.value(_FakeSocket(address.address)),
            () {},
          );
        },
        upgradeTls: (socket, {required host}) {
          final fake = socket as _FakeSocket;
          if (fake.label == '2001:db8::1') {
            return firstTls.future;
          }
          if (fake.label == '198.51.100.1') {
            // Fail the older attempt shortly after candidate 1 starts;
            // candidate 1 still wins cleanly before its own 50 ms window ends.
            Timer(const Duration(milliseconds: 10), () {
              if (!firstTls.isCompleted) {
                firstTls.completeError(
                  const HandshakeException('older attempt failed'),
                );
              }
            });
            Timer(const Duration(milliseconds: 25), () {
              if (!secondTls.isCompleted) {
                secondTls.complete(_FakeSecureSocket('198.51.100.1'));
              }
            });
            return secondTls.future;
          }
          return Future.value(_FakeSecureSocket(fake.label));
        },
      );

      final task = await connector.connect(
        Uri.parse('https://sub.example.test/sub'),
        null,
        null,
      );
      final winner = await task.socket as _FakeSecureSocket;

      expect(winner.label, '198.51.100.1');
      expect(attempts, ['2001:db8::1', '198.51.100.1']);
    });

    test(
      'deduplicates addresses and enforces per-family and total caps',
      () async {
        final attempts = <String>[];
        final connector = HttpsFallbackConnector(
          resolutionDelay: Duration.zero,
          attemptDelay: const Duration(milliseconds: 50),
          maxAddressesPerFamily: 4,
          maxTotalAddresses: 6,
          lookup: (host, {type = InternetAddressType.any}) async {
            if (type == InternetAddressType.IPv6) {
              return [
                InternetAddress('2001:db8::1'),
                InternetAddress('2001:db8::1'), // duplicate
                InternetAddress('2001:db8::2'),
                InternetAddress('2001:db8::3'),
                InternetAddress('2001:db8::4'),
                InternetAddress('2001:db8::5'), // over family cap
              ];
            }
            return [
              InternetAddress('198.51.100.1'),
              InternetAddress('198.51.100.1'), // duplicate
              InternetAddress('198.51.100.2'),
              InternetAddress('198.51.100.3'),
              InternetAddress('198.51.100.4'),
              InternetAddress('198.51.100.5'), // over family cap
            ];
          },
          startTcpConnect: (address, port) async {
            attempts.add(address.address);
            throw const SocketException('Connection refused');
          },
        );

        final task = await connector.connect(
          Uri.parse('https://sub.example.test/sub'),
          null,
          null,
        );
        await expectLater(task.socket, throwsA(isA<SocketException>()));

        expect(attempts, [
          '2001:db8::1',
          '198.51.100.1',
          '2001:db8::2',
          '198.51.100.2',
          '2001:db8::3',
          '198.51.100.3',
        ]);
        expect(attempts.toSet().length, attempts.length);
      },
    );
  });

  group('HttpsFallbackConnector error prioritization and cancellation', () {
    test(
      'prioritizes TLS handshake error over OS unreachable and DNS errors',
      () async {
        final connector = HttpsFallbackConnector(
          resolutionDelay: Duration.zero,
          attemptDelay: const Duration(milliseconds: 50),
          lookup: (host, {type = InternetAddressType.any}) async {
            if (type == InternetAddressType.IPv6) {
              return [InternetAddress('2001:db8::1')];
            }
            return [InternetAddress('198.51.100.1')];
          },
          startTcpConnect: (address, port) async {
            if (address.type == InternetAddressType.IPv6) {
              throw const SocketException(
                'Network is unreachable',
                osError: OSError('WSAENETUNREACH', 10051),
              );
            }
            return ConnectionTask.fromSocket(
              Future.value(_FakeSocket(address.address)),
              () {},
            );
          },
          upgradeTls: (socket, {required host}) async {
            throw const HandshakeException(
              'Connection terminated during handshake',
            );
          },
        );

        final task = await connector.connect(
          Uri.parse('https://sub.example.test/sub'),
          null,
          null,
        );
        await expectLater(
          task.socket,
          throwsA(
            isA<HandshakeException>().having(
              (e) => e.message,
              'message',
              contains('Connection terminated during handshake'),
            ),
          ),
        );
      },
    );

    test('prioritizes TCP peer error over OS unreachable when TLS is never reached', () async {
      final connector = HttpsFallbackConnector(
        resolutionDelay: Duration.zero,
        attemptDelay: const Duration(milliseconds: 50),
        lookup: (host, {type = InternetAddressType.any}) async {
          if (type == InternetAddressType.IPv6) {
            return [InternetAddress('2001:db8::1')];
          }
          return [InternetAddress('198.51.100.1')];
        },
        startTcpConnect: (address, port) async {
          if (address.type == InternetAddressType.IPv6) {
            throw const SocketException(
              'Network is unreachable',
              osError: OSError('ENETUNREACH', 101),
            );
          }
          throw const SocketException(
            'Connection refused',
            osError: OSError('ECONNREFUSED', 111),
          );
        },
      );

      final task = await connector.connect(
        Uri.parse('https://sub.example.test/sub'),
        null,
        null,
      );
      await expectLater(
        task.socket,
        throwsA(
          isA<SocketException>().having(
            (e) => e.message,
            'message',
            contains('Connection refused'),
          ),
        ),
      );
    });

    test('surfaces DNS SocketException when both lookups fail', () async {
      final connector = HttpsFallbackConnector(
        lookup: (host, {type = InternetAddressType.any}) async {
          throw SocketException('Failed host lookup: $host');
        },
      );

      final task = await connector.connect(
        Uri.parse('https://missing.example.test/sub'),
        null,
        null,
      );
      await expectLater(
        task.socket,
        throwsA(
          isA<SocketException>().having(
            (e) => e.message,
            'message',
            contains('Failed host lookup'),
          ),
        ),
      );
    });

    test(
      'cancels pending dual-stack TCP and TLS attempts cleanly on task.cancel',
      () async {
        final firstTls = Completer<Socket>();
        final secondTcp = Completer<Socket>();
        final firstRaw = _FakeSocket('2001:db8::1');
        var secondTcpCancelled = false;
        final secondStarted = Completer<void>();

        final connector = HttpsFallbackConnector(
          resolutionDelay: Duration.zero,
          attemptDelay: const Duration(milliseconds: 30),
          lookup: (host, {type = InternetAddressType.any}) async {
            if (type == InternetAddressType.IPv6) {
              return [InternetAddress('2001:db8::1')];
            }
            return [InternetAddress('198.51.100.1')];
          },
          startTcpConnect: (address, port) async {
            if (address.address == '2001:db8::1') {
              return ConnectionTask.fromSocket(Future.value(firstRaw), () {});
            }
            if (!secondStarted.isCompleted) {
              secondStarted.complete();
            }
            return _pendingTcpTask(
              completer: secondTcp,
              onCancel: () => secondTcpCancelled = true,
            );
          },
          upgradeTls: (socket, {required host}) => firstTls.future,
        );

        final task = await connector.connect(
          Uri.parse('https://sub.example.test/sub'),
          null,
          null,
        );
        final errorFuture = expectLater(
          task.socket,
          throwsA(
            isA<SocketException>().having(
              (e) => e.message,
              'message',
              'Connection attempt cancelled',
            ),
          ),
        );

        await secondStarted.future;
        task.cancel();
        await errorFuture;

        expect(firstRaw.destroyed, isTrue);
        expect(secondTcpCancelled, isTrue);

        // Late resolution after cancel must destroy the late socket quietly.
        final lateSecure = _FakeSecureSocket('late');
        firstTls.complete(lateSecure);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(lateSecure.destroyed, isTrue);
      },
    );

    test(
      'cancels single-address IP literal connection cleanly on task.cancel',
      () async {
        final tcpCompleter = Completer<Socket>();
        var tcpCancelled = false;
        final tcpStarted = Completer<void>();

        final connector = HttpsFallbackConnector(
          lookup: (host, {type = InternetAddressType.any}) =>
              throw StateError('DNS lookup must not run for IP literals'),
          startTcpConnect: (address, port) async {
            if (!tcpStarted.isCompleted) tcpStarted.complete();
            return _pendingTcpTask(
              completer: tcpCompleter,
              onCancel: () => tcpCancelled = true,
            );
          },
        );

        final task = await connector.connect(
          Uri.parse('https://127.0.0.1:443/sub'),
          null,
          null,
        );
        final errorFuture = expectLater(
          task.socket,
          throwsA(
            isA<SocketException>().having(
              (e) => e.message,
              'message',
              'Connection attempt cancelled',
            ),
          ),
        );

        await tcpStarted.future;
        task.cancel();
        await errorFuture;
        expect(tcpCancelled, isTrue);
      },
    );
  });

  group('HttpsFallbackConnector passthrough semantics', () {
    test(
      'connects plain TCP to proxy host when proxyHost and proxyPort are set',
      () async {
        final accepted = Completer<Socket>();
        final proxyServer = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(proxyServer.close);
        proxyServer.listen((client) {
          if (!accepted.isCompleted) accepted.complete(client);
        });

        final connector = HttpsFallbackConnector(
          lookup: (host, {type = InternetAddressType.any}) =>
              throw StateError('DNS lookup must not run for proxy connection'),
          upgradeTls: (socket, {required host}) =>
              throw StateError('TLS upgrade must not run for proxy connection'),
        );

        final task = await connector.connect(
          Uri.parse('https://sub.example.test/sub'),
          InternetAddress.loopbackIPv4.address,
          proxyServer.port,
        );
        final clientSocket = await task.socket;
        final serverSocket = await accepted.future;
        addTearDown(() {
          clientSocket.destroy();
          serverSocket.destroy();
        });

        expect(clientSocket, isNot(isA<SecureSocket>()));
        expect(clientSocket.remotePort, proxyServer.port);
      },
    );

    test(
      'connects plain TCP for non-HTTPS schemes without TLS upgrade',
      () async {
        final accepted = Completer<Socket>();
        final plainServer = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(plainServer.close);
        plainServer.listen((client) {
          if (!accepted.isCompleted) accepted.complete(client);
        });

        final connector = HttpsFallbackConnector(
          lookup: (host, {type = InternetAddressType.any}) =>
              throw StateError('DNS lookup must not run for plain HTTP'),
          upgradeTls: (socket, {required host}) =>
              throw StateError('TLS upgrade must not run for plain HTTP'),
        );

        final task = await connector.connect(
          Uri.parse('http://127.0.0.1:${plainServer.port}/sub'),
          null,
          null,
        );
        final clientSocket = await task.socket;
        final serverSocket = await accepted.future;
        addTearDown(() {
          clientSocket.destroy();
          serverSocket.destroy();
        });

        expect(clientSocket, isNot(isA<SecureSocket>()));
        expect(clientSocket.remotePort, plainServer.port);
      },
    );

    test(
      'skips DNS lookup for IPv4 and bracketed IPv6 literal HTTPS URLs',
      () async {
        final dialed = <(InternetAddress, int)>[];
        final tlsHosts = <String>[];

        final connector = HttpsFallbackConnector(
          lookup: (host, {type = InternetAddressType.any}) =>
              throw StateError('DNS lookup must not run for IP literals'),
          startTcpConnect: (address, port) async {
            dialed.add((address, port));
            return ConnectionTask.fromSocket(
              Future.value(_FakeSocket(address.address)),
              () {},
            );
          },
          upgradeTls: (socket, {required host}) async {
            tlsHosts.add(host);
            return _FakeSecureSocket(host);
          },
        );

        final v4Task = await connector.connect(
          Uri.parse('https://127.0.0.1:8443/sub'),
          null,
          null,
        );
        await v4Task.socket;

        final v6Task = await connector.connect(
          Uri.parse('https://[::1]/sub'),
          null,
          null,
        );
        await v6Task.socket;

        expect(dialed, [
          (InternetAddress('127.0.0.1'), 8443),
          (InternetAddress('::1'), 443),
        ]);
        expect(tlsHosts, ['127.0.0.1', '::1']);
      },
    );
  });

  group('NetClient HTTPS fallback integration (Issue #356)', () {
    test('recovers transparently when first address resets after real TLS ClientHello', () async {
      final clientHelloBytes = Completer<List<int>>();
      final resetServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(resetServer.close);
      resetServer.listen((client) {
        client.listen((chunk) {
          if (!clientHelloBytes.isCompleted) {
            clientHelloBytes.complete(List<int>.from(chunk));
          }
          // Simulate a middlebox / edge reset right after ClientHello.
          client.destroy();
        }, onError: (_, _) {});
      });

      final healthyServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => healthyServer.close(force: true));
      String? receivedHostHeader;
      healthyServer.listen((request) async {
        receivedHostHeader = request.headers.value(HttpHeaders.hostHeader);
        request.response.statusCode = HttpStatus.ok;
        request.response.write('vless://recovered-via-fallback');
        await request.response.close();
      });

      final attemptedAddresses = <String>[];
      final tlsHosts = <String>[];
      final connector = HttpsFallbackConnector(
        resolutionDelay: Duration.zero,
        attemptDelay: const Duration(milliseconds: 250),
        lookup: (host, {type = InternetAddressType.any}) async {
          expect(host, 'sub.example.test');
          if (type == InternetAddressType.IPv6) {
            return [InternetAddress('2001:db8::1')];
          }
          return [InternetAddress('198.51.100.1')];
        },
        startTcpConnect: (address, port) {
          attemptedAddresses.add(address.address);
          final targetPort = address.address == '2001:db8::1'
              ? resetServer.port
              : healthyServer.port;
          return Socket.startConnect(InternetAddress.loopbackIPv4, targetPort);
        },
        upgradeTls: (socket, {required host}) async {
          tlsHosts.add(host);
          if (socket.remotePort == resetServer.port) {
            // Exercise real Dart/BoringSSL TLS ClientHello + reset failure.
            return SecureSocket.secure(socket, host: host);
          }
          return socket;
        },
      );

      final client = NetClient.forTesting(
        Dio(BaseOptions(connectTimeout: const Duration(seconds: 5))),
        httpsConnector: connector,
      );
      addTearDown(client.disposeForTesting);

      final response = await client.getTextResponse(
        'https://sub.example.test/sub',
        httpsOnly: true,
      );

      expect(response.statusCode, HttpStatus.ok);
      expect(response.data, 'vless://recovered-via-fallback');
      expect(attemptedAddresses, ['2001:db8::1', '198.51.100.1']);
      expect(tlsHosts, ['sub.example.test', 'sub.example.test']);
      expect(receivedHostHeader, 'sub.example.test');

      final rawHello = await clientHelloBytes.future;
      // TLS record header: ContentType.handshake (0x16), legacy version 0x03.
      expect(rawHello.length, greaterThan(5));
      expect(rawHello[0], 0x16);
      expect(rawHello[1], 0x03);
      expect(String.fromCharCodes(rawHello), contains('sub.example.test'));
    });

    test('surfaces real TLS handshake failure when every resolved address resets after ClientHello', () async {
      var resetHits = 0;
      final resetServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(resetServer.close);
      resetServer.listen((client) {
        resetHits++;
        client.listen((_) => client.destroy(), onError: (_, _) {});
      });

      final connector = HttpsFallbackConnector(
        resolutionDelay: Duration.zero,
        attemptDelay: const Duration(milliseconds: 250),
        lookup: (host, {type = InternetAddressType.any}) async {
          if (type == InternetAddressType.IPv6) return const [];
          return [
            InternetAddress('198.51.100.1'),
            InternetAddress('198.51.100.2'),
          ];
        },
        startTcpConnect: (address, port) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, resetServer.port),
        upgradeTls: (socket, {required host}) =>
            SecureSocket.secure(socket, host: host),
      );

      final client = NetClient.forTesting(
        Dio(BaseOptions(connectTimeout: const Duration(seconds: 5))),
        httpsConnector: connector,
      );
      addTearDown(client.disposeForTesting);

      await expectLater(
        client.getTextResponse('https://sub.example.test/sub', httpsOnly: true),
        throwsA(
          isA<DioException>().having(
            (e) => e.error,
            'error',
            anyOf(isA<HandshakeException>(), isA<SocketException>()),
          ),
        ),
      );
      expect(resetHits, 2);
    });

    test('preserves active local proxy routing for HTTP and HTTPS CONNECT without direct lookup', () async {
      final proxyServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => proxyServer.close(force: true));
      proxyServer.listen((request) async {
        request.response.write('via-proxy');
        await request.response.close();
      });

      final activePort = ValueNotifier<int?>(proxyServer.port);
      final connector = HttpsFallbackConnector(
        lookup: (host, {type = InternetAddressType.any}) =>
            throw StateError('Direct DNS lookup must not run while proxying'),
        upgradeTls: (socket, {required host}) =>
            throw StateError('Direct TLS upgrade must not run while proxying'),
      );
      final client = NetClient.forTesting(
        Dio(BaseOptions(connectTimeout: const Duration(seconds: 2))),
        activeProxyPort: activePort,
        httpsConnector: connector,
      );
      addTearDown(() {
        client.disposeForTesting();
        activePort.dispose();
      });

      expect(await client.getText('http://sub.example.test/sub'), 'via-proxy');

      // Verify HTTPS requests also open a plain TCP tunnel to the proxy and
      // issue HTTP CONNECT instead of running direct lookup or upgradeTls.
      final connectRequest = Completer<String>();
      final connectProxy = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(connectProxy.close);
      connectProxy.listen((socket) {
        socket.listen((chunk) {
          if (!connectRequest.isCompleted) {
            connectRequest.complete(String.fromCharCodes(chunk));
          }
          socket.write('HTTP/1.1 502 Bad Gateway\r\n\r\n');
          socket.destroy();
        }, onError: (_, _) {});
      });

      activePort.value = connectProxy.port;
      await expectLater(
        client.getTextResponse('https://sub.example.test/sub', httpsOnly: true),
        throwsA(isA<DioException>()),
      );
      expect(
        await connectRequest.future,
        startsWith('CONNECT sub.example.test:443 HTTP/1.1'),
      );
    });
  });
}
