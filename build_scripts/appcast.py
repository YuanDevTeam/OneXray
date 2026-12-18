#!/usr/bin/env python3
"""Generate, sign, and verify OneXray Sparkle/Windows appcast.xml with Ed25519."""

from __future__ import annotations

import argparse
import base64
import datetime
import email.utils
import hashlib
import os
import plistlib
import re
import secrets
import sys
import xml.etree.ElementTree as ET
import zipfile
from dataclasses import dataclass
from pathlib import Path

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
DEFAULT_REPOSITORY = "YuanDevTeam/OneXray"
DEFAULT_SECRET_NAME = "APP_UPDATE_EDDSA_PRIVATE_KEY"
DEFAULT_MACOS_MIN_VERSION = "13.0"
_CHUNK_SIZE = 65536

_MACOS_INFO_PLIST_REL = Path("macos_se/Runner/Info.plist")
_DART_PUBLIC_KEY_REL = Path("lib/core/app_update/ed25519.dart")
_DART_PUBLIC_KEY_PATTERN = re.compile(
    r"(const\s+String\s+appUpdateEd25519PublicKey\s*=\s*')([^']*)(';)"
)

# ---------------------------------------------------------------------------
# Pure-Python RFC 8032 Ed25519 (byte-compatible with Sparkle 2 ed25519-sparkle)
# ---------------------------------------------------------------------------

_P = (1 << 255) - 19
_L = (1 << 252) + 27742317777372353535851937790883648493
_D = (-121665 * pow(121666, _P - 2, _P)) % _P
_I = pow(2, (_P - 1) // 4, _P)
_IDENTITY = (0, 1, 1, 0)


def _recover_x(y: int, sign: int) -> int | None:
    if y >= _P:
        return None
    x2 = ((y * y - 1) * pow(_D * y * y + 1, _P - 2, _P)) % _P
    if x2 == 0:
        return None if sign else 0
    x = pow(x2, (_P + 3) // 8, _P)
    if (x * x - x2) % _P != 0:
        x = (x * _I) % _P
    if (x * x - x2) % _P != 0:
        return None
    if (x & 1) != sign:
        x = _P - x
    return x


_BY = (4 * pow(5, _P - 2, _P)) % _P
_BX = _recover_x(_BY, 0)
assert _BX is not None
_BASE_POINT = (_BX, _BY, 1, (_BX * _BY) % _P)


def _point_add(
    p1: tuple[int, int, int, int], p2: tuple[int, int, int, int]
) -> tuple[int, int, int, int]:
    x1, y1, z1, t1 = p1
    x2, y2, z2, t2 = p2
    a = ((y1 - x1) * (y2 - x2)) % _P
    b = ((y1 + x1) * (y2 + x2)) % _P
    c = (2 * t1 * t2 * _D) % _P
    d = (2 * z1 * z2) % _P
    e = (b - a) % _P
    f = (d - c) % _P
    g = (d + c) % _P
    h = (b + a) % _P
    return ((e * f) % _P, (g * h) % _P, (f * g) % _P, (e * h) % _P)


def _point_mul(scalar: int, point: tuple[int, int, int, int]) -> tuple[int, int, int, int]:
    result = _IDENTITY
    addend = point
    while scalar > 0:
        if scalar & 1:
            result = _point_add(result, addend)
        addend = _point_add(addend, addend)
        scalar >>= 1
    return result


def _point_equal(
    p1: tuple[int, int, int, int], p2: tuple[int, int, int, int]
) -> bool:
    x1, y1, z1, _ = p1
    x2, y2, z2, _ = p2
    return (x1 * z2 - x2 * z1) % _P == 0 and (y1 * z2 - y2 * z1) % _P == 0


def _point_encode(point: tuple[int, int, int, int]) -> bytes:
    x, y, z, _ = point
    zinv = pow(z, _P - 2, _P)
    x_aff = (x * zinv) % _P
    y_aff = (y * zinv) % _P
    encoded = bytearray(y_aff.to_bytes(32, "little"))
    encoded[31] |= (x_aff & 1) << 7
    return bytes(encoded)


def _point_decode(encoded: bytes) -> tuple[int, int, int, int] | None:
    if len(encoded) != 32:
        return None
    y = int.from_bytes(encoded, "little") & ((1 << 255) - 1)
    sign = encoded[31] >> 7
    x = _recover_x(y, sign)
    if x is None:
        return None
    return (x, y, 1, (x * y) % _P)


def _expand_seed(seed: bytes) -> tuple[int, bytes]:
    if len(seed) != 32:
        raise ValueError("Ed25519 private seed must be 32 bytes")
    digest = hashlib.sha512(seed).digest()
    scalar_bytes = bytearray(digest[:32])
    scalar_bytes[0] &= 248
    scalar_bytes[31] &= 63
    scalar_bytes[31] |= 64
    return int.from_bytes(scalar_bytes, "little"), digest[32:]


def generate_seed() -> bytes:
    return secrets.token_bytes(32)


def public_key_from_seed(seed: bytes) -> bytes:
    scalar, _ = _expand_seed(seed)
    return _point_encode(_point_mul(scalar, _BASE_POINT))


def decode_private_seed(encoded: str) -> bytes:
    raw = base64.b64decode(encoded.strip().encode("ascii"), validate=True)
    if len(raw) == 32:
        return raw
    if len(raw) == 64:
        seed, pub = raw[:32], raw[32:]
        if public_key_from_seed(seed) != pub:
            raise ValueError("64-byte Ed25519 key has mismatched public key suffix")
        return seed
    raise ValueError(
        f"Unsupported Ed25519 private key length: {len(raw)} bytes (expected 32 or 64)"
    )


def decode_public_key(encoded: str) -> bytes:
    raw = base64.b64decode(encoded.strip().encode("ascii"), validate=True)
    if len(raw) != 32 or _point_decode(raw) is None:
        raise ValueError("Invalid base64 Ed25519 public key")
    return raw


def encode_b64(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii")


def sign_bytes(message: bytes, seed: bytes) -> bytes:
    scalar, prefix = _expand_seed(seed)
    public_key = _point_encode(_point_mul(scalar, _BASE_POINT))
    r = int.from_bytes(hashlib.sha512(prefix + message).digest(), "little") % _L
    r_encoded = _point_encode(_point_mul(r, _BASE_POINT))
    k = (
        int.from_bytes(hashlib.sha512(r_encoded + public_key + message).digest(), "little")
        % _L
    )
    s = (r + k * scalar) % _L
    return r_encoded + s.to_bytes(32, "little")


def verify_bytes(message: bytes, signature: bytes, public_key: bytes) -> bool:
    if len(signature) != 64 or len(public_key) != 32:
        return False
    r_point = _point_decode(signature[:32])
    a_point = _point_decode(public_key)
    if r_point is None or a_point is None:
        return False
    s = int.from_bytes(signature[32:], "little")
    if s >= _L:
        return False
    k = (
        int.from_bytes(
            hashlib.sha512(signature[:32] + public_key + message).digest(), "little"
        )
        % _L
    )
    lhs = _point_mul(s, _BASE_POINT)
    rhs = _point_add(r_point, _point_mul(k, a_point))
    return _point_equal(lhs, rhs)


def sign_file(path: Path, seed: bytes) -> bytes:
    scalar, prefix = _expand_seed(seed)
    public_key = _point_encode(_point_mul(scalar, _BASE_POINT))

    h_r = hashlib.sha512(prefix)
    with path.open("rb") as handle:
        while chunk := handle.read(_CHUNK_SIZE):
            h_r.update(chunk)
    r = int.from_bytes(h_r.digest(), "little") % _L
    r_encoded = _point_encode(_point_mul(r, _BASE_POINT))

    h_k = hashlib.sha512(r_encoded)
    h_k.update(public_key)
    with path.open("rb") as handle:
        while chunk := handle.read(_CHUNK_SIZE):
            h_k.update(chunk)
    k = int.from_bytes(h_k.digest(), "little") % _L
    s = (r + k * scalar) % _L
    return r_encoded + s.to_bytes(32, "little")


def verify_file(path: Path, signature: bytes, public_key: bytes) -> bool:
    if len(signature) != 64 or len(public_key) != 32:
        return False
    r_point = _point_decode(signature[:32])
    a_point = _point_decode(public_key)
    if r_point is None or a_point is None:
        return False
    s = int.from_bytes(signature[32:], "little")
    if s >= _L:
        return False

    h_k = hashlib.sha512(signature[:32])
    h_k.update(public_key)
    with path.open("rb") as handle:
        while chunk := handle.read(_CHUNK_SIZE):
            h_k.update(chunk)
    k = int.from_bytes(h_k.digest(), "little") % _L
    lhs = _point_mul(s, _BASE_POINT)
    rhs = _point_add(r_point, _point_mul(k, a_point))
    return _point_equal(lhs, rhs)


# ---------------------------------------------------------------------------
# Repository public-key sync & validation
# ---------------------------------------------------------------------------


def read_repo_public_keys(repo_root: Path) -> tuple[str, str]:
    plist_path = repo_root / _MACOS_INFO_PLIST_REL
    with plist_path.open("rb") as handle:
        plist = plistlib.load(handle)
    macos_key = str(plist.get("SUPublicEDKey", "")).strip()

    dart_path = repo_root / _DART_PUBLIC_KEY_REL
    dart_text = dart_path.read_text(encoding="utf-8")
    match = _DART_PUBLIC_KEY_PATTERN.search(dart_text)
    if match is None:
        raise ValueError(f"appUpdateEd25519PublicKey constant not found in {dart_path}")
    dart_key = match.group(2).strip()
    return macos_key, dart_key


def write_repo_public_keys(repo_root: Path, public_key_b64: str) -> None:
    decode_public_key(public_key_b64)

    plist_path = repo_root / _MACOS_INFO_PLIST_REL
    plist_text = plist_path.read_text(encoding="utf-8")
    key_pattern = re.compile(
        r"(<key>SUPublicEDKey</key>\s*<string>)([^<]*)(</string>)"
    )
    if key_pattern.search(plist_text):
        updated_plist = key_pattern.sub(rf"\g<1>{public_key_b64}\g<3>", plist_text, count=1)
    else:
        raise ValueError(f"SUPublicEDKey entry not found in {plist_path}")
    plist_path.write_text(updated_plist, encoding="utf-8")

    dart_path = repo_root / _DART_PUBLIC_KEY_REL
    dart_text = dart_path.read_text(encoding="utf-8")
    if _DART_PUBLIC_KEY_PATTERN.search(dart_text) is None:
        raise ValueError(f"appUpdateEd25519PublicKey constant not found in {dart_path}")
    updated_dart = _DART_PUBLIC_KEY_PATTERN.sub(
        rf"\g<1>{public_key_b64}\g<3>", dart_text, count=1
    )
    dart_path.write_text(updated_dart, encoding="utf-8")


def verify_repo_public_keys(repo_root: Path, expected_public_key_b64: str) -> None:
    decode_public_key(expected_public_key_b64)
    macos_key, dart_key = read_repo_public_keys(repo_root)
    if macos_key != expected_public_key_b64:
        raise ValueError(
            "macos_se/Runner/Info.plist SUPublicEDKey does not match the signing private key"
        )
    if dart_key != expected_public_key_b64:
        raise ValueError(
            "lib/core/app_update/ed25519.dart appUpdateEd25519PublicKey does not match "
            "the signing private key"
        )


# ---------------------------------------------------------------------------
# Appcast generation & verification
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class AppcastItem:
    os_name: str
    version: str
    short_version: str
    download_url: str
    length: int
    ed_signature: str
    minimum_system_version: str | None = None


def read_macos_bundle_metadata(zip_path: Path) -> tuple[str, str, str]:
    with zipfile.ZipFile(zip_path, "r") as archive:
        plist_names = [
            name
            for name in archive.namelist()
            if name.endswith(".app/Contents/Info.plist") and name.count("/") == 2
        ]
        if len(plist_names) != 1:
            raise ValueError(
                f"Expected exactly one top-level .app/Contents/Info.plist in {zip_path}, "
                f"found {plist_names}"
            )
        plist = plistlib.loads(archive.read(plist_names[0]))

    bundle_version = str(plist.get("CFBundleVersion", "")).strip()
    short_version = str(plist.get("CFBundleShortVersionString", "")).strip()
    min_system_version = str(
        plist.get("LSMinimumSystemVersion", DEFAULT_MACOS_MIN_VERSION)
    ).strip() or DEFAULT_MACOS_MIN_VERSION

    if not bundle_version or bundle_version == "0":
        raise ValueError(
            f"Invalid CFBundleVersion in {zip_path}: {bundle_version!r}"
        )
    if not short_version:
        raise ValueError(f"Missing CFBundleShortVersionString in {zip_path}")
    return bundle_version, short_version, min_system_version


def build_appcast_xml(
    *,
    items: list[AppcastItem],
    tag: str,
    repository: str = DEFAULT_REPOSITORY,
    pub_date: str | None = None,
) -> str:
    if not items:
        raise ValueError("Appcast requires at least one item")
    if pub_date is None:
        pub_date = email.utils.format_datetime(
            datetime.datetime.now(datetime.timezone.utc)
        )

    ET.register_namespace("sparkle", SPARKLE_NS)
    rss = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "OneXray"
    ET.SubElement(channel, "link").text = f"https://github.com/{repository}/releases"
    ET.SubElement(channel, "description").text = "OneXray release feed"
    ET.SubElement(channel, "language").text = "en"

    release_url = f"https://github.com/{repository}/releases/tag/{tag}"
    for item in items:
        elem = ET.SubElement(channel, "item")
        ET.SubElement(elem, "title").text = f"OneXray {item.short_version}"
        ET.SubElement(elem, "pubDate").text = pub_date
        ET.SubElement(elem, "link").text = release_url
        ET.SubElement(elem, f"{{{SPARKLE_NS}}}version").text = item.version
        ET.SubElement(elem, f"{{{SPARKLE_NS}}}shortVersionString").text = item.short_version
        if item.minimum_system_version:
            ET.SubElement(
                elem, f"{{{SPARKLE_NS}}}minimumSystemVersion"
            ).text = item.minimum_system_version
        ET.SubElement(
            elem,
            "enclosure",
            {
                "url": item.download_url,
                "length": str(item.length),
                "type": "application/octet-stream",
                f"{{{SPARKLE_NS}}}os": item.os_name,
                f"{{{SPARKLE_NS}}}edSignature": item.ed_signature,
            },
        )

    ET.indent(rss, space="  ")
    return '<?xml version="1.0" encoding="utf-8"?>\n' + ET.tostring(
        rss, encoding="unicode"
    ) + "\n"


def _resolve_target(artifacts_dir: Path, target: str | None) -> str:
    if target is not None:
        return target
    target_file = artifacts_dir / "release-metadata" / "target.txt"
    if target_file.is_file():
        return target_file.read_text(encoding="utf-8").strip()
    return "all"


def generate_appcast(
    *,
    artifacts_dir: Path,
    tag: str,
    output_path: Path,
    seed: bytes,
    repository: str = DEFAULT_REPOSITORY,
    repo_root: Path | None = None,
    target: str | None = None,
    pub_date: str | None = None,
) -> Path | None:
    if not tag.startswith("v") or len(tag) < 2:
        raise ValueError(f"Release tag must start with 'v': {tag}")
    version = tag[1:]

    resolved_target = _resolve_target(artifacts_dir, target)
    include_macos = resolved_target in ("all", "macos")
    include_windows = resolved_target in ("all", "windows")
    if not include_macos and not include_windows:
        return None

    public_key = public_key_from_seed(seed)
    public_key_b64 = encode_b64(public_key)
    if repo_root is not None:
        verify_repo_public_keys(repo_root, public_key_b64)

    base_download_url = f"https://github.com/{repository}/releases/download/{tag}"
    items: list[AppcastItem] = []

    if include_macos:
        macos_zip = artifacts_dir / "macos_se" / "OneXray-macos-universal.zip"
        if not macos_zip.is_file():
            raise FileNotFoundError(f"Missing macOS SE archive: {macos_zip}")
        bundle_version, short_version, min_sys = read_macos_bundle_metadata(macos_zip)
        if short_version != version:
            raise ValueError(
                f"macOS SE CFBundleShortVersionString ({short_version}) does not match "
                f"release tag version ({version})"
            )
        signature = sign_file(macos_zip, seed)
        if not verify_file(macos_zip, signature, public_key):
            raise RuntimeError("Self-verification failed for macOS SE archive")
        items.append(
            AppcastItem(
                os_name="macos",
                version=bundle_version,
                short_version=short_version,
                download_url=f"{base_download_url}/OneXray-macos-universal.zip",
                length=macos_zip.stat().st_size,
                ed_signature=encode_b64(signature),
                minimum_system_version=min_sys,
            )
        )

    if include_windows:
        windows_assets = (
            ("windows-x64", artifacts_dir / "windows-x64" / "OneXray-windows-amd64.exe"),
            ("windows-arm64", artifacts_dir / "windows-arm64" / "OneXray-windows-arm64.exe"),
        )
        for os_name, exe_path in windows_assets:
            if not exe_path.is_file():
                raise FileNotFoundError(f"Missing Windows EXE installer: {exe_path}")
            signature = sign_file(exe_path, seed)
            if not verify_file(exe_path, signature, public_key):
                raise RuntimeError(f"Self-verification failed for {exe_path.name}")
            items.append(
                AppcastItem(
                    os_name=os_name,
                    version=version,
                    short_version=version,
                    download_url=f"{base_download_url}/{exe_path.name}",
                    length=exe_path.stat().st_size,
                    ed_signature=encode_b64(signature),
                )
            )

    xml_text = build_appcast_xml(
        items=items,
        tag=tag,
        repository=repository,
        pub_date=pub_date,
    )
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(xml_text, encoding="utf-8")
    return output_path


def verify_appcast_against_files(
    *,
    appcast_path: Path,
    artifacts_dir: Path,
    public_key_b64: str,
) -> list[str]:
    public_key = decode_public_key(public_key_b64)
    root = ET.fromstring(appcast_path.read_text(encoding="utf-8"))
    verified: list[str] = []

    asset_paths = {
        "macos": artifacts_dir / "macos_se" / "OneXray-macos-universal.zip",
        "windows-x64": artifacts_dir / "windows-x64" / "OneXray-windows-amd64.exe",
        "windows-arm64": artifacts_dir / "windows-arm64" / "OneXray-windows-arm64.exe",
    }

    for item in root.findall("./channel/item"):
        enclosure = item.find("enclosure")
        if enclosure is None:
            raise ValueError("Appcast item missing enclosure")
        os_name = enclosure.get(f"{{{SPARKLE_NS}}}os", "")
        sig_b64 = enclosure.get(f"{{{SPARKLE_NS}}}edSignature", "")
        length_text = enclosure.get("length", "")
        if os_name not in asset_paths:
            raise ValueError(f"Unknown sparkle:os value: {os_name!r}")
        asset = asset_paths[os_name]
        if not asset.is_file():
            raise FileNotFoundError(f"Missing artifact for {os_name}: {asset}")
        if int(length_text) != asset.stat().st_size:
            raise ValueError(f"Length mismatch for {os_name}")
        signature = base64.b64decode(sig_b64.encode("ascii"), validate=True)
        if not verify_file(asset, signature, public_key):
            raise ValueError(f"Invalid Ed25519 signature for {os_name}")
        verified.append(os_name)

    if not verified:
        raise ValueError("Appcast contained no verifiable items")
    return verified


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------


def _default_repo_root() -> Path:
    return Path(__file__).resolve().parents[1]


def _cmd_generate(args: argparse.Namespace) -> int:
    resolved_target = _resolve_target(args.artifacts, args.target)
    if resolved_target not in ("all", "macos", "windows"):
        return 0
    key_b64 = os.environ.get(args.private_key_env, "").strip()
    if not key_b64:
        raise ValueError(
            f"Missing Ed25519 private key in environment variable {args.private_key_env}"
        )
    seed = decode_private_seed(key_b64)
    repo_root = None if args.skip_repo_key_check else args.repo_root
    result = generate_appcast(
        artifacts_dir=args.artifacts,
        tag=args.tag,
        output_path=args.output,
        seed=seed,
        repository=args.repository,
        repo_root=repo_root,
        target=resolved_target,
    )
    if result is not None:
        print(str(result))
    return 0


def _cmd_verify(args: argparse.Namespace) -> int:
    if args.public_key:
        pub_b64 = args.public_key.strip()
    else:
        macos_key, dart_key = read_repo_public_keys(args.repo_root)
        if not macos_key or macos_key != dart_key:
            raise ValueError("Repository public keys are missing or mismatched")
        pub_b64 = macos_key
    verified = verify_appcast_against_files(
        appcast_path=args.appcast,
        artifacts_dir=args.artifacts,
        public_key_b64=pub_b64,
    )
    print("Verified appcast items: " + ", ".join(verified))
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    gen = subparsers.add_parser("generate", help="Generate signed appcast.xml from build artifacts")
    gen.add_argument("artifacts", type=Path)
    gen.add_argument("--tag", required=True)
    gen.add_argument("--output", type=Path, required=True)
    gen.add_argument("--repository", default=DEFAULT_REPOSITORY)
    gen.add_argument("--repo-root", type=Path, default=_default_repo_root())
    gen.add_argument("--target", default=None)
    gen.add_argument("--private-key-env", default=DEFAULT_SECRET_NAME)
    gen.add_argument("--skip-repo-key-check", action="store_true")
    gen.set_defaults(handler=_cmd_generate)

    verify = subparsers.add_parser("verify", help="Verify an appcast.xml against local artifacts")
    verify.add_argument("appcast", type=Path)
    verify.add_argument("artifacts", type=Path)
    verify.add_argument("--public-key", default=None)
    verify.add_argument("--repo-root", type=Path, default=_default_repo_root())
    verify.set_defaults(handler=_cmd_verify)

    args = parser.parse_args(argv)
    return args.handler(args)


if __name__ == "__main__":
    sys.exit(main())
