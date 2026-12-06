import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from app.builder import Builder
from app.command_line import get_env, run_command
from app.flutter import build
from app.linux import LinuxBuilder
from main import main


class BuilderTest(unittest.TestCase):
    def setUp(self):
        fixtures = Path(__file__).resolve().parents[3] / "references/onexray-tests/build-scripts"
        fixtures.mkdir(parents=True, exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=fixtures)
        self.addCleanup(temporary.cleanup)
        self.workspace = Path(temporary.name)
        self.root = self.workspace / "OneXray"
        self.root.mkdir()
        self.pubspec = self.root / "pubspec.yaml"
        self.original = b'name: onexray\r\nversion: "26.8.5+1" # build\r\ndependencies:\r\n'
        self.pubspec.write_bytes(self.original)
        self.addCleanup(mock.patch.stopall)
        mock.patch.dict(os.environ, {"BUILD_NUMBER": "1"}).start()

    def test_cli_preserves_mode_selection_and_rejects_it_for_other_platforms(self):
        for options, mode in (([], "exe"), (["--windows-mode", "msix"], "msix")):
            with (
                mock.patch.object(sys, "argv", ["build", "OneXray", "windows", *options]),
                mock.patch("main.build") as run,
            ):
                main()
                self.assertEqual(run.call_args.args[:2], ("OneXray", "windows"))
                self.assertEqual(run.call_args.kwargs["windows_mode"], mode)
        with (
            mock.patch.object(sys, "argv", ["build", "OneXray", "linux", "--windows-mode", "exe"]),
            mock.patch("main.build") as run,
            mock.patch("sys.stderr"),
        ):
            with self.assertRaises(SystemExit):
                main()
            run.assert_not_called()

    def test_build_refreshes_bindings_and_restores_pubspec_on_success_or_failure(self):
        header = self.root / "c/include/libXray.h"
        events = []

        def native_build(builder):
            header.parent.mkdir(parents=True, exist_ok=True)
            header.write_text("fresh native header")
            events.append("native")

        def command(args, **kwargs):
            if "tool/generate_pigeon.dart" in args:
                events.append("pigeon")
                if fail == "pigeon":
                    raise RuntimeError("generation failed")
            elif "tool/ffigen.dart" in args:
                self.assertEqual(header.read_text(), "fresh native header")
                self.assertIn(b"26.8.5+401", self.pubspec.read_bytes())
                events.append("ffi")
                if fail == "ffi":
                    raise RuntimeError("generation failed")
            elif "appbundle" in args:
                self.assertEqual(events, ["native", "pigeon", "ffi"])
                aab = self.root / "build/app/outputs/bundle/release/app-release.aab"
                aab.parent.mkdir(parents=True, exist_ok=True)
                aab.write_bytes(b"release bundle")
                (aab.parent / "unrelated.log").write_bytes(b"do not collect")
                events.append("flutter")
            elif args[0] == "fastlane":
                self.assertEqual(kwargs["env"], {"ONEXRAY_BUILD_NUMBER": "401"})
                (self.workspace / "output/OneXray-android-universal.apk").write_bytes(
                    b"downloaded APK"
                )

        for fail in (None, "pigeon", "ffi"):
            events.clear()
            with (
                mock.patch.object(Builder, "build_core", native_build),
                mock.patch("app.flutter.run_command", side_effect=command),
                mock.patch("app.android.run_command", side_effect=command),
            ):
                if fail:
                    with self.assertRaisesRegex(RuntimeError, "generation failed"):
                        build("OneXray", "android", str(self.root / "build_scripts"))
                    self.assertEqual(
                        events,
                        ["native", "pigeon"] + (["ffi"] if fail == "ffi" else []),
                    )
                else:
                    build("OneXray", "android", str(self.root / "build_scripts"))
                    self.assertEqual(
                        {path.name for path in (self.workspace / "output").iterdir()},
                        {"app-release.aab", "OneXray-android-universal.apk"},
                    )
                self.assertEqual(self.pubspec.read_bytes(), self.original)

    def test_core_build_copies_native_library_binary_and_complete_geodata(self):
        for system in ("windows", "linux", "macos"):
            with self.subTest(system=system):
                builder = Builder("OneXray", system, str(self.root / "build_scripts"))
                lib = self.workspace / "libXray"
                files = builder.project_config[f"core.lib.src.files.{system}"]
                for name in files:
                    source = lib / name
                    if name.endswith(".xcframework"):
                        source /= "libXray.a"
                    source.parent.mkdir(parents=True, exist_ok=True)
                    source.write_bytes(b"library fixture")
                for name in ("geoip.dat", "geoip.json", "timestamp.txt"):
                    source = lib / "dat" / name
                    source.parent.mkdir(parents=True, exist_ok=True)
                    source.write_bytes(name.encode())
                if system != "macos":
                    binary = lib / builder.project_config[f"core.bin.src.file.{system}"]
                    binary.parent.mkdir(exist_ok=True)
                    binary.write_bytes(b"core fixture")
                with mock.patch("app.builder.run_command"):
                    builder.build_core()
                for name in files:
                    target = (
                        Path(builder.project_dir)
                        / builder.project_config[f"core.lib.dst.dir.{system}"]
                        / Path(name).name
                    )
                    if name.endswith(".xcframework"):
                        target /= "libXray.a"
                    self.assertEqual(target.read_bytes(), b"library fixture")
                for name in ("geoip.dat", "geoip.json", "timestamp.txt"):
                    self.assertEqual((self.root / "assets/dat" / name).read_bytes(), name.encode())
                if system != "macos":
                    target = (
                        Path(builder.project_dir)
                        / builder.project_config[f"core.bin.dst.file.{system}"]
                    )
                    self.assertEqual(target.read_bytes(), b"core fixture")

    def test_failed_native_build_leaves_existing_artifacts_untouched(self):
        builder = Builder("OneXray", "windows", str(self.root / "build_scripts"))
        native = self.root / "windows/app/libXray.dll"
        native.parent.mkdir(parents=True)
        native.write_bytes(b"previous library")
        with (
            mock.patch(
                "app.builder.run_command",
                side_effect=subprocess.CalledProcessError(1, ["core-build"]),
            ),
            self.assertRaises(subprocess.CalledProcessError),
        ):
            builder.build_core()
        self.assertEqual(native.read_bytes(), b"previous library")

    def test_linux_packages_all_formats_in_one_native_build(self):
        output = self.workspace / "output"
        output.mkdir()
        for machine in ("x86_64", "aarch64"):
            with (
                self.subTest(machine=machine),
                mock.patch("app.builder.platform.system", return_value="Linux"),
                mock.patch("app.builder.platform.machine", return_value=machine),
            ):
                builder = LinuxBuilder("OneXray", "linux", str(self.root / "build_scripts"))
                name = f"OneXray-linux-{machine}"
                current = self.root / "dist" / builder.read_version()
                current.mkdir(parents=True, exist_ok=True)
                files = [f"{name}.{ext}" for ext in ("zip", "deb", "rpm", "pkg.tar.zst")]
                for filename in files:
                    (current / filename).write_text(filename)
                with mock.patch("app.builder.run_command") as run:
                    builder.build_app()
                run.assert_called_once_with(
                    [
                        "fastforge", "package", "--platform", "linux",
                        "--targets", "zip,deb,rpm,pacman", "--skip-clean",
                        "--artifact-name", name + ".{{ext}}",
                    ],
                    cwd=str(self.root),
                    env=None,
                )
                for filename in files:
                    self.assertEqual((output / filename).read_text(), filename)

    def test_linux_does_not_collect_partial_or_old_packages(self):
        output = self.workspace / "output"
        output.mkdir()
        with (
            mock.patch("app.builder.platform.system", return_value="Linux"),
            mock.patch("app.builder.platform.machine", return_value="x86_64"),
        ):
            builder = LinuxBuilder("OneXray", "linux", str(self.root / "build_scripts"))
            current = self.root / "dist" / builder.read_version()
            previous = self.root / "dist/old-version"
            current.mkdir(parents=True)
            previous.mkdir()
            for ext in ("zip", "deb", "rpm", "pkg.tar.zst"):
                filename = f"OneXray-linux-x86_64.{ext}"
                (previous / filename).write_bytes(b"old package")
                (current / filename).write_bytes(b"current package")
            with (
                mock.patch("app.builder.run_command", side_effect=RuntimeError("packaging failed")),
                self.assertRaisesRegex(RuntimeError, "packaging failed"),
            ):
                builder.build_app()
            self.assertEqual(list(output.iterdir()), [])

            for ext in ("rpm", "pkg.tar.zst"):
                filename = f"OneXray-linux-x86_64.{ext}"
                (current / filename).unlink()
                with (
                    self.subTest(missing=filename),
                    mock.patch("app.builder.run_command"),
                    self.assertRaisesRegex(FileNotFoundError, filename),
                ):
                    builder.build_app()
                self.assertEqual(list(output.iterdir()), [])
                (current / filename).write_bytes(b"current package")

    def test_linux_path_prefers_native_tools_before_pub_fallback(self):
        native_bin = self.workspace / "native"
        pub_cache = self.workspace / "pub"
        with (
            mock.patch("app.command_line.platform.system", return_value="Linux"),
            mock.patch.dict(os.environ, {"PATH": str(native_bin), "PUB_CACHE": str(pub_cache)}),
        ):
            paths = get_env()["PATH"].split(os.pathsep)
        self.assertLess(paths.index(str(native_bin)), paths.index(str(pub_cache / "bin")))

    @unittest.skipUnless(sys.platform == "win32", "Windows executable lookup")
    def test_run_command_finds_pub_tool_and_preserves_arguments_cwd_and_environment(self):
        pub_cache = self.workspace / "Pub cache"
        tool = pub_cache / "bin/onexray-pub-test.bat"
        tool.parent.mkdir(parents=True)
        tool.write_text('@echo off\n>"%RESULT%" echo %~1\n>>"%RESULT%" cd\n', encoding="utf-8")
        result = self.root / "result.txt"
        with mock.patch.dict(os.environ, {"PATH": "", "PUB_CACHE": str(pub_cache)}):
            run_command(
                [tool.name, "argument with spaces"], cwd=str(self.root), env={"RESULT": str(result)}
            )
        argument, directory = result.read_text().splitlines()
        self.assertEqual(argument, "argument with spaces")
        self.assertEqual(Path(directory).resolve(), self.root.resolve())


if __name__ == "__main__":
    unittest.main()
