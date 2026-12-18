import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/app_update/ed25519.dart';
import 'package:onexray/core/app_update/windows_installer.dart';
import 'package:onexray/core/ffi/windows/mode.dart';
import 'package:onexray/core/network/client.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/service/settings/app_update/service.dart';
import 'package:onexray/service/shared/event_bus/service.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const launcherChannel = MethodChannel('plugins.flutter.io/url_launcher');
  const editionChannel = BasicMessageChannel<Object?>(
    'dev.flutter.pigeon.onexray.BridgeHostApi.useSystemExtension',
    BridgeHostApi.pigeonChannelCodec,
  );
  const macosUpdaterSupportedChannel = BasicMessageChannel<Object?>(
    'dev.flutter.pigeon.onexray.MacOSAppUpdateHostApi.isSupported',
    MacOSAppUpdateHostApi.pigeonChannelCodec,
  );
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const releaseUrl =
      'https://github.com/YuanDevTeam/OneXray/releases/tag/v26.11.6';
  const appcastUrl =
      'https://github.com/YuanDevTeam/OneXray/releases/download/v26.11.6/appcast.xml';
  const windowsInstallerUrl =
      'https://github.com/YuanDevTeam/OneXray/releases/download/v26.11.6/OneXray-windows-amd64.exe';
  const appStoreUrl = 'https://apps.apple.com/us/app/onexray/id6745748773';
  const googlePlayUrl =
      'https://play.google.com/store/apps/details?id=net.yuandev.onexray';
  const microsoftStoreUrl = 'https://apps.microsoft.com/detail/9NJ0MVHW215D';

  // RFC 8032 test vector #1 public key + signature over fixturePayload.
  const testPublicKeyB64 = '11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=';
  const fixtureSigB64 =
      'kGc3qpM46oo8XAth7dNB92ZCVAte2D8rF6gVQStzPUw6hdC6JaTbXedOhH84o1yM5wnw6Dv93jWXkzShyTLMBQ==';
  const fixtureSha256 =
      '0cb3bcd5695759dcbf6f9e0f38d28598edfa3b448c99947f4c5713265cace785';
  final fixturePayload = Uint8List.fromList(
    utf8.encode('OneXray-Windows-Installer-Fixture-' * 6000),
  );

  String buildAppcast({
    String version = '26.11.6',
    String signature = fixtureSigB64,
    int? length,
  }) =>
      '''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>OneXray</title>
    <item>
      <title>OneXray $version</title>
      <sparkle:version>$version</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <enclosure
        url="$windowsInstallerUrl"
        length="${length ?? fixturePayload.length}"
        type="application/octet-stream"
        sparkle:os="windows-x64"
        sparkle:edSignature="$signature" />
    </item>
  </channel>
</rss>''';

  WindowsInstallerEnvironment makeWindowsEnv({
    required WindowsMode mode,
    required bool innoInstalled,
  }) {
    const dir = r'C:\Users\Test\AppData\Local\Programs\OneXray';
    return WindowsInstallerEnvironment(
      windowsMode: mode,
      resolvedExecutable: '$dir\\OneXray.exe',
      fileExists: (_) => innoInstalled,
      readInstallLocation: () => innoInstalled ? dir : null,
      abi: Abi.windowsX64,
    );
  }

  late _MockAdapter adapter;
  late NetClient client;
  late List<String> launched;
  late bool launchSucceeded;

  setUp(() async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    await SharedPreferencesAsync().clear();
    PackageInfo.setMockInitialValues(
      appName: 'OneXray',
      packageName: 'net.yuandev.onexray',
      version: '26.11.5',
      buildNumber: '1',
      buildSignature: '',
    );
    final bus = AppEventBus();
    addTearDown(bus.close);
    adapter = _MockAdapter(
      release: {
        'tag_name': 'v26.11.6',
        'body': 'Release notes from GitHub',
        'html_url': releaseUrl,
        'assets': [
          {'name': 'appcast.xml', 'browser_download_url': appcastUrl},
          {
            'name': 'OneXray-windows-amd64.exe',
            'browser_download_url': windowsInstallerUrl,
            'digest': 'sha256:$fixtureSha256',
          },
        ],
      },
      appcastXml: buildAppcast(),
      installerBytes: fixturePayload,
    );
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    client = NetClient.forTesting(dio);
    launched = [];
    launchSucceeded = true;
    messenger.setMockMethodCallHandler(launcherChannel, (call) async {
      expect(call.method, 'launch');
      launched.add((call.arguments as Map)['url'] as String);
      return launchSucceeded;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(launcherChannel, null),
    );
  });

  for (final (
        name,
        operatingSystem,
        systemExtension,
        macosUpdaterSupported,
        windowsMode,
        innoInstalled,
        edPublicKey,
        destination,
        url,
      )
      in [
        (
          'iOS',
          'ios',
          false,
          false,
          WindowsMode.exe,
          false,
          testPublicKeyB64,
          AppUpdateDestination.appStore,
          appStoreUrl,
        ),
        (
          'macOS ordinary edition (MAS)',
          'macos',
          false,
          true,
          WindowsMode.exe,
          false,
          testPublicKeyB64,
          AppUpdateDestination.appStore,
          appStoreUrl,
        ),
        (
          'macOS SE with Sparkle configured',
          'macos',
          true,
          true,
          WindowsMode.exe,
          false,
          testPublicKeyB64,
          AppUpdateDestination.inAppUpdate,
          releaseUrl,
        ),
        (
          'macOS SE fallback when Sparkle key is not configured',
          'macos',
          true,
          false,
          WindowsMode.exe,
          false,
          '',
          AppUpdateDestination.githubRelease,
          releaseUrl,
        ),
        (
          'Android',
          'android',
          false,
          false,
          WindowsMode.exe,
          false,
          testPublicKeyB64,
          AppUpdateDestination.googlePlay,
          googlePlayUrl,
        ),
        (
          'Windows MSIX',
          'windows',
          false,
          false,
          WindowsMode.msix,
          false,
          testPublicKeyB64,
          AppUpdateDestination.microsoftStore,
          microsoftStoreUrl,
        ),
        (
          'Windows portable ZIP (EXE mode without Inno)',
          'windows',
          false,
          false,
          WindowsMode.exe,
          false,
          testPublicKeyB64,
          AppUpdateDestination.githubRelease,
          releaseUrl,
        ),
        (
          'Windows Inno EXE with Ed25519 key configured',
          'windows',
          false,
          false,
          WindowsMode.exe,
          true,
          testPublicKeyB64,
          AppUpdateDestination.inAppUpdate,
          releaseUrl,
        ),
        (
          'Windows Inno EXE fails closed to GitHub when key is empty',
          'windows',
          false,
          false,
          WindowsMode.exe,
          true,
          '',
          AppUpdateDestination.githubRelease,
          releaseUrl,
        ),
        (
          'Linux',
          'linux',
          false,
          false,
          WindowsMode.exe,
          false,
          testPublicKeyB64,
          AppUpdateDestination.githubRelease,
          releaseUrl,
        ),
      ]) {
    test('$name resolves its expected update channel and target URL', () async {
      var editionChecks = 0;
      final service = AppUpdateService.forTesting(
        client: client,
        operatingSystem: operatingSystem,
        useSystemExtension: () async {
          editionChecks++;
          return systemExtension;
        },
        macosUpdaterSupported: () async => macosUpdaterSupported,
        windowsInstaller: makeWindowsEnv(
          mode: windowsMode,
          innoInstalled: innoInstalled,
        ),
        ed25519PublicKey: edPublicKey,
      );
      addTearDown(service.dispose);

      final result = await service.checkForUpdate();

      expect(result.status, AppUpdateCheckStatus.available);
      final info = result.updateInfo!;
      expect(info.currentVersion, '26.11.5');
      expect(info.latestVersion, '26.11.6');
      expect(info.releaseNotes, 'Release notes from GitHub');
      expect(info.releaseUri, Uri.parse(releaseUrl));
      expect(info.destination, destination);
      expect(info.updateUri, Uri.parse(url));
      expect(editionChecks, operatingSystem == 'macos' ? 1 : 0);
      expect(adapter.requests.single.method, 'GET');
      expect(
        adapter.requests.single.uri.toString(),
        'https://api.github.com/repos/YuanDevTeam/OneXray/releases/latest',
      );
      expect(launched, isEmpty);

      await service.openUpdate(info);
      expect(launched, [url]);
    });
  }

  for (final systemExtension in [false, true]) {
    test(
      'macOS native edition probe selects ${systemExtension ? 'inAppUpdate' : 'App Store'}',
      () async {
        var editionChecks = 0;
        messenger.setMockDecodedMessageHandler(editionChannel, (_) async {
          editionChecks++;
          return [systemExtension];
        });
        messenger.setMockDecodedMessageHandler(
          macosUpdaterSupportedChannel,
          (_) async => [true],
        );
        addTearDown(() {
          messenger.setMockDecodedMessageHandler(editionChannel, null);
          messenger.setMockDecodedMessageHandler(
            macosUpdaterSupportedChannel,
            null,
          );
        });
        final service = AppUpdateService.forTesting(
          client: client,
          operatingSystem: 'macos',
        );
        addTearDown(service.dispose);

        final result = await service.checkForUpdate();
        expect(result.status, AppUpdateCheckStatus.available);
        expect(editionChecks, 1);
        expect(
          result.updateInfo!.destination,
          systemExtension
              ? AppUpdateDestination.inAppUpdate
              : AppUpdateDestination.appStore,
        );
      },
      skip: !Platform.isMacOS,
    );
  }

  test(
    'an up-to-date version does not resolve or open an update target',
    () async {
      adapter.release['tag_name'] = 'v26.11.5';
      final service = AppUpdateService.forTesting(
        client: client,
        operatingSystem: 'macos',
        useSystemExtension: () async => throw StateError('No update to open'),
      );
      addTearDown(service.dispose);

      final result = await service.checkForUpdate();

      expect(result.status, AppUpdateCheckStatus.upToDate);
      expect(result.updateInfo, isNull);
      expect(launched, isEmpty);
    },
  );

  test('Windows Inno EXE downloads silently, verifies Ed25519, notifies once, disconnects Core and launches installer', () async {
    final updatesDir = await Directory.systemTemp.createTemp(
      'onexray_win_update_',
    );
    addTearDown(() => updatesDir.delete(recursive: true));
    // Pre-seed a stale older installer to confirm cleanup.
    final staleFile = File(
      '${updatesDir.path}/OneXray-26.11.4-windows-x64.exe',
    );
    await staleFile.writeAsBytes([1, 2, 3]);

    final events = <String>[];
    final notified = <String>[];
    String? launchedInstaller;

    final service = AppUpdateService.forTesting(
      client: client,
      operatingSystem: 'windows',
      windowsInstaller: makeWindowsEnv(
        mode: WindowsMode.exe,
        innoInstalled: true,
      ),
      ed25519PublicKey: testPublicKeyB64,
      updatesDirectoryProvider: () async => updatesDir,
      disconnectBeforeInstall: () async => events.add('disconnect'),
      isDisconnectedBeforeInstall: () async {
        events.add('checkDisconnected');
        return true;
      },
      launchWindowsInstaller: (path) async {
        events.add('launch');
        launchedInstaller = path;
      },
      exitForUpdate: () async => events.add('exit'),
      notifyReady: (version) async => notified.add(version),
    );
    addTearDown(service.dispose);

    final check = await service.checkForUpdate();
    expect(check.status, AppUpdateCheckStatus.available);
    final info = check.updateInfo!;
    expect(info.destination, AppUpdateDestination.inAppUpdate);

    await service.prepareUpdateInBackground(info);

    final session = AppEventBus.instance.state.appUpdateSession!;
    expect(session.stage, AppUpdateStage.readyToRestart);
    expect(session.progress, 1.0);
    expect(session.downloadedInstallerPath, isNotNull);
    expect(File(session.downloadedInstallerPath!).existsSync(), isTrue);
    expect(staleFile.existsSync(), isFalse);
    expect(notified, ['26.11.6']);

    // Re-invoking prepareUpdateInBackground reuses the verified download.
    final requestCountAfterDownload = adapter.requests.length;
    await service.prepareUpdateInBackground(info);
    expect(adapter.requests.length, requestCountAfterDownload);
    expect(notified, ['26.11.6']);

    // Restart to update stops VPN/Core, launches verified EXE, then exits.
    await service.installAndRelaunch();
    expect(events, ['disconnect', 'checkDisconnected', 'launch', 'exit']);
    expect(launchedInstaller, session.downloadedInstallerPath);
  });

  test('Windows Inno EXE rejects tampered download and never reaches readyToRestart', () async {
    final updatesDir = await Directory.systemTemp.createTemp(
      'onexray_win_tamper_',
    );
    addTearDown(() => updatesDir.delete(recursive: true));
    final tampered = Uint8List.fromList(fixturePayload)..[4096] ^= 0x55;
    adapter.installerBytes = tampered;

    final notified = <String>[];
    final service = AppUpdateService.forTesting(
      client: client,
      operatingSystem: 'windows',
      windowsInstaller: makeWindowsEnv(
        mode: WindowsMode.exe,
        innoInstalled: true,
      ),
      ed25519PublicKey: testPublicKeyB64,
      updatesDirectoryProvider: () async => updatesDir,
      notifyReady: (version) async => notified.add(version),
    );
    addTearDown(service.dispose);

    final check = await service.checkForUpdate();
    await service.prepareUpdateInBackground(check.updateInfo!);

    final session = AppEventBus.instance.state.appUpdateSession!;
    expect(session.stage, AppUpdateStage.failed);
    expect(session.downloadedInstallerPath, isNull);
    expect(notified, isEmpty);
    expect(updatesDir.listSync(), isEmpty);
  });

  test('Windows Inno EXE re-verifies signature before launch and aborts if tampered on disk', () async {
    final updatesDir = await Directory.systemTemp.createTemp(
      'onexray_win_toctou_',
    );
    addTearDown(() => updatesDir.delete(recursive: true));
    var launchedCount = 0;

    final service = AppUpdateService.forTesting(
      client: client,
      operatingSystem: 'windows',
      windowsInstaller: makeWindowsEnv(
        mode: WindowsMode.exe,
        innoInstalled: true,
      ),
      ed25519PublicKey: testPublicKeyB64,
      updatesDirectoryProvider: () async => updatesDir,
      disconnectBeforeInstall: () async {},
      isDisconnectedBeforeInstall: () async => true,
      launchWindowsInstaller: (_) async => launchedCount++,
      exitForUpdate: () async {},
      notifyReady: (_) async {},
    );
    addTearDown(service.dispose);

    final check = await service.checkForUpdate();
    await service.prepareUpdateInBackground(check.updateInfo!);
    final path =
        AppEventBus.instance.state.appUpdateSession!.downloadedInstallerPath!;

    // Tamper the cached installer before user clicks Restart to update.
    final bytes = File(path).readAsBytesSync();
    bytes[0] ^= 0xff;
    File(path).writeAsBytesSync(bytes);

    await expectLater(service.installAndRelaunch(), throwsA(isA<StateError>()));
    expect(launchedCount, 0);
    expect(File(path).existsSync(), isFalse);
    expect(
      AppEventBus.instance.state.appUpdateSession!.stage,
      AppUpdateStage.failed,
    );
  });

  test('Windows Inno EXE aborts install when Core fails to disconnect and stays ready for retry', () async {
    final updatesDir = await Directory.systemTemp.createTemp(
      'onexray_win_core_lock_',
    );
    addTearDown(() => updatesDir.delete(recursive: true));
    var launchedCount = 0;
    var exitCount = 0;

    final service = AppUpdateService.forTesting(
      client: client,
      operatingSystem: 'windows',
      windowsInstaller: makeWindowsEnv(
        mode: WindowsMode.exe,
        innoInstalled: true,
      ),
      ed25519PublicKey: testPublicKeyB64,
      updatesDirectoryProvider: () async => updatesDir,
      disconnectBeforeInstall: () async {},
      isDisconnectedBeforeInstall: () async => false,
      launchWindowsInstaller: (_) async => launchedCount++,
      exitForUpdate: () async => exitCount++,
      notifyReady: (_) async {},
    );
    addTearDown(service.dispose);

    final check = await service.checkForUpdate();
    await service.prepareUpdateInBackground(check.updateInfo!);

    await expectLater(service.installAndRelaunch(), throwsA(isA<StateError>()));
    expect(launchedCount, 0);
    expect(exitCount, 0);
    expect(
      AppEventBus.instance.state.appUpdateSession!.stage,
      AppUpdateStage.readyToRestart,
    );
  });

  test('Windows Inno EXE restores readyToRestart when pre-install verification throws', () async {
    final updatesDir = await Directory.systemTemp.createTemp(
      'onexray_win_verify_io_',
    );
    addTearDown(() => updatesDir.delete(recursive: true));
    var verifyCalls = 0;
    var launchedCount = 0;
    var exitCount = 0;

    final service = AppUpdateService.forTesting(
      client: client,
      operatingSystem: 'windows',
      windowsInstaller: makeWindowsEnv(
        mode: WindowsMode.exe,
        innoInstalled: true,
      ),
      ed25519PublicKey: testPublicKeyB64,
      verifyWindowsInstaller:
          (
            filePath, {
            required signatureBase64,
            required publicKeyBase64,
            expectedLength,
            expectedSha256Hex,
          }) {
            verifyCalls++;
            if (verifyCalls == 2) {
              throw FileSystemException(
                'The process cannot access the file because it is being used by another process.',
                filePath,
              );
            }
            return Ed25519Verifier.verifyFile(
              filePath,
              signatureBase64: signatureBase64,
              publicKeyBase64: publicKeyBase64,
              expectedLength: expectedLength,
              expectedSha256Hex: expectedSha256Hex,
            );
          },
      updatesDirectoryProvider: () async => updatesDir,
      disconnectBeforeInstall: () async {},
      isDisconnectedBeforeInstall: () async => true,
      launchWindowsInstaller: (_) async => launchedCount++,
      exitForUpdate: () async => exitCount++,
      notifyReady: (_) async {},
    );
    addTearDown(service.dispose);

    final check = await service.checkForUpdate();
    await service.prepareUpdateInBackground(check.updateInfo!);
    final installerPath =
        AppEventBus.instance.state.appUpdateSession!.downloadedInstallerPath!;

    await expectLater(
      service.installAndRelaunch(),
      throwsA(isA<FileSystemException>()),
    );
    expect(launchedCount, 0);
    expect(exitCount, 0);
    expect(File(installerPath).existsSync(), isTrue);
    final recoveredSession = AppEventBus.instance.state.appUpdateSession!;
    expect(recoveredSession.stage, AppUpdateStage.readyToRestart);
    expect(recoveredSession.error, isA<FileSystemException>());
    expect(recoveredSession.downloadedInstallerPath, installerPath);

    // Once the transient lock clears, retrying Restart to update succeeds.
    await service.installAndRelaunch();
    expect(verifyCalls, 3);
    expect(launchedCount, 1);
    expect(exitCount, 1);
  });

  test('macOS SE Sparkle bridge tracks native state transitions, notifies once, installs and skips', () async {
    final controller = StreamController<NativeAppUpdateState>.broadcast();
    addTearDown(controller.close);
    var started = 0;
    var installed = 0;
    var cancelled = 0;
    final notified = <String>[];

    final service = AppUpdateService.forTesting(
      client: client,
      operatingSystem: 'macos',
      useSystemExtension: () async => true,
      macosUpdaterSupported: () async => true,
      macosStartUpdate: () async => started++,
      macosInstallAndRelaunch: () async => installed++,
      macosCancelPendingUpdate: () async => cancelled++,
      macosStateStream: controller.stream,
      notifyReady: (version) async => notified.add(version),
    );
    addTearDown(service.dispose);

    final check = await service.checkForUpdate();
    final info = check.updateInfo!;
    expect(info.destination, AppUpdateDestination.inAppUpdate);

    await service.prepareUpdateInBackground(info);
    expect(started, 1);
    expect(
      AppEventBus.instance.state.appUpdateSession!.stage,
      AppUpdateStage.downloading,
    );

    controller.add(
      NativeAppUpdateState(
        stage: NativeAppUpdateStage.downloading,
        version: '26.11.6',
        progress: 0.45,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(AppEventBus.instance.state.appUpdateSession!.progress, 0.45);

    controller.add(
      NativeAppUpdateState(
        stage: NativeAppUpdateStage.readyToRestart,
        version: '26.11.6',
        progress: 1.0,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      AppEventBus.instance.state.appUpdateSession!.stage,
      AppUpdateStage.readyToRestart,
    );
    expect(notified, ['26.11.6']);

    await service.installAndRelaunch();
    expect(installed, 1);
    expect(
      AppEventBus.instance.state.appUpdateSession!.stage,
      AppUpdateStage.installing,
    );

    // If termination is canceled (e.g. active proxy stop failed), native emits
    // readyToRestart with a message so the UI re-enables retrying without re-notifying.
    controller.add(
      NativeAppUpdateState(
        stage: NativeAppUpdateStage.readyToRestart,
        version: '26.11.6',
        progress: 1.0,
        message: 'Unable to quit OneXray to install the update.',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      AppEventBus.instance.state.appUpdateSession!.stage,
      AppUpdateStage.readyToRestart,
    );
    expect(AppEventBus.instance.state.appUpdateSession!.error, isNotNull);
    expect(notified, ['26.11.6']);

    await service.installAndRelaunch();
    expect(installed, 2);
    expect(
      AppEventBus.instance.state.appUpdateSession!.stage,
      AppUpdateStage.installing,
    );
    expect(AppEventBus.instance.state.appUpdateSession!.error, isNull);

    await service.skipVersion(info);
    expect(cancelled, 1);
    expect(AppEventBus.instance.state.appUpdateSession, isNull);
    expect(await service.shouldShowAutomaticReminder(info), isFalse);
  });

  test(
    'a rejected Microsoft Store launch reports an opening failure on MSIX',
    () async {
      launchSucceeded = false;
      final service = AppUpdateService.forTesting(
        client: client,
        operatingSystem: 'windows',
        windowsInstaller: makeWindowsEnv(
          mode: WindowsMode.msix,
          innoInstalled: false,
        ),
      );
      addTearDown(service.dispose);
      final result = await service.checkForUpdate();
      expect(result.status, AppUpdateCheckStatus.available);

      await expectLater(
        service.openUpdate(result.updateInfo!),
        throwsA(isA<StateError>()),
      );

      expect(launched, [microsoftStoreUrl]);
    },
  );
}

class _MockAdapter implements HttpClientAdapter {
  final Map<String, dynamic> release;
  String appcastXml;
  Uint8List installerBytes;
  final requests = <RequestOptions>[];

  _MockAdapter({
    required this.release,
    required this.appcastXml,
    required this.installerBytes,
  });

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final url = options.uri.toString();
    if (url.contains('/releases/latest')) {
      return ResponseBody.fromString(
        jsonEncode(release),
        200,
        headers: {
          'content-type': ['application/json'],
        },
      );
    }
    if (url.endsWith('/appcast.xml')) {
      return ResponseBody.fromString(
        appcastXml,
        200,
        headers: {
          'content-type': ['application/xml'],
        },
      );
    }
    if (url.endsWith('.exe')) {
      // Simulate GitHub's 302 redirect to objects.githubusercontent.com.
      if (options.uri.host == 'github.com') {
        return ResponseBody.fromString(
          '',
          302,
          headers: {
            HttpHeaders.locationHeader: [
              'https://objects.githubusercontent.com/releases/OneXray-windows-amd64.exe',
            ],
          },
        );
      }
      return ResponseBody.fromBytes(
        installerBytes,
        200,
        headers: {
          HttpHeaders.contentLengthHeader: ['${installerBytes.length}'],
        },
      );
    }
    return ResponseBody.fromString('Not found', 404);
  }

  @override
  void close({bool force = false}) {}
}
