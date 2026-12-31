import hashlib
import os
import re
import shutil
import zipfile
from pathlib import Path
from tempfile import TemporaryDirectory

from app.builder import Builder
from app.command_line import (
    dart_command,
    download_file,
    flutter_command,
    is_amd64,
    is_arm64,
    run_command,
)
from app.windows_msix import pack_msix

_VOLE_ARTIFACTS = (
    "vole.dll",
    "vole-windows-vpn-host.exe",
    "vole-windows-session-host.exe",
)
VOLE_HEADERS = ("vole.h", "vole_windows_uwp.h")
_VOLE_RELEASES_URL = "https://github.com/YuanDevTeam/Vole/releases"
_VOLE_TAG_PATTERN = re.compile(r"v[0-9]+\.[0-9]+\.[0-9]+(?:[-.][0-9A-Za-z.-]+)?")
_SHA256_PATTERN = re.compile(r"[0-9a-f]{64}")
_WINTUN_VERSION = "0.14.1"


class WindowsBuilder(Builder):
    def __init__(
        self,
        project: str,
        system: str,
        build_scripts_dir: str,
        *,
        mode: str = "exe",
    ):
        if mode not in ("exe", "msix"):
            raise ValueError(f"Unsupported Windows mode: {mode}")
        super().__init__(project, system, build_scripts_dir)
        self.mode = mode
        self.local_development = mode == "msix" and os.environ.get("ONEXRAY_DEV_SIGN") == "1"
        self.target_architecture = self._target_architecture()
        self.package_architecture = "amd64" if self.target_architecture == "x64" else "arm64"
        self.package_suffix = f"windows-{self.package_architecture}"
        self.vole_tag = self._vole_tag()
        self.vole_sha256 = self._vole_sha256()
        if self.vole_sha256 and not self.vole_tag:
            raise ValueError("ONEXRAY_VOLE_SHA256 requires ONEXRAY_VOLE_TAG")

    @staticmethod
    def _target_architecture() -> str:
        configured = os.environ.get("ONEXRAY_WINDOWS_ARCH")
        if configured in ("x64", "arm64"):
            return configured
        if configured:
            raise ValueError("ONEXRAY_WINDOWS_ARCH must be x64 or arm64")
        if is_amd64():
            return "x64"
        if is_arm64():
            return "arm64"
        raise ValueError("Windows builds only support x64 and arm64")

    @staticmethod
    def _vole_tag() -> str | None:
        configured = os.environ.get("ONEXRAY_VOLE_TAG")
        if not configured:
            return None
        if ".." in configured or not _VOLE_TAG_PATTERN.fullmatch(configured):
            raise ValueError("ONEXRAY_VOLE_TAG must be a valid Vole release tag (e.g. v1.19.36)")
        return configured

    @staticmethod
    def _vole_sha256() -> str | None:
        configured = os.environ.get("ONEXRAY_VOLE_SHA256")
        if not configured:
            return None
        normalized = configured.lower()
        if normalized.startswith("sha256:"):
            normalized = normalized.removeprefix("sha256:")
        if not _SHA256_PATTERN.fullmatch(normalized):
            raise ValueError("ONEXRAY_VOLE_SHA256 must be a 64-character SHA-256 hex digest")
        return normalized

    def vole_archive_name(self) -> str:
        return f"vole-ffi-windows-uwp-{self.package_architecture}.zip"

    def vole_download_url(self) -> str:
        name = self.vole_archive_name()
        if self.vole_tag:
            return f"{_VOLE_RELEASES_URL}/download/{self.vole_tag}/{name}"
        return f"{_VOLE_RELEASES_URL}/latest/download/{name}"

    def before_build(self):
        super().before_build()
        self.install_vole()
        self.install_wintun()

    def install_wintun(self):
        cache = Path(self.workspace_dir) / "references" / "windows-build"
        cache.mkdir(parents=True, exist_ok=True)
        archive = cache / f"wintun-{_WINTUN_VERSION}.zip"
        if not archive.is_file():
            download_file(f"https://www.wintun.net/builds/{archive.name}", str(archive))
        destination = Path(self.project_dir) / "app" / "wintun.dll"
        destination.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(archive) as package:
            # Only the official DLL is bundled; attribution lives on the docs site.
            destination.write_bytes(
                package.read(f"wintun/bin/{self.package_architecture}/wintun.dll")
            )

    def install_vole(self):
        name = self.vole_archive_name()
        with TemporaryDirectory() as directory:
            archive = Path(directory) / name
            download_file(self.vole_download_url(), str(archive))
            if self.vole_sha256:
                with open(archive, "rb") as file:
                    actual = hashlib.file_digest(file, "sha256").hexdigest()
                if actual != self.vole_sha256:
                    raise ValueError(
                        f"Vole archive SHA-256 mismatch for {name}: "
                        f"expected {self.vole_sha256}, got {actual}"
                    )
            with zipfile.ZipFile(archive) as package:
                for entry in (*_VOLE_ARTIFACTS, *(f"include/{header}" for header in VOLE_HEADERS)):
                    package.getinfo(entry)
                for artifact in _VOLE_ARTIFACTS:
                    package.extract(artifact, Path(self.project_dir) / "app")
                for header in VOLE_HEADERS:
                    package.extract(f"include/{header}", Path(self.root_dir) / "c")

    def build_app(self):
        if self.mode == "msix":
            command = [
                flutter_command(),
                "build",
                "windows",
                "--dart-define=ONEXRAY_WINDOWS_MODE=msix",
            ]
            if self.local_development:
                command.append("--dart-define=ONEXRAY_WINDOWS_DEVELOPMENT=true")
            run_command(command, cwd=self.root_dir)
            self.package_msix()
        else:
            self.fastforge_build(
                ("exe", "zip"),
                arguments=("--build-dart-define", "ONEXRAY_WINDOWS_MODE=exe"),
                # Fastforge uses this value to locate Flutter's release bundle.
                env={"PROCESSOR_ARCHITECTURE": self.package_architecture.upper()},
            )

    def package_msix(self):
        source = Path(self.root_dir) / "build/windows" / self.target_architecture / "runner/Release"
        # msix 3.18 resolves architecture twice. Stage a separate bundle so its
        # asset/CRT generation cannot modify the original Flutter output.
        stage = source.parents[1] / self.target_architecture / "runner" / "Release"
        shutil.rmtree(stage, ignore_errors=True)
        try:
            shutil.copytree(source, stage)
            run_command(
                [
                    dart_command(),
                    "run",
                    "msix:build",
                    "--build-windows",
                    "false",
                    "--store",
                    "--architecture",
                    self.target_architecture,
                    "--version",
                    self.msix_version(),
                ],
                cwd=self.root_dir,
            )
            pack_msix(
                str(stage),
                os.path.join(self.output_dir, f"{self.project}-{self.package_suffix}.msix"),
                local_development=self.local_development,
            )
        finally:
            shutil.rmtree(stage, ignore_errors=True)

    def msix_version(self) -> str:
        return self.read_version().split("+", maxsplit=1)[0] + ".0"
