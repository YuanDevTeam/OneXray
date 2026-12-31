# Build and release

This is the packaging guide. Use [FIRST_RUN](../readme/FIRST_RUN.md) for Flutter
Debug and [Validation](../docs/validation.md) for device/channel acceptance.

## Prepare the workspace

Keep `OneXray/` and `libXray/` as sibling checkouts.
Xray-core remains supplied by libXray's Go module.

Install Python 3.12+, `uv`, Flutter/Dart, Go and LLVM/libclang on `PATH`.
Platform tools and CI versions are defined in the [Build workflow](../.github/workflows/build.yml):

| Target | Additional requirements |
| --- | --- |
| Apple | macOS, Xcode, SwiftPM, Fastlane and signing credentials. |
| Android | Android SDK/NDK, compatible JDK, Fastlane and Play credentials; see [Gradle](../android/app/build.gradle.kts). |
| Windows | Native x64/ARM64 host, Visual Studio C++, Windows SDK and matching Go/C tools. EXE/ZIP use native Fastforge. EXE also requires Inno Setup (`INNO_SETUP_PATH`). |
| Linux | Native Linux toolchain, GTK/plugin dependencies and native Fastforge. Install `dpkg-dev`, `rpm`, `patchelf`, `libarchive-tools` and `zstd` on Ubuntu build hosts. |

Linux hosts also need `clang`, `pkg-config`, `libgtk-3-dev`, `libx11-dev` and
`libxi-dev` when building Android: Dart-based FFI generation runs the
`cnativeapi` native hook for the build host before compiling the Android app.

From the App root:

```shell
uv sync --project build_scripts
```

Linux builds and Windows EXE/ZIP builds use the latest stable native CLI from
the [official Fastforge installer](https://github.com/fastforgedev/fastforge#installation).

On Linux, run:

```bash
set -o pipefail
curl -fsSL https://fastforge.dev/install.sh | sh
```

On Windows, save the script before running it so PowerShell reads its UTF-8 encoding.

```powershell
$installer = Join-Path $env:TEMP 'install-fastforge.ps1'
Invoke-WebRequest https://fastforge.dev/install.ps1 -OutFile $installer
& $installer
```

The installers place the executable in `~/.local/bin` on Linux and
`%LOCALAPPDATA%\fastforge\bin` on Windows. Keep that directory on `PATH`
ahead of any older Dart Pub installation.

Keep `LIBXRAY_REF=main` unless explicitly instructed otherwise. Run Flutter/Dart
commands serially.

## GitHub Actions

Prefer maintained Actions for SDK/tool setup, downloads, artifacts and releases.
Keep scripts for OneXray's build commands, credentials, release policy and native
packaging. Check target architecture support before replacing a setup step.

Use the latest supported major tag for Actions. When upstream does not publish
major or minor aliases, use an available release tag: `setup-uv` currently needs
`v10.4.0` because neither `v10` nor `v10.4` exists. Keep tool versions within the
project's compatibility limits; the current Gradle wrapper supports Java 27.

| Workload | Runner image |
| --- | --- |
| iOS, Mac App Store and macOS Developer ID | `xcode-27`: macOS 27 ARM64, currently public preview; select the latest stable installed Xcode. |
| Windows x64 builds, native command tests and Microsoft Store bundling | `windows-2025-vs2026` |
| Windows ARM64 builds | `windows-11-vs2026-arm` |
| Android, Dart validation, metadata, GitHub publishing and WinGet | `ubuntu-26.04` |
| Linux x64 / ARM64 packages | `ubuntu-24.04` / `ubuntu-24.04-arm`, preserving the glibc 2.39 build baseline. |

GitHub's [macOS 27 image](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md)
uses the `xcode-27` label; `macos-27` is not an available runner label.

| Workflow / jobs | Actions and retained project logic |
| --- | --- |
| [Build](../.github/workflows/build.yml): `release_metadata` | Checkout outputs supply dependency commits; a short script writes the shared run metadata. |
| Build: `ios`, `macos`, `macos_se`, `android`, `windows`, `linux` | Setup Actions provide SDKs and uv; Apple Actions import certificates; release-downloader fetches LLVM-MinGW and Inno Setup; upload-artifact stores packages. Build scripts retain signing, packaging and store uploads. |
| [Validate](../.github/workflows/validate.yml) | Ubuntu runs the build-script suite and Flutter checks. One Windows x64 job exercises Pub executable lookup with a real batch file. |
| [Publish](../.github/workflows/publish.yml): `pre_release` | download-artifact retrieves the selected run; action-gh-release replaces matching assets. The release verifier selects channel files and checks source metadata. |
| [Microsoft Store](../.github/workflows/publish-microsoft-store.yml) | One Windows job downloads the Build metadata and Store packages, then bundles the two MSIX files selected by the verifier. |
| [WinGet](../.github/workflows/update-winget.yml): `winget` | Rust, uv and cargo-install Actions provide tooling; Komac and the manifest helper retain release checks, generation and submission. |

The shared [Flutter Action](../.github/actions/setup-flutter/action.yml) clones
`flutter/flutter@stable` directly into `RUNNER_TEMP/flutter-sdk` (outside
`GITHUB_WORKSPACE`) and lets Flutter bootstrap its native Dart SDK on every
host OS and architecture (macOS, Linux x64/ARM64, and Windows x64/ARM64). This
avoids archive-index gaps on Windows/Linux ARM64 and third-party unpacker
dependencies on Windows, while exposing `FLUTTER_ROOT`, `PUB_CACHE` and the Pub
executable directory for Flutter tooling.

[setup-uv](https://github.com/astral-sh/setup-uv) replaces pip-based installation.
[release-downloader](https://github.com/robinraju/release-downloader) handles
release asset downloads and LLVM-MinGW extraction. Inno Setup uses the latest
stable 7.1.x patch to match Komac main's current
[parser limit](https://github.com/russellbanks/inno/blob/v0.7.6/core/src/lib.rs#L148).
Recheck parser support before increasing the minor version. Silent installation
uses a short PowerShell step.

## Build

Set a positive `BUILD_NUMBER`; the [configured base](app/config.py) is added to it.
Outputs go to sibling `output/`. Use an isolated checkout/output directory.

```shell
export BUILD_NUMBER=1
uv run --project build_scripts python build_scripts/main.py OneXray <system>
```

PowerShell uses `$env:BUILD_NUMBER = "1"`; the build command is otherwise the same.
`--help` lists targets and options.

| `system` | Result / external action |
| --- | --- |
| `ios` | IPA and TestFlight upload. |
| `macos` | Mac App Store package and App Store Connect upload. |
| `macos_se` | Developer ID signed, notarized universal ZIP. |
| `android` | Play internal draft AAB upload and universal APK download. |
| `windows` | EXE + ZIP, or MSIX with `--windows-mode msix`. |
| `linux` | ZIP + DEB + RPM + pacman (`.pkg.tar.zst`) for the host architecture. |

**Apple/Android deployment and notarization are not local checks.** The sequence is
version/pub get → native libraries/Core/Geodata → FFI generation → platform build/package.
`pubspec.yaml` is restored on success or failure. Android passes its effective
build number through the environment, without rewriting Fastfile. Linux collects
only the current version's ZIP/DEB/RPM/pacman artifacts.

Android uploads remain internal drafts and explicitly skip metadata, images,
screenshots and changelogs. Do not set `changes_not_sent_for_review` for this
upload: Play rejects it when the edit is handled automatically. Automatic
parameter rescue remains disabled, so a rejection is not retried with different
review behavior. These skip flags only restrict this invocation's uploads;
they do not isolate changes already pending in Play Console. A normal API
commit can include those changes and affect an active review. Before
dispatching, confirm there are no pending changes or active review, and remove
a production draft being replaced. Keep store copy and images until after the
binary upload, then save them as unsent Console drafts. After upload, recheck
Publishing overview before editing store content. Validate the Play-signed APK
before selecting the new version code for production and submitting changes.

FFI generation runs `dart run tool/ffigen.dart` after refreshing the native
headers. Use the same command from the App root after changing `c/include/` or
the generator configuration; do not edit the generated bindings manually.
The build also runs `dart run tool/generate_pigeon.dart` to keep Dart, Kotlin and
Swift channel bindings aligned with the locked generator, including formatting.

Native outputs and Geodata are refreshed. Apple updates Xcode build numbers;
`macos_se` also replaces `macos/` with `macos_se/`, preserving framework symlinks.
Use a disposable checkout for those operations.

iOS embeds the Widget extension alongside the tunnel extension. The
[deploy lane](../ios/fastlane/Fastfile) fetches and maps a separate Widget
provisioning profile, read-only, as well as the App and tunnel profiles. Configure
all three App IDs for the shared App Group before deploying. Check that the
archive/IPA embeds the Widget extension and its resources; unsigned or Simulator
builds do not validate distribution signing or device Widget availability.

Both macOS projects embed `Contents/Helpers/OneXrayProxyHelper.app` and compile
the same sources from `swift/macOS/ProxyHelper/`. The Runner controls its owned
child through a private socketpair; proxy mode does not activate a VPN extension.
The normal helper uses `net.yuandev.onexray.helper` with the Mac App Store
`OneXraymacOSHelper` profile; SE uses `net.yuandev.onexray.se.helper` with the
Developer ID `OneXraySEmacOSHelper` profile. Each deploy lane fetches/maps its
helper profile alongside the existing App and tunnel profiles, read-only.
The helper uses sandbox inheritance and disables base entitlement injection so
debug signing does not add `get-task-allow`. Verify the embedded profile, both
architectures and nested code signatures in the actual distribution artifacts.

## Linux

The x86_64 and ARM64 jobs each build one Flutter release bundle. Native Fastforge
packages it as ZIP, DEB, RPM and pacman in a single invocation and calculates the
DEB's installed size from its packaged contents.
Artifacts are `OneXray-linux-x86_64.<ext>` and
`OneXray-linux-aarch64.<ext>`, where pacman's extension is `pkg.tar.zst`.
The Build workflow uploads all four formats; Publish requires both architectures'
packages. A failed packager or missing current-version file prevents collection.

The [RPM configuration](../linux/packaging/rpm/make_config.yaml) and
[DEB configuration](../linux/packaging/deb/make_config.yaml) declare their
runtime dependencies. Both packages install the bundle in `/opt/OneXray` and
run `setcap cap_net_admin,cap_net_raw+eip /opt/OneXray/OneXrayCore` on
installation and upgrade. RPM also provides the `onexray` launcher.
The app runs as the normal user. ZIP users set Core capabilities manually
after extraction or replacing Core.

On Fedora, install or update the downloaded package with:

```shell
sudo dnf install ./OneXray-linux-x86_64.rpm
```

Use `OneXray-linux-aarch64.rpm` for ARM64.

The [pacman configuration](../linux/packaging/pacman/make_config.yaml) declares
Arch runtime dependencies and sets Core capabilities in both `post_install` and
`post_upgrade`. Native Fastforge installs the bundle at `/opt/OneXray` and a
package-managed `/usr/bin/OneXray` link; the graphical app runs as the normal user.
Install or update an x86_64 Arch Linux package with:

```shell
sudo pacman -U ./OneXray-linux-x86_64.pkg.tar.zst
```

The ARM64 artifact is `OneXray-linux-aarch64.pkg.tar.zst`. No user configuration
is packaged or removed by installation hooks. Packaging does not change the
Linux runtime baseline: kernel 5.3+, glibc 2.39+, GLib 2.80+ and GTK 3.

## Windows

`--windows-mode exe|msix` selects both packaging and the compiled runtime; default
is `exe`, never a package-identity fallback. `ONEXRAY_WINDOWS_ARCH=x64|arm64` defaults
to the host and requires matching toolchains.

- **EXE/ZIP:** Xray native TUN/Wintun and current-user Startup shortcut. Native
  Fastforge builds both packages from one Flutter release bundle. The Inno
  template uses the marketing version for the installer and selects its allowed
  architecture from the packaged binary. Flutter retains its build number.
- **MSIX:** Vole UWP Provider and Session Host supervise Core through private SOCKS;
  the package uses `VoleStartup`. Run it installed, not as a bare EXE.
- Both modes currently ship the same native file set via [app.cmake](../windows/app.cmake),
  including target MSVC CRT DLLs. ZIP users must extract the complete bundle.
  Never substitute DLLs from System32.

For each build, [windows.py](app/windows.py) downloads the UWP ZIP for the target
architecture from the [Vole releases](https://github.com/YuanDevTeam/Vole/releases).
Local builds default to the latest release; set `ONEXRAY_VOLE_TAG` (and optionally
`ONEXRAY_VOLE_SHA256`) to reproduce a specific release tag and verify its archive
digest. In CI, `release_metadata` resolves the latest Vole release tag and both
architecture SHA-256 digests once per run, writes `vole-tag.txt` and `vole-sha256.txt`,
and passes them to every Windows job so x64/ARM64 and EXE/MSIX share the exact same
Vole release (including across failed-job reruns).
It extracts the runtime files and public headers used for FFI generation. Wintun
is extracted for the selected architecture from its official archive.

The [Scoop manifest and validation guide](../windows/packaging/scoop/README.md)
reuse the stable x64/ARM64 ZIP packages for a proposed Extras listing, including
optional URL protocol registration. Extras acceptance is a separate step.

### MSIX and development signing

MSIX uses `msix:build --build-windows false` to generate assets/manifest, adds VPN
activation, then runs MakeAppx **once**. The temporary double-architecture staging
path is required by msix 3.18 and is removed on success/failure. Bare `msix:create`
does not produce the required VPN package.

Store packages remain unsigned with the production identity. Local signing uses
an existing Code Signing certificate in the current user's `My` store:

```powershell
$certificate = Get-Item "Cert:\CurrentUser\My\<thumbprint>"
$env:BUILD_NUMBER = "1"
$env:ONEXRAY_DEV_SIGN = "1"
$env:ONEXRAY_DEV_CERT_THUMBPRINT = $certificate.Thumbprint
$env:ONEXRAY_DEV_PUBLISHER = $certificate.Subject
uv run --project build_scripts python build_scripts/main.py OneXray windows --windows-mode msix
```

The certificate must have its private key. Trust a self-signed public CER on the
test machine through `LocalMachine\TrustedPeople` with normal administrator
approval, not the Root store. Scripts do not manage certificates or accept PFX
passwords. MakeAppx and, for development builds, SignTool must succeed before
replacing an output. Windows checks signature trust on installation.
Set `ONEXRAY_DEV_SIGN=0` for an unsigned Store build.

Development identity `OneXray.Dev` and profile `OneXray Dev` are separate from
Store identity `YuanDevLLC.OneXray` and profile `OneXray`. No old profile or session
token is adopted or renamed automatically; stop an old active profile before switching. EXE/ZIP and
MSIX are different data/upgrade channels; see [App behavior](../docs/app.md).

## Publishing

Build resolves dependency refs once and checks out those commits in every job.
Only lightweight run/source metadata accompanies packages; local builds do not
collect Git status, tool versions, input hashes or per-platform receipts.
[verify_release.py](verify_release.py) checks the selected successful Build run,
release tag/commit and required channel files, without reading package contents.
Retrying failed jobs can retain successful metadata and packages from an earlier
attempt of the same run. The metadata attempt must be positive and no newer than
the selected successful Build attempt; run/source/repository/tag checks still
apply. If rerunning metadata to resolve dependencies again, rerun its dependent
build jobs together.

- [Publish](../.github/workflows/publish.yml) selects GitHub pre-release files,
  excluding Store packages. When the target includes macOS SE or Windows EXE
  artifacts, [appcast.py](appcast.py) signs `OneXray-macos-universal.zip`
  (`sparkle:os="macos"`, extracting `CFBundleVersion` and `CFBundleShortVersionString`
  from the archived `Info.plist`), `OneXray-windows-amd64.exe` (`windows-x64`)
  and `OneXray-windows-arm64.exe` (`windows-arm64`) with the Ed25519 private key
  in `APP_UPDATE_EDDSA_PRIVATE_KEY`, cross-checks the derived public key against
  both `macos_se/Runner/Info.plist` (`SUPublicEDKey`) and
  `lib/core/app_update/ed25519.dart` (`appUpdateEd25519PublicKey`), and uploads
  `appcast.xml` alongside the release assets. Stable promotion is separate.
  Store the Base64 32-byte Ed25519 private seed in the `YuanDevTeam`
  organization secret `APP_UPDATE_EDDSA_PRIVATE_KEY` (scoped to `OneXray`) and
  keep the matching Base64 32-byte public key in both
  `macos_se/Runner/Info.plist` and `lib/core/app_update/ed25519.dart`.

  In `macos_se`, Sparkle 2 (`2.11.0`) is integrated via SwiftPM exclusively in
  `macos_se/Runner.xcodeproj` (never in `pubspec.yaml` or `macos/`), using
  `SUEnableInstallerLauncherService = true` and the `$(PRODUCT_BUNDLE_IDENTIFIER)-spks` /
  `-spki` mach-lookup sandbox exceptions; [Fastfile](../macos_se/fastlane/Fastfile)
  verifies (and if needed inside-out signs without `--deep`) Sparkle's nested
  XPC/helper binaries with Developer ID + Hardened Runtime before notarization.
  On Windows EXE, [inno_setup.iss](../windows/packaging/exe/inno_setup.iss)
  preserves silent winget installs (`skipifsilent`) and relaunches `OneXray.exe`
  after silent in-app updates only when passed `/ONEXRAY_RELAUNCH=1`.
- [Microsoft Store](../.github/workflows/publish-microsoft-store.yml) selects x64
  and ARM64 MSIX files for MakeAppx bundling; Partner Center submission is manual.
- [WinGet](../.github/workflows/update-winget.yml) uses stable published EXE assets.
  [cargo-install](https://github.com/baptiste0928/cargo-install) builds Komac from
  upstream `main` with stable Rust and `locked: true`, using that branch's Cargo
  lockfile. The Action resolves `main` on each run and caches binaries by the
  resolved revision.
  The workflow pipes `komac update --dry-run` output through `awk` to save separate
  YAML files by manifest type and locale; dry-run returns before handling `--output`.
  [winget_manifest.py](winget_manifest.py) retains identity, release URL and user
  installation policy checks and validates each file against Microsoft's JSON
  schema for its declared `ManifestVersion`. Files of the same type and schema version
  share one schema download. Komac supplies `InstallerSha256`. Before submission,
  `komac sync-fork` updates the organization fork using the same PAT and
  `KOMAC_FORK_OWNER` as the final submit. Fork synchronization changes GitHub;
  the final Komac submit opens an external PR. Use `--dry-run` for local validation.

For script checks, run `python -m unittest discover -s tests` from `build_scripts/`.
Tests simulate external packagers; they do not prove signed installation, VPN,
upgrade or other-host acceptance. Those remain separate platform checks.
