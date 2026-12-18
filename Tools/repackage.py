#!/usr/bin/env python3
"""Validate one RootHide project and create a gzip-compressed Sileo deb."""

from __future__ import annotations

import bz2
import gzip
import io
import lzma
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import struct
import subprocess
import sys
import tarfile
import zipfile


PROJECTS = {
    "BackgroundToolkit": {
        "package": "com.colorblack.backgroundtoolkit",
        "binaries": {
            "TombstoneGuard.dylib",
            "MemoryBalance.dylib",
            "TombstoneGuardRecovery",
            "BackgroundToolkitPrefs",
        },
        "filters": {
            "TombstoneGuard.plist": "com.apple.SpringBoard",
            "MemoryBalance.plist": "com.apple.UIKit",
        },
        "maintainers": {"postinst", "prerm"},
    },
}


def ar_entries(raw: bytes) -> tuple[list[str], dict[str, bytes]]:
    if raw[:8] != b"!<arch>\n":
        raise SystemExit("Not a Debian ar archive")
    position = 8
    order: list[str] = []
    members: dict[str, bytes] = {}
    while position + 60 <= len(raw):
        header = raw[position : position + 60]
        name = header[:16].decode().strip().rstrip("/")
        size = int(header[48:58].decode().strip())
        members[name] = raw[position + 60 : position + 60 + size]
        order.append(name)
        position += 60 + size + (size % 2)
    return order, members


def decompress(blob: bytes) -> bytes:
    if blob[:2] == b"\x1f\x8b":
        return gzip.decompress(blob)
    if blob[:6] == b"\xfd7zXZ\x00":
        return lzma.decompress(blob, format=lzma.FORMAT_XZ)
    if blob[:3] == b"BZh":
        return bz2.decompress(blob)
    if blob[:4] == b"\x28\xb5\x2f\xfd":
        return subprocess.run(["zstd", "-d", "-c"], input=blob, capture_output=True, check=True).stdout
    if blob[:3] == b"\x5d\x00\x00":
        return lzma.decompress(blob, format=lzma.FORMAT_ALONE)
    if len(blob) > 262 and blob[257:262] == b"ustar":
        return blob
    raise SystemExit(f"Unknown tar compression: {blob[:12].hex()}")


def find_member(order: list[str], stem: str) -> str:
    for suffix in (".gz", ".xz", ".zst", ".bz2", ".lzma", ""):
        if stem + suffix in order:
            return stem + suffix
    raise SystemExit(f"Missing {stem}; ar members: {order}")


def thin_images(blob: bytes) -> list[tuple[int, int, bytes]]:
    magic = blob[:4]
    if magic in (b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"):
        endian = ">" if magic == b"\xca\xfe\xba\xbe" else "<"
        count = struct.unpack_from(endian + "I", blob, 4)[0]
        images = []
        for index in range(count):
            cpu, sub, offset, size, _ = struct.unpack_from(endian + "IIIII", blob, 8 + index * 20)
            images.append((cpu, sub, blob[offset : offset + size]))
        return images
    if magic in (b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf"):
        endian = "<" if magic == b"\xcf\xfa\xed\xfe" else ">"
        cpu, sub = struct.unpack_from(endian + "II", blob, 4)
        return [(cpu, sub, blob)]
    raise SystemExit(f"Unknown Mach-O magic: {magic.hex()}")


def validate_binary(name: str, blob: bytes) -> None:
    images = thin_images(blob)
    subtypes = {sub & 0xFF for cpu, sub, _ in images if cpu & 0x01000000}
    if not {0, 2}.issubset(subtypes):
        raise SystemExit(f"{name}: expected arm64 and arm64e, got {subtypes}")
    for cpu, sub, image in images:
        if not (cpu & 0x01000000):
            continue
        if (sub & 0xFF) == 2 and not (sub & 0x80000000):
            raise SystemExit(f"{name}: arm64e uses legacy ABI v1")
        if image[:4] != b"\xcf\xfa\xed\xfe":
            raise SystemExit(f"{name}: expected little-endian 64-bit Mach-O")
        command_count = struct.unpack_from("<I", image, 16)[0]
        offset = 32
        signed = False
        for _ in range(command_count):
            command, command_size = struct.unpack_from("<II", image, offset)
            if command_size < 8:
                raise SystemExit(f"{name}: invalid load command size")
            if command == 0x1D:
                signed = True
            offset += command_size
        if not signed:
            raise SystemExit(f"{name}: missing LC_CODE_SIGNATURE")
    print(f"OK binary {name}: arm64 + arm64e ABI v2, signature block present")


def normalize_tar(blob: bytes) -> bytes:
    source = tarfile.open(fileobj=io.BytesIO(blob))
    output = io.BytesIO()
    with tarfile.open(fileobj=output, mode="w", format=tarfile.USTAR_FORMAT) as target:
        for member in source.getmembers():
            member.mtime = 0
            member.uid = member.gid = 0
            member.uname = member.gname = ""
            if member.isfile():
                target.addfile(member, io.BytesIO(source.extractfile(member).read()))
            else:
                target.addfile(member)
    return output.getvalue()


def ar_entry(name: str, blob: bytes) -> bytes:
    header = "%-16s%-12d%-6d%-6d%-8o%-10d`\n" % (name + "/", 0, 0, 0, 0o644, len(blob))
    if len(header) != 60:
        raise AssertionError(header)
    return header.encode() + blob + (b"\n" if len(blob) % 2 else b"")


def package_staging(root: Path) -> Path:
    staging = root / ".theos" / "_"
    debian = staging / "DEBIAN"
    if not (debian / "control").is_file():
        raise SystemExit(f"{root}: no valid .theos/_/DEBIAN/control")

    def metadata(member: tarfile.TarInfo) -> tarfile.TarInfo:
        member.mtime = 0
        member.uid = member.gid = 0
        member.uname = member.gname = ""
        return member

    control_buffer = io.BytesIO()
    with tarfile.open(fileobj=control_buffer, mode="w", format=tarfile.USTAR_FORMAT) as archive:
        archive.add(debian, arcname=".", recursive=True, filter=metadata)
    data_buffer = io.BytesIO()
    with tarfile.open(fileobj=data_buffer, mode="w", format=tarfile.USTAR_FORMAT) as archive:
        for child in staging.iterdir():
            if child.name != "DEBIAN":
                archive.add(child, arcname="./" + child.name, recursive=True, filter=metadata)

    packages = root / "packages"
    packages.mkdir(exist_ok=True)
    output = packages / "staged.deb"
    raw = b"!<arch>\n" + ar_entry("debian-binary", b"2.0\n")
    raw += ar_entry("control.tar.gz", gzip.compress(control_buffer.getvalue(), 9, mtime=0))
    raw += ar_entry("data.tar.gz", gzip.compress(data_buffer.getvalue(), 9, mtime=0))
    output.write_bytes(raw)
    return output


def main() -> None:
    if len(sys.argv) != 2 or sys.argv[1] not in PROJECTS:
        raise SystemExit("Usage: repackage.py BackgroundToolkit")
    name = sys.argv[1]
    config = PROJECTS[name]
    root = Path(__file__).resolve().parents[1]
    packages = sorted((root / "packages").glob("*.deb"), key=os.path.getmtime)
    source_path = packages[-1] if packages else package_staging(root)
    order, members = ar_entries(source_path.read_bytes())
    control_tar = tarfile.open(fileobj=io.BytesIO(decompress(members[find_member(order, "control.tar")])))
    data_tar = tarfile.open(fileobj=io.BytesIO(decompress(members[find_member(order, "data.tar")])))

    control_names = control_tar.getnames()
    control_name = "./control" if "./control" in control_names else "control"
    control_text = control_tar.extractfile(control_name).read().decode()
    if f"Package: {config['package']}" not in control_text:
        raise SystemExit("Unexpected package identifier")
    if "Architecture: iphoneos-arm64e" not in control_text:
        raise SystemExit("RootHide package must use iphoneos-arm64e")
    for script in config["maintainers"]:
        script_name = "./" + script if "./" + script in control_names else script
        if script_name not in control_names or not (control_tar.getmember(script_name).mode & 0o111):
            raise SystemExit(f"Missing executable maintainer script: {script}")
    version = re.search(r"^Version:\s*(\S+)", control_text, re.MULTILINE)
    if not version:
        raise SystemExit("Missing package version")

    found_binaries = set()
    found_filters = {}
    payload: dict[str, tuple[tarfile.TarInfo, bytes]] = {}
    payload_files = {}
    for member in data_tar.getmembers():
        path = PurePosixPath(member.name)
        normalized = member.name[2:] if member.name.startswith("./") else member.name
        if normalized and normalized != "Library" and not normalized.startswith("Library/"):
            raise SystemExit(f"Non-RootHide payload path: {member.name}")
        if not member.isfile():
            continue
        blob = data_tar.extractfile(member).read()
        payload[member.name] = (member, blob)
        payload_files[normalized] = blob
        if path.name in config["binaries"]:
            found_binaries.add(path.name)
            validate_binary(path.name, blob)
        if path.name in config["filters"] and "DynamicLibraries" in path.parts:
            found_filters[path.name] = blob.decode()
    if found_binaries != config["binaries"]:
        raise SystemExit(f"Missing binaries: {sorted(config['binaries'] - found_binaries)}")
    if set(found_filters) != set(config["filters"]):
        raise SystemExit(f"Missing filters: {sorted(set(config['filters']) - set(found_filters))}")
    for filter_name, target in config["filters"].items():
        targets = re.findall(r'"([A-Za-z0-9_.-]+)"', found_filters[filter_name])
        if targets != [target]:
            raise SystemExit(f"{filter_name}: expected only {target}, got {targets}")

    entry_path = "Library/PreferenceLoader/Preferences/BackgroundToolkit.plist"
    root_path = "Library/PreferenceBundles/BackgroundToolkitPrefs.bundle/Root.plist"
    info_path = "Library/PreferenceBundles/BackgroundToolkitPrefs.bundle/Info.plist"
    required_settings = {entry_path, root_path, info_path}
    if not required_settings.issubset(payload_files):
        raise SystemExit(f"Missing settings files: {sorted(required_settings - set(payload_files))}")
    entry = plistlib.loads(payload_files[entry_path]).get("entry")
    if not isinstance(entry, dict) or entry.get("bundle") != "BackgroundToolkitPrefs" \
            or entry.get("detail") != "BTRootListController" or entry.get("cell") != "PSLinkCell":
        raise SystemExit("Invalid unified PreferenceLoader entry")
    if entry.get("icon") != "icon.png" \
            or "Library/PreferenceBundles/BackgroundToolkitPrefs.bundle/icon.png" not in payload_files:
        raise SystemExit("PreferenceLoader icon is missing")
    info = plistlib.loads(payload_files[info_path])
    if info.get("CFBundleExecutable") != "BackgroundToolkitPrefs" \
            or info.get("NSPrincipalClass") != "BTRootListController":
        raise SystemExit("Preference bundle executable or principal class mismatch")
    items = plistlib.loads(payload_files[root_path]).get("items", [])
    keys = {item.get("key") for item in items if isinstance(item, dict)}
    required_keys = {"ProtectedApps", "TGSelectedApps", "MBSelectedApps"}
    if not required_keys.issubset(keys):
        raise SystemExit(f"Settings page is missing app lists: {sorted(required_keys - keys)}")
    if not any(isinstance(item, dict) and item.get("action") == "resumeAllNow" for item in items):
        raise SystemExit("Settings page is missing the recovery action")
    for old_entry in ("TombstoneGuard.plist", "MemoryBalance.plist"):
        old_path = f"Library/PreferenceLoader/Preferences/{old_entry}"
        if old_path in payload_files:
            raise SystemExit(f"Stale preference entry must not be packaged: {old_path}")

    dist = root / "dist"
    dist.mkdir(exist_ok=True)
    output = dist / f"{name}-{version.group(1)}-RootHide.deb"
    control_blob = normalize_tar(decompress(members[find_member(order, "control.tar")]))
    data_blob = normalize_tar(decompress(members[find_member(order, "data.tar")]))
    raw = b"!<arch>\n" + ar_entry("debian-binary", b"2.0\n")
    raw += ar_entry("control.tar.gz", gzip.compress(control_blob, 9, mtime=0))
    raw += ar_entry("data.tar.gz", gzip.compress(data_blob, 9, mtime=0))
    output.write_bytes(raw)

    modules = dist / f"{name}-modules.zip"
    with zipfile.ZipFile(modules, "w", zipfile.ZIP_DEFLATED) as archive:
        for member_name, (_, blob) in payload.items():
            member_path = PurePosixPath(member_name)
            is_binary = member_path.name in config["binaries"]
            is_filter = member_path.name in config["filters"] and "DynamicLibraries" in member_path.parts
            if is_binary or is_filter:
                archive.writestr(PurePosixPath(member_name).name, blob)
    print(f"Wrote {output}")
    print(f"Wrote {modules}")


if __name__ == "__main__":
    main()
