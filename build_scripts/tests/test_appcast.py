import base64
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

from appcast import (
    SPARKLE_NS,
    decode_private_seed,
    encode_b64,
    generate_appcast,
    public_key_from_seed,
    read_repo_public_keys,
    sign_bytes,
    sign_file,
    verify_appcast_against_files,
    verify_bytes,
    verify_file,
    write_repo_public_keys,
)

# Official RFC 8032 Section 7.1 Ed25519 test vectors.
RFC8032_VECTORS = (
    (
        bytes.fromhex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"),
        bytes.fromhex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"),
        b"",
        bytes.fromhex(
            "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
            "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
        ),
    ),
    (
        bytes.fromhex("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb"),
        bytes.fromhex("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c"),
        bytes.fromhex("72"),
        bytes.fromhex(
            "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da"
            "085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"
        ),
    ),
    (
        bytes.fromhex("c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7"),
        bytes.fromhex("fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025"),
        bytes.fromhex("af82"),
        bytes.fromhex(
            "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac"
            "18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a"
        ),
    ),
)


class AppcastTest(unittest.TestCase):
    def setUp(self):
        fixtures = Path(__file__).resolve().parents[3] / "references/onexray-tests/appcast"
        fixtures.mkdir(parents=True, exist_ok=True)
        directory = tempfile.TemporaryDirectory(dir=fixtures)
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.artifacts = self.root / "artifacts"
        self.repo = self.root / "repo"
        self.seed = RFC8032_VECTORS[0][0]
        self.pub_b64 = encode_b64(public_key_from_seed(self.seed))

        (self.artifacts / "release-metadata").mkdir(parents=True)
        (self.artifacts / "release-metadata/target.txt").write_text("all", encoding="utf-8")

        self._write_macos_zip(
            self.artifacts / "macos_se/OneXray-macos-universal.zip",
            bundle_version="612",
            short_version="26.12.4",
            min_system="13.0",
        )
        for rel, content in (
            ("windows-x64/OneXray-windows-amd64.exe", b"windows-amd64-installer" * 4096),
            ("windows-arm64/OneXray-windows-arm64.exe", b"windows-arm64-installer" * 4096),
        ):
            path = self.artifacts / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(content)

        self._write_repo_fixtures(self.pub_b64)

    def _write_macos_zip(
        self,
        zip_path: Path,
        *,
        bundle_version: str,
        short_version: str,
        min_system: str,
    ) -> None:
        zip_path.parent.mkdir(parents=True, exist_ok=True)
        plist_bytes = plistlib.dumps(
            {
                "CFBundleIdentifier": "net.yuandev.onexray.se",
                "CFBundleVersion": bundle_version,
                "CFBundleShortVersionString": short_version,
                "LSMinimumSystemVersion": min_system,
            }
        )
        with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("OneXraySE.app/Contents/Info.plist", plist_bytes)
            archive.writestr("OneXraySE.app/Contents/MacOS/OneXraySE", b"binary-fixture")

    def _write_repo_fixtures(self, pub_key_b64: str, *, multiline_dart: bool = False) -> None:
        plist_path = self.repo / "macos_se/Runner/Info.plist"
        plist_path.parent.mkdir(parents=True, exist_ok=True)
        plist_path.write_text(
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<plist version="1.0">\n'
            "<dict>\n"
            "\t<key>SUEnableInstallerLauncherService</key>\n"
            "\t<true/>\n"
            "\t<key>SUPublicEDKey</key>\n"
            f"\t<string>{pub_key_b64}</string>\n"
            "</dict>\n"
            "</plist>\n",
            encoding="utf-8",
        )
        dart_path = self.repo / "lib/core/app_update/ed25519.dart"
        dart_path.parent.mkdir(parents=True, exist_ok=True)
        if multiline_dart:
            dart_content = f"const String appUpdateEd25519PublicKey =\n    '{pub_key_b64}';\n"
        else:
            dart_content = f"const String appUpdateEd25519PublicKey = '{pub_key_b64}';\n"
        dart_path.write_text(dart_content, encoding="utf-8")

    def test_rfc8032_vectors_match_byte_for_byte(self):
        for index, (seed, expected_pub, message, expected_sig) in enumerate(RFC8032_VECTORS):
            with self.subTest(vector=index + 1):
                pub = public_key_from_seed(seed)
                self.assertEqual(pub, expected_pub)
                sig = sign_bytes(message, seed)
                self.assertEqual(sig, expected_sig)
                self.assertTrue(verify_bytes(message, sig, pub))

                sample = self.root / f"vec_{index}.bin"
                sample.write_bytes(message)
                self.assertEqual(sign_file(sample, seed), expected_sig)
                self.assertTrue(verify_file(sample, expected_sig, pub))

                tampered = bytearray(expected_sig)
                tampered[-1] ^= 0x01
                self.assertFalse(verify_bytes(message, bytes(tampered), pub))
                self.assertFalse(verify_file(sample, bytes(tampered), pub))

    def test_decode_private_seed_accepts_32_and_64_byte_keys(self):
        pub = public_key_from_seed(self.seed)
        self.assertEqual(decode_private_seed(encode_b64(self.seed)), self.seed)
        self.assertEqual(decode_private_seed(encode_b64(self.seed + pub)), self.seed)

        bad_suffix = bytearray(pub)
        bad_suffix[0] ^= 0xFF
        with self.assertRaises(ValueError):
            decode_private_seed(encode_b64(self.seed + bytes(bad_suffix)))
        with self.assertRaises(ValueError):
            decode_private_seed(encode_b64(b"short"))

    def test_generate_and_verify_appcast_all_targets(self):
        output = self.artifacts / "appcast.xml"
        result = generate_appcast(
            artifacts_dir=self.artifacts,
            tag="v26.12.4",
            output_path=output,
            seed=self.seed,
            repo_root=self.repo,
            pub_date="Tue, 15 Dec 2026 08:00:00 +0000",
        )
        self.assertEqual(result, output)
        self.assertTrue(output.is_file())

        root = ET.fromstring(output.read_text(encoding="utf-8"))
        items = root.findall("./channel/item")
        self.assertEqual(len(items), 3)

        by_os = {}
        for item in items:
            enclosure = item.find("enclosure")
            assert enclosure is not None
            os_name = enclosure.get(f"{{{SPARKLE_NS}}}os")
            by_os[os_name] = (item, enclosure)

        self.assertEqual(set(by_os.keys()), {"macos", "windows-x64", "windows-arm64"})
        mac_item, mac_enclosure = by_os["macos"]
        self.assertEqual(mac_item.findtext(f"{{{SPARKLE_NS}}}version"), "612")
        self.assertEqual(mac_item.findtext(f"{{{SPARKLE_NS}}}shortVersionString"), "26.12.4")
        self.assertEqual(mac_item.findtext(f"{{{SPARKLE_NS}}}minimumSystemVersion"), "13.0")
        self.assertEqual(
            mac_enclosure.get("url"),
            "https://github.com/YuanDevTeam/OneXray/releases/download/v26.12.4/"
            "OneXray-macos-universal.zip",
        )

        win_item, win_enclosure = by_os["windows-x64"]
        self.assertEqual(win_item.findtext(f"{{{SPARKLE_NS}}}version"), "26.12.4")
        self.assertEqual(
            win_enclosure.get("url"),
            "https://github.com/YuanDevTeam/OneXray/releases/download/v26.12.4/"
            "OneXray-windows-amd64.exe",
        )

        verified = verify_appcast_against_files(
            appcast_path=output,
            artifacts_dir=self.artifacts,
            public_key_b64=self.pub_b64,
        )
        self.assertEqual(verified, ["macos", "windows-x64", "windows-arm64"])

        # Tampering 1 byte in Windows EXE breaks signature verification.
        exe_path = self.artifacts / "windows-x64/OneXray-windows-amd64.exe"
        tampered = bytearray(exe_path.read_bytes())
        tampered[128] ^= 0x01
        exe_path.write_bytes(bytes(tampered))
        with self.assertRaises(ValueError):
            verify_appcast_against_files(
                appcast_path=output,
                artifacts_dir=self.artifacts,
                public_key_b64=self.pub_b64,
            )

    def test_mismatched_repo_public_keys_fail_generation(self):
        other_pub = encode_b64(public_key_from_seed(RFC8032_VECTORS[1][0]))
        self._write_repo_fixtures(other_pub)
        with self.assertRaises(ValueError):
            generate_appcast(
                artifacts_dir=self.artifacts,
                tag="v26.12.4",
                output_path=self.artifacts / "appcast.xml",
                seed=self.seed,
                repo_root=self.repo,
            )

    def test_invalid_macos_bundle_metadata_fails_generation(self):
        self._write_macos_zip(
            self.artifacts / "macos_se/OneXray-macos-universal.zip",
            bundle_version="0",
            short_version="26.12.4",
            min_system="13.0",
        )
        with self.assertRaises(ValueError):
            generate_appcast(
                artifacts_dir=self.artifacts,
                tag="v26.12.4",
                output_path=self.artifacts / "appcast.xml",
                seed=self.seed,
                repo_root=self.repo,
            )

        self._write_macos_zip(
            self.artifacts / "macos_se/OneXray-macos-universal.zip",
            bundle_version="612",
            short_version="26.12.3",
            min_system="13.0",
        )
        with self.assertRaises(ValueError):
            generate_appcast(
                artifacts_dir=self.artifacts,
                tag="v26.12.4",
                output_path=self.artifacts / "appcast.xml",
                seed=self.seed,
                repo_root=self.repo,
            )

    def test_write_and_read_repo_public_keys_supports_multiline_dart(self):
        new_pub = encode_b64(public_key_from_seed(RFC8032_VECTORS[2][0]))
        self._write_repo_fixtures("", multiline_dart=True)
        write_repo_public_keys(self.repo, new_pub)
        self.assertEqual(read_repo_public_keys(self.repo), (new_pub, new_pub))

    def test_non_autoupdate_targets_skip_appcast_without_private_key(self):
        for target in ("ios", "android", "linux"):
            (self.artifacts / "release-metadata/target.txt").write_text(target, encoding="utf-8")
            result = subprocess.run(
                [
                    sys.executable,
                    str(Path(__file__).resolve().parents[1] / "appcast.py"),
                    "generate",
                    str(self.artifacts),
                    "--tag",
                    "v26.12.4",
                    "--output",
                    str(self.artifacts / "appcast.xml"),
                    "--repo-root",
                    str(self.repo),
                ],
                env={k: v for k, v in os.environ.items() if k != "APP_UPDATE_EDDSA_PRIVATE_KEY"},
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "")

    def test_inno_setup_template_keeps_winget_silent_and_supports_relaunch_flag(self):
        iss = (
            Path(__file__).resolve().parents[2] / "windows/packaging/exe/inno_setup.iss"
        ).read_text(encoding="utf-8")
        self.assertIn("Flags: nowait postinstall skipifsilent", iss)
        self.assertIn(
            "Flags: nowait skipifnotsilent; Check: ShouldRelaunchAfterSilentUpdate", iss
        )
        self.assertIn("{param:ONEXRAY_RELAUNCH|0}", iss)

    def test_openssl_cross_verifies_ed25519_signature_when_available(self):
        openssl = shutil.which("openssl")
        if openssl is None:
            self.skipTest("openssl not available")
        # Construct ASN.1 SubjectPublicKeyInfo for Ed25519 (OID 1.3.101.112).
        spki_prefix = bytes.fromhex("302a300506032b6570032100")
        pub_raw = public_key_from_seed(self.seed)
        pem = (
            "-----BEGIN PUBLIC KEY-----\n"
            + base64.b64encode(spki_prefix + pub_raw).decode("ascii")
            + "\n-----END PUBLIC KEY-----\n"
        )
        pub_pem = self.root / "pub.pem"
        pub_pem.write_text(pem, encoding="utf-8")
        payload = self.root / "payload.bin"
        payload.write_bytes(b"OneXray Ed25519 OpenSSL cross-check payload" * 1024)
        sig_file = self.root / "payload.sig"
        sig_file.write_bytes(sign_file(payload, self.seed))

        proc = subprocess.run(
            [
                openssl,
                "pkeyutl",
                "-verify",
                "-pubin",
                "-inkey",
                str(pub_pem),
                "-rawin",
                "-in",
                str(payload),
                "-sigfile",
                str(sig_file),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0 and "unknown option" in (proc.stderr + proc.stdout).lower():
            self.skipTest("host OpenSSL/LibreSSL lacks pkeyutl -rawin")
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)


if __name__ == "__main__":
    unittest.main()
