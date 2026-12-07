import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/service/connect/platform_requirements.dart';

import '../../support/test_directory.dart';

void main() {
  const core = '/opt/OneXray/OneXrayCore';
  const output = '$core cap_net_admin,cap_net_raw=eip';

  test('the command name is used when PATH resolves it', () async {
    final commands = <String>[];
    final result = await runGetcap(core, (command, arguments) async {
      commands.add(command);
      expect(arguments, [core]);
      return ProcessResult(1, 0, output, '');
    });

    expect(result.stdout, output);
    expect(commands, ['getcap']);
  });

  test('an unresolved command name falls back to known locations', () async {
    final commands = <String>[];
    final result = await runGetcap(core, (command, arguments) async {
      commands.add(command);
      if (command == 'getcap') throw _notFound(command, arguments);
      return ProcessResult(1, 0, output, '');
    });

    expect(result.stdout, output);
    expect(commands, ['getcap', '/usr/sbin/getcap']);
  });

  test('sbin is tried when usr sbin has no getcap', () async {
    final commands = <String>[];
    final result = await runGetcap(core, (command, arguments) async {
      commands.add(command);
      if (command != '/sbin/getcap') throw _notFound(command, arguments);
      return ProcessResult(1, 0, output, '');
    });

    expect(result.stdout, output);
    expect(commands, ['getcap', '/usr/sbin/getcap', '/sbin/getcap']);
  });

  test('a PATH permission denial still tries known locations', () async {
    final commands = <String>[];
    final result = await runGetcap(core, (command, arguments) async {
      commands.add(command);
      if (command == 'getcap') throw _denied(command, arguments);
      return ProcessResult(1, 0, output, '');
    });

    expect(result.stdout, output);
    expect(commands, ['getcap', '/usr/sbin/getcap']);
  });

  test('permission denied for an absolute getcap is not retried', () async {
    final commands = <String>[];
    final failure = _denied('/usr/sbin/getcap', [core]);
    await expectLater(
      runGetcap(core, (command, arguments) async {
        commands.add(command);
        if (command == 'getcap') throw _notFound(command, arguments);
        throw failure;
      }),
      throwsA(same(failure)),
    );
    expect(commands, ['getcap', '/usr/sbin/getcap']);
  });

  test('other process failures are not retried', () async {
    final commands = <String>[];
    const failure = ProcessException('getcap', [core], 'Input/output error', 5);
    await expectLater(
      runGetcap(core, (command, arguments) async {
        commands.add(command);
        throw failure;
      }),
      throwsA(same(failure)),
    );
    expect(commands, ['getcap']);
  });

  test('a missing getcap reports the unresolved command name', () async {
    final commands = <String>[];
    await expectLater(
      runGetcap(core, (command, arguments) async {
        commands.add(command);
        throw _notFound(command, arguments);
      }),
      throwsA(
        isA<ProcessException>().having(
          (error) => error.executable,
          'executable',
          'getcap',
        ),
      ),
    );
    expect(commands, ['getcap', '/usr/sbin/getcap', '/sbin/getcap']);
  });

  test(
    'missing and non-executable commands fail with ENOENT and EACCES',
    () async {
      final directory = await createTestDirectory('onexray-getcap-');
      addTearDown(() => directory.delete(recursive: true));
      final bin = directory.path;
      await File('$bin/onexray-getcap-probe').writeAsString('');

      final missing = await _lookupError('onexray-no-such-command', bin);
      final denied = await _lookupError('onexray-getcap-probe', bin);

      expect(missing.errorCode, 2);
      expect(denied.errorCode, 13);
    },
    skip: !Platform.isLinux,
  );
}

ProcessException _notFound(String executable, List<String> arguments) =>
    ProcessException(executable, arguments, 'No such file or directory', 2);

ProcessException _denied(String executable, List<String> arguments) =>
    ProcessException(executable, arguments, 'Permission denied', 13);

Future<ProcessException> _lookupError(String command, String bin) async {
  try {
    await Process.run(command, [], environment: {'PATH': bin});
    fail('$command unexpectedly started');
  } on ProcessException catch (error) {
    return error;
  }
}
