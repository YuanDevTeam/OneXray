import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/app_update/appcast.dart';
import 'package:onexray/core/app_update/ed25519.dart';
import 'package:onexray/core/app_update/windows_installer.dart';
import 'package:onexray/core/ffi/windows/mode.dart';

Uint8List _fromHex(String hex) {
  final clean = hex.replaceAll(RegExp(r'\s+'), '');
  final out = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

void main() {
  // Cross-verified with Python build_scripts/appcast.py using RFC 8032 vector #1.
  const rfcVector1PubB64 = '11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=';
  const fixtureSigB64 =
      'kGc3qpM46oo8XAth7dNB92ZCVAte2D8rF6gVQStzPUw6hdC6JaTbXedOhH84o1yM5wnw6Dv93jWXkzShyTLMBQ==';
  const fixtureSha256 =
      '0cb3bcd5695759dcbf6f9e0f38d28598edfa3b448c99947f4c5713265cace785';
  final fixturePayload = Uint8List.fromList(
    utf8.encode('OneXray-Windows-Installer-Fixture-' * 6000),
  );

  group('Ed25519Verifier', () {
    test('verifies official RFC 8032 Section 7.1 test vectors 1-3', () {
      final vectors = [
        (
          pub: _fromHex(
            'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a',
          ),
          msg: Uint8List(0),
          sig: _fromHex(
            'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155'
            '5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b',
          ),
        ),
        (
          pub: _fromHex(
            '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c',
          ),
          msg: _fromHex('72'),
          sig: _fromHex(
            '92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da'
            '085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00',
          ),
        ),
        (
          pub: _fromHex(
            'fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025',
          ),
          msg: _fromHex('af82'),
          sig: _fromHex(
            '6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac'
            '18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a',
          ),
        ),
      ];

      for (final vector in vectors) {
        expect(
          Ed25519Verifier.verifyRawBytes(
            vector.msg,
            signature: vector.sig,
            publicKey: vector.pub,
          ),
          isTrue,
        );
        expect(
          Ed25519Verifier.verifyBytes(
            vector.msg,
            signatureBase64: base64Encode(vector.sig),
            publicKeyBase64: base64Encode(vector.pub),
          ),
          isTrue,
        );

        final tamperedSig = Uint8List.fromList(vector.sig)..[63] ^= 0x01;
        expect(
          Ed25519Verifier.verifyRawBytes(
            vector.msg,
            signature: tamperedSig,
            publicKey: vector.pub,
          ),
          isFalse,
        );
      }
    });

    test('fails closed on empty, malformed, or malleable inputs', () {
      expect(Ed25519Verifier.isValidPublicKeyBase64(''), isFalse);
      expect(Ed25519Verifier.isValidPublicKeyBase64('not-base64!!!'), isFalse);
      expect(
        Ed25519Verifier.isValidPublicKeyBase64(base64Encode(Uint8List(31))),
        isFalse,
      );
      expect(Ed25519Verifier.isValidPublicKeyBase64(rfcVector1PubB64), isTrue);

      // S >= L (all 0xFF in S) must be rejected.
      final malleableSig = Uint8List.fromList(base64Decode(fixtureSigB64));
      for (var i = 32; i < 64; i++) {
        malleableSig[i] = 0xff;
      }
      expect(
        Ed25519Verifier.verifyBytes(
          fixturePayload,
          signatureBase64: base64Encode(malleableSig),
          publicKeyBase64: rfcVector1PubB64,
        ),
        isFalse,
      );
    });

    test(
      'streams multi-chunk file verification matching Python appcast.py',
      () async {
        final dir = await Directory.systemTemp.createTemp('onexray_ed25519_');
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/installer.exe');
        await file.writeAsBytes(fixturePayload);

        expect(
          await Ed25519Verifier.verifyFile(
            file.path,
            signatureBase64: fixtureSigB64,
            publicKeyBase64: rfcVector1PubB64,
            expectedLength: fixturePayload.length,
            expectedSha256Hex: fixtureSha256,
          ),
          isTrue,
        );

        // Wrong length fails.
        expect(
          await Ed25519Verifier.verifyFile(
            file.path,
            signatureBase64: fixtureSigB64,
            publicKeyBase64: rfcVector1PubB64,
            expectedLength: fixturePayload.length + 1,
          ),
          isFalse,
        );

        // Wrong SHA-256 fails.
        expect(
          await Ed25519Verifier.verifyFile(
            file.path,
            signatureBase64: fixtureSigB64,
            publicKeyBase64: rfcVector1PubB64,
            expectedSha256Hex: '0' * 64,
          ),
          isFalse,
        );

        // 1-bit tamper in the middle of the file fails.
        final tampered = Uint8List.fromList(fixturePayload)..[100000] ^= 0x01;
        await file.writeAsBytes(tampered);
        expect(
          await Ed25519Verifier.verifyFile(
            file.path,
            signatureBase64: fixtureSigB64,
            publicKeyBase64: rfcVector1PubB64,
            expectedLength: fixturePayload.length,
          ),
          isFalse,
        );
      },
    );
  });

  group('AppcastParser', () {
    const sampleAppcast =
        '''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>OneXray</title>
    <item>
      <title>OneXray 26.12.4</title>
      <sparkle:version>612</sparkle:version>
      <sparkle:shortVersionString>26.12.4</sparkle:shortVersionString>
      <enclosure
        url="https://github.com/YuanDevTeam/OneXray/releases/download/v26.12.4/OneXray-macos-universal.zip"
        length="123456"
        type="application/octet-stream"
        sparkle:os="macos"
        sparkle:edSignature="$fixtureSigB64" />
    </item>
    <item>
      <title>OneXray 26.12.4</title>
      <sparkle:version>26.12.4</sparkle:version>
      <sparkle:shortVersionString>26.12.4</sparkle:shortVersionString>
      <enclosure
        url="https://github.com/YuanDevTeam/OneXray/releases/download/v26.12.4/OneXray-windows-amd64.exe"
        length="204000"
        type="application/octet-stream"
        sparkle:os="windows-x64"
        sparkle:edSignature="$fixtureSigB64" />
    </item>
    <item>
      <title>OneXray 26.12.4</title>
      <sparkle:version>26.12.4</sparkle:version>
      <sparkle:shortVersionString>26.12.4</sparkle:shortVersionString>
      <enclosure
        url="https://github.com/YuanDevTeam/OneXray/releases/download/v26.12.4/OneXray-windows-arm64.exe"
        length="204000"
        type="application/octet-stream"
        sparkle:os="windows-arm64"
        sparkle:edSignature="$fixtureSigB64" />
    </item>
  </channel>
</rss>''';

    test('selects matching OS enclosure from unified multi-OS appcast', () {
      final x64 = AppcastParser.parseForOs(
        sampleAppcast,
        targetOs: 'windows-x64',
      );
      expect(x64, isNotNull);
      expect(x64!.shortVersion, '26.12.4');
      expect(x64.length, 204000);
      expect(
        x64.downloadUri.toString(),
        'https://github.com/YuanDevTeam/OneXray/releases/download/v26.12.4/OneXray-windows-amd64.exe',
      );
      expect(x64.edSignature, fixtureSigB64);

      final arm64 = AppcastParser.parseForOs(
        sampleAppcast,
        targetOs: 'windows-arm64',
      );
      expect(arm64, isNotNull);
      expect(arm64!.downloadUri.path, endsWith('OneXray-windows-arm64.exe'));

      expect(
        AppcastParser.parseForOs(sampleAppcast, targetOs: 'linux-x64'),
        isNull,
      );
    });

    test('rejects insecure HTTP URLs and untrusted download hosts', () {
      final httpAppcast = sampleAppcast.replaceAll('https://', 'http://');
      expect(
        AppcastParser.parseForOs(httpAppcast, targetOs: 'windows-x64'),
        isNull,
      );

      final untrustedHost = sampleAppcast.replaceAll(
        'https://github.com/',
        'https://evil.example.com/',
      );
      expect(
        AppcastParser.parseForOs(untrustedHost, targetOs: 'windows-x64'),
        isNull,
      );
    });
  });

  group('WindowsInstallerEnvironment', () {
    test('uninstall subkey matches the rendered Inno Setup AppId without extra braces', () {
      final makeConfig = File('windows/packaging/exe/make_config.yaml')
          .readAsStringSync();
      final issTemplate = File('windows/packaging/exe/inno_setup.iss')
          .readAsStringSync();
      final appIdMatch = RegExp(
        r'^app_id:\s*(\S+)\s*$',
        multiLine: true,
      ).firstMatch(makeConfig);
      expect(appIdMatch, isNotNull);
      final appId = appIdMatch!.group(1)!;
      expect(issTemplate, contains('AppId={{APP_ID}}'));
      expect(WindowsInstallerEnvironment.innoAppId, appId);
      expect(
        WindowsInstallerEnvironment.innoUninstallSubkey,
        'Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\${appId}_is1',
      );
      expect(
        WindowsInstallerEnvironment.innoUninstallSubkey,
        isNot(contains('{')),
      );
    });

    test('detects Inno Setup install vs MSIX vs portable ZIP', () {
      const installDir = r'C:\Users\Alice\AppData\Local\Programs\OneXray';
      const exePath = '$installDir\\OneXray.exe';

      final inno = WindowsInstallerEnvironment(
        windowsMode: WindowsMode.exe,
        resolvedExecutable: exePath,
        fileExists: (path) =>
            path.toLowerCase() == '$installDir\\unins000.exe'.toLowerCase(),
        readInstallLocation: () => '$installDir\\',
        abi: Abi.windowsX64,
      );
      expect(inno.isMsix, isFalse);
      expect(inno.isInnoInstalled(), isTrue);
      expect(inno.appcastOs, 'windows-x64');
      expect(inno.installerAssetName, 'OneXray-windows-amd64.exe');

      final msix = WindowsInstallerEnvironment(
        windowsMode: WindowsMode.msix,
        resolvedExecutable: exePath,
        fileExists: (_) => true,
        readInstallLocation: () => installDir,
        abi: Abi.windowsArm64,
      );
      expect(msix.isMsix, isTrue);
      expect(msix.isInnoInstalled(), isFalse);
      expect(msix.appcastOs, 'windows-arm64');
      expect(msix.installerAssetName, 'OneXray-windows-arm64.exe');

      // Portable ZIP without unins000.exe is not treated as Inno install.
      final zip = WindowsInstallerEnvironment(
        windowsMode: WindowsMode.exe,
        resolvedExecutable: r'D:\Portable\OneXray\OneXray.exe',
        fileExists: (_) => false,
        readInstallLocation: () => installDir,
      );
      expect(zip.isInnoInstalled(), isFalse);

      // Side-by-side copy in a different directory than registry InstallLocation.
      final sideBySide = WindowsInstallerEnvironment(
        windowsMode: WindowsMode.exe,
        resolvedExecutable: r'D:\OtherCopy\OneXray\OneXray.exe',
        fileExists: (_) => true,
        readInstallLocation: () => installDir,
      );
      expect(sideBySide.isInnoInstalled(), isFalse);
    });
  });
}
