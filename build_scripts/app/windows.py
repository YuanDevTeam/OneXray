import hashlib
import hmac
import io
import os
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
_VOLE_RELEASE_URL = "https://github.com/YuanDevTeam/Vole/releases/latest/download"
_WINTUN_VERSION = "0.14.1"
_WINTUN_SHA256 = "07c256185d6ee3652e09fa55c0b673e2624b565e02c4b9091c79ca7d2f24ef51"
_WINTUN_MAX_BYTES = 4 * 1024 * 1024


def _read_verified_bytes(path: Path, expected: str, *, max_bytes: int) -> bytes:
    with path.open("rb") as handle:
        payload = handle.read(max_bytes + 1)
    if len(payload) > max_bytes:
        raise ValueError(f"Archive {path.name} exceeds {max_bytes} bytes")
    actual = hashlib.sha256(payload).hexdigest()
    if not hmac.compare_digest(actual.lower(), expected.lower()):
        raise ValueError(
            f"SHA-256 mismatch for {path.name}: expected {expected}, got {actual}"
        )
    return payload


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

    def before_build(self):
        super().before_build()
        self.install_vole()
        self.install_wintun()

    def install_wintun(self):
        cache = Path(self.workspace_dir) / "references" / "windows-build"
        cache.mkdir(parents=True, exist_ok=True)
        archive = cache / f"wintun-{_WINTUN_VERSION}.zip"
        if not archive.is_file():
            with TemporaryDirectory(dir=cache) as staging:
                downloaded = Path(staging) / archive.name
                download_file(f"https://www.wintun.net/builds/{archive.name}", str(downloaded))
                payload = _read_verified_bytes(
                    downloaded, _WINTUN_SHA256, max_bytes=_WINTUN_MAX_BYTES
                )
                os.replace(downloaded, archive)
        else:
            payload = _read_verified_bytes(
                archive, _WINTUN_SHA256, max_bytes=_WINTUN_MAX_BYTES
            )
        destination = Path(self.project_dir) / "app" / "wintun.dll"
        destination.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(io.BytesIO(payload)) as package:
            # Only the official DLL is bundled; attribution lives on the docs site.
            destination.write_bytes(
                package.read(f"wintun/bin/{self.package_architecture}/wintun.dll")
            )

    def install_vole(self):
        name = f"vole-ffi-windows-uwp-{self.package_architecture}.zip"
        with TemporaryDirectory() as directory:
            archive = Path(directory) / name
            download_file(f"{_VOLE_RELEASE_URL}/{name}", str(archive))
            with zipfile.ZipFile(archive) as package:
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
