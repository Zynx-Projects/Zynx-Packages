#!/usr/bin/env python3
"""Generate deterministic index.json, VERSION_INFO.txt, and optional Markdown summary
for verified Zynx-Packages cross-platform .zp release artifacts.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import re
import struct
import sys
from typing import Dict, List, Optional, Tuple

_SCRIPTS_DIR = pathlib.Path(__file__).resolve().parent
if str(_SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(_SCRIPTS_DIR))

import semver  # noqa: E402

EXPECTED_TARGETS = ("linux-x64", "macos-arm64", "windows-x64")
GLOBAL_VER_RE = re.compile(r"^V(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$")
STABLE_ZYNX_VER_RE = re.compile(r"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$")


def parse_manifest(manifest_path: pathlib.Path) -> Dict[str, object]:
    text = manifest_path.read_text(encoding="utf-8")
    meta: Dict[str, object] = {
        "name": "",
        "version": "",
        "kind": "",
        "exports": [],
        "zynx_range": None,
    }
    in_section = False
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or line.startswith("//"):
            continue
        if line.startswith("["):
            in_section = True
            continue
        if in_section or "=" not in line:
            continue
        key, value = (part.strip() for part in line.split("=", 1))
        if key in ("name", "version", "kind"):
            meta[key] = value.strip('"')
        elif key == "exports":
            meta["exports"] = re.findall(r'"([^"]+)"', value)
    engines = semver.parse_manifest_engines(text, source=str(manifest_path))
    zynx_range = engines.get("zynx")
    if zynx_range is not None:
        semver.parse_range(zynx_range)
    meta["zynx_range"] = zynx_range
    return meta


def parse_sha256sums(sums_path: pathlib.Path) -> Dict[str, str]:
    sums: Dict[str, str] = {}
    for raw_line in sums_path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line:
            continue
        parts = line.split(None, 1)
        if len(parts) != 2:
            raise ValueError(f"malformed line in {sums_path}: {raw_line!r}")
        digest, filename = parts[0].lower(), parts[1].strip()
        if not re.fullmatch(r"[0-9a-f]{64}", digest):
            raise ValueError(f"invalid SHA-256 digest for {filename!r} in {sums_path}: {digest!r}")
        if filename in sums:
            raise ValueError(f"duplicate entry for {filename!r} in {sums_path}")
        sums[filename] = digest
    return sums


def sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def inspect_zp(zp_path: pathlib.Path, expected_name: str) -> Tuple[int, int, int, str]:
    data = zp_path.read_bytes()
    if len(data) < 12 or data[:4] != b"ZPX1":
        raise ValueError(f"{zp_path}: invalid ZPX1 magic")
    abi, target_id = struct.unpack_from("<II", data, 4)
    if abi != 1:
        raise ValueError(f"{zp_path}: unsupported ZPX1 ABI version {abi} (expected 1)")
    if target_id != 0:
        raise ValueError(f"{zp_path}: target_id={target_id} (expected 0 for platform-independent package)")

    pos = 12
    if pos + 4 > len(data):
        raise ValueError(f"{zp_path}: truncated package name length")
    nlen = struct.unpack_from("<I", data, pos)[0]
    pos += 4
    if pos + nlen + 4 > len(data):
        raise ValueError(f"{zp_path}: truncated package name")
    pkg_name = data[pos : pos + nlen].decode("utf-8")
    pos += nlen
    if pkg_name != expected_name:
        raise ValueError(f"{zp_path}: embedded package name {pkg_name!r} != {expected_name!r}")

    vlen = struct.unpack_from("<I", data, pos)[0]
    pos += 4 + vlen
    if pos + 32 + 4 > len(data):
        raise ValueError(f"{zp_path}: truncated interface SHA-256")
    iface_hash = data[pos : pos + 32]
    pos += 32

    slen = struct.unpack_from("<I", data, pos)[0]
    pos += 4
    if pos + slen + 4 > len(data):
        raise ValueError(f"{zp_path}: truncated primary source")
    src = data[pos : pos + slen]
    pos += slen

    olen = struct.unpack_from("<I", data, pos)[0]
    pos += 4
    if pos + olen + 32 != len(data):
        raise ValueError(f"{zp_path}: invalid payload length or missing trailing SHA-256")
    obj = data[pos : pos + olen]
    pos += olen
    pay_hash = data[pos : pos + 32]

    if hashlib.sha256(struct.pack("<II", abi, target_id) + src).digest() != iface_hash:
        raise ValueError(f"{zp_path}: interface SHA-256 mismatch")
    if hashlib.sha256(src + obj).digest() != pay_hash:
        raise ValueError(f"{zp_path}: payload SHA-256 mismatch")

    if len(obj) < 12 or obj[:4] != b"ZXA1":
        raise ValueError(f"{zp_path}: missing embedded ZXA1 archive")
    zxa_ver, count = struct.unpack_from("<II", obj, 4)
    if zxa_ver != 1:
        raise ValueError(f"{zp_path}: unsupported ZXA1 version {zxa_ver} (expected 1)")

    apos = 12
    manifest_bytes: Optional[bytes] = None
    for _ in range(count):
        if apos + 4 > len(obj):
            raise ValueError(f"{zp_path}: truncated ZXA1 entry path length")
        rlen = struct.unpack_from("<I", obj, apos)[0]
        apos += 4
        if apos + rlen + 12 > len(obj):
            raise ValueError(f"{zp_path}: truncated ZXA1 entry header")
        rel = obj[apos : apos + rlen].decode("utf-8")
        apos += rlen
        _mode, _mtime, clen = struct.unpack_from("<III", obj, apos)
        apos += 12
        if apos + clen > len(obj):
            raise ValueError(f"{zp_path}: truncated ZXA1 entry content for {rel!r}")
        content = obj[apos : apos + clen]
        apos += clen
        if rel == "manifest.zm":
            manifest_bytes = content

    if apos != len(obj):
        raise ValueError(f"{zp_path}: trailing bytes in ZXA1 archive ({len(obj) - apos} bytes)")
    if manifest_bytes is None:
        raise ValueError(f"{zp_path}: embedded ZXA1 archive is missing manifest.zm")

    return abi, target_id, zxa_ver, manifest_bytes.decode("utf-8")


def load_and_verify_metas(
    meta_dir: pathlib.Path,
    expected_global: str,
    expected_repo: str,
    expected_tag: str,
    expected_ver: str,
) -> Tuple[List[str], str, str]:
    meta_files = sorted(meta_dir.rglob("build-meta.json"))
    if not meta_files:
        raise ValueError(f"no build-meta.json files found under {meta_dir}")

    by_target: Dict[str, Dict[str, object]] = {}
    for mf in meta_files:
        data = json.loads(mf.read_text(encoding="utf-8"))
        target = str(data.get("target", ""))
        if not target:
            raise ValueError(f"{mf}: missing 'target'")
        if target in by_target:
            raise ValueError(f"duplicate build-meta.json for target {target!r}")
        by_target[target] = data

    found_targets = tuple(sorted(by_target.keys()))
    if found_targets != EXPECTED_TARGETS:
        raise ValueError(
            f"verified target mismatch: found {list(found_targets)}, expected {list(EXPECTED_TARGETS)}"
        )

    ref_zynxc = ""
    ref_zxpkg = ""
    for target in EXPECTED_TARGETS:
        m = by_target[target]
        checks = {
            "global_version": expected_global,
            "zynx_repo": expected_repo,
            "zynx_tag": expected_tag,
            "zynx_version": expected_ver,
        }
        for field, exp in checks.items():
            actual = str(m.get(field, ""))
            if actual != exp:
                raise ValueError(
                    f"build-meta.json mismatch for {target}.{field}: got {actual!r}, expected {exp!r}"
                )
        zynxc_ver = str(m.get("zynxc_version", "")).strip()
        zxpkg_ver = str(m.get("zxpkg_version", "")).strip()
        if not zynxc_ver or not zxpkg_ver:
            raise ValueError(f"build-meta.json missing zynxc_version/zxpkg_version for {target}")
        if not ref_zynxc:
            ref_zynxc = zynxc_ver
            ref_zxpkg = zxpkg_ver
        else:
            if zynxc_ver != ref_zynxc:
                raise ValueError(f"cross-platform zynxc_version mismatch for {target}: {zynxc_ver!r} != {ref_zynxc!r}")
            if zxpkg_ver != ref_zxpkg:
                raise ValueError(f"cross-platform zxpkg_version mismatch for {target}: {zxpkg_ver!r} != {ref_zxpkg!r}")

    return list(EXPECTED_TARGETS), ref_zynxc, ref_zxpkg


def main() -> int:
    ap = argparse.ArgumentParser(description="Generate index.json and VERSION_INFO.txt for Zynx-Packages")
    ap.add_argument("--packages-dir", default="packages")
    ap.add_argument("--artifacts-dir", required=True)
    ap.add_argument("--meta-dir", required=True)
    ap.add_argument("--out-index", required=True)
    ap.add_argument("--out-version-info", required=True)
    ap.add_argument("--out-summary", default="")
    ap.add_argument("--global-version", required=True)
    ap.add_argument("--repository", required=True)
    ap.add_argument("--ref", required=True)
    ap.add_argument("--commit", required=True)
    ap.add_argument("--commit-time", required=True)
    ap.add_argument("--release-tag", default="")
    ap.add_argument("--zynx-repo", required=True)
    ap.add_argument("--zynx-tag", required=True)
    ap.add_argument("--zynx-version", required=True)
    ap.add_argument("--allow-zynx-mismatch", action="store_true")
    args = ap.parse_args()

    try:
        gm = GLOBAL_VER_RE.match(args.global_version)
        if not gm:
            raise ValueError(f"invalid --global-version: {args.global_version!r}")
        zm = STABLE_ZYNX_VER_RE.match(args.zynx_version)
        if not zm:
            raise ValueError(f"invalid stable --zynx-version: {args.zynx_version!r}")
        if int(gm.group(1)) != int(zm.group(1)):
            raise ValueError(
                f"global version {args.global_version} MAJOR ({gm.group(1)}) != "
                f"Zynx version {args.zynx_version} MAJOR ({zm.group(1)})"
            )
        if args.release_tag and args.release_tag != args.global_version:
            raise ValueError(
                f"--release-tag {args.release_tag!r} != --global-version {args.global_version!r}"
            )

        verified_targets, zynxc_ver, zxpkg_ver = load_and_verify_metas(
            pathlib.Path(args.meta_dir),
            args.global_version,
            args.zynx_repo,
            args.zynx_tag,
            args.zynx_version,
        )

        artifacts_dir = pathlib.Path(args.artifacts_dir)
        sums_path = artifacts_dir / "SHA256SUMS"
        if not sums_path.is_file():
            raise ValueError(f"missing {sums_path}")
        recorded_sums = parse_sha256sums(sums_path)

        disk_zps = sorted(p.name for p in artifacts_dir.glob("*.zp") if p.is_file())
        if sorted(recorded_sums.keys()) != disk_zps:
            raise ValueError(
                f"SHA256SUMS entries {sorted(recorded_sums.keys())} do not match "
                f"artifacts {disk_zps}"
            )

        packages_dir = pathlib.Path(args.packages_dir)
        pkg_dirs = sorted(
            d for d in packages_dir.iterdir() if d.is_dir() and d.name.startswith("zx-")
        )
        if not pkg_dirs:
            raise ValueError(f"no zx-* package directories found under {packages_dir}")

        release_tag = args.release_tag or None
        expected_filenames: List[str] = []
        entries: List[Dict[str, object]] = []
        for pdir in pkg_dirs:
            mf = pdir / "manifest.zm"
            if not mf.is_file():
                raise ValueError(f"missing manifest.zm in {pdir}")
            meta = parse_manifest(mf)
            name = str(meta["name"])
            version = str(meta["version"])
            kind = str(meta["kind"])
            exports = list(meta["exports"])  # type: ignore[arg-type]
            zynx_range = meta["zynx_range"]
            if name != pdir.name or not version or kind != "lib" or not exports:
                raise ValueError(f"invalid manifest metadata in {mf}: {meta}")

            filename = f"{name}-{version}.zp"
            expected_filenames.append(filename)
            zp_path = artifacts_dir / filename
            if not zp_path.is_file():
                raise ValueError(f"missing artifact {zp_path}")

            actual_sha = sha256_file(zp_path)
            if actual_sha != recorded_sums[filename]:
                raise ValueError(
                    f"SHA256SUMS mismatch for {filename}: expected {recorded_sums[filename]}, got {actual_sha}"
                )
            zpx_abi, target_id, zxa_ver, embedded_manifest = inspect_zp(zp_path, name)
            embedded_engines = semver.parse_manifest_engines(
                embedded_manifest, source=f"{zp_path}:manifest.zm"
            )
            embedded_zynx_range = embedded_engines.get("zynx")
            if embedded_zynx_range is not None:
                semver.parse_range(embedded_zynx_range)
            if embedded_zynx_range != zynx_range:
                raise ValueError(
                    f"{filename}: embedded ZXA1 manifest.zm engines.zynx ({embedded_zynx_range!r}) "
                    f"does not match source manifest ({zynx_range!r})"
                )
            if zynx_range is not None and not semver.satisfies(args.zynx_version, str(zynx_range)):
                msg = (
                    f"{name}: --zynx-version {args.zynx_version} does not satisfy "
                    f'engines.zynx = "{zynx_range}"'
                )
                if args.allow_zynx_mismatch:
                    print(f"[warn] {msg} (ignored via --allow-zynx-mismatch)", file=sys.stderr)
                else:
                    raise ValueError(msg)
            download_url = (
                f"https://github.com/{args.repository}/releases/download/{release_tag}/{filename}"
                if release_tag
                else None
            )
            entries.append(
                {
                    "name": name,
                    "version": version,
                    "kind": kind,
                    "exports": exports,
                    "zynx_range": zynx_range,
                    "filename": filename,
                    "size": zp_path.stat().st_size,
                    "sha256": actual_sha,
                    "zpx_abi": zpx_abi,
                    "target_id": target_id,
                    "zxa_version": zxa_ver,
                    "download_url": download_url,
                }
            )

        if sorted(expected_filenames) != disk_zps:
            raise ValueError(
                f"manifest packages {sorted(expected_filenames)} do not match "
                f"artifact set {disk_zps}"
            )

        index_doc = {
            "schema_version": 1,
            "global_version": args.global_version,
            "repository": args.repository,
            "ref": args.ref,
            "release_tag": release_tag,
            "commit": args.commit,
            "generated_at": args.commit_time,
            "toolchain": {
                "repo": args.zynx_repo,
                "tag": args.zynx_tag,
                "version": args.zynx_version,
                "zynxc": zynxc_ver,
                "zxpkg": zxpkg_ver,
            },
            "verified_targets": verified_targets,
            "cross_platform_deterministic": True,
            "packages": entries,
        }

        out_index = pathlib.Path(args.out_index)
        out_index.parent.mkdir(parents=True, exist_ok=True)
        out_index.write_text(json.dumps(index_doc, indent=2) + "\n", encoding="utf-8", newline="\n")

        info_lines = [
            f"Global Version: {args.global_version}",
            f"Repository: {args.repository}",
            f"Ref: {args.ref}",
            f"Release Tag: {release_tag or '(none)'}",
            f"Commit: {args.commit}",
            f"Commit Time: {args.commit_time}",
            f"Zynx Toolchain: {args.zynx_repo}@{args.zynx_tag} ({args.zynx_version})",
            f"zynxc: {zynxc_ver}",
            f"zxpkg: {zxpkg_ver}",
            f"Verified Targets: {', '.join(verified_targets)}",
            "Cross-Platform Determinism: verified (byte-identical)",
            "",
            "Packages:",
        ]
        for e in entries:
            rng_label = f"zynx {e['zynx_range']}" if e["zynx_range"] else "zynx unconstrained"
            info_lines.append(
                f"  - {e['name']} {e['version']}  [{rng_label}]  ({e['size']} bytes)  {e['sha256']}  {e['filename']}"
            )
        out_info = pathlib.Path(args.out_version_info)
        out_info.parent.mkdir(parents=True, exist_ok=True)
        out_info.write_text("\n".join(info_lines) + "\n", encoding="utf-8", newline="\n")

        if args.out_summary:
            md_lines = [
                f"## Zynx-Packages `{args.global_version}` Build Summary",
                "",
                f"- **Repository / Ref**: `{args.repository}` @ `{args.ref}` (`{args.commit[:12]}`)",
                f"- **Release Tag**: `{release_tag}`" if release_tag else "- **Release Tag**: _(non-release build)_",
                f"- **Zynx Release**: `{args.zynx_repo}` `{args.zynx_tag}` (latest stable)",
                f"- **Compiler / Packager**: `{zynxc_ver}` / `{zxpkg_ver}`",
                f"- **Verified Targets**: `{', '.join(verified_targets)}` (byte-identical `.zp`)",
                "",
                "| Package | Version | Zynx Range | Size (bytes) | Artifact | SHA-256 |",
                "| --- | --- | --- | ---: | --- | --- |",
            ]
            for e in entries:
                rng_md = f"`{e['zynx_range']}`" if e["zynx_range"] else "_(unconstrained)_"
                md_lines.append(
                    f"| `{e['name']}` | `{e['version']}` | {rng_md} | {e['size']} | `{e['filename']}` | `{e['sha256']}` |"
                )
            md_lines.append("")
            summary_path = pathlib.Path(args.out_summary)
            summary_path.parent.mkdir(parents=True, exist_ok=True)
            with summary_path.open("a", encoding="utf-8", newline="\n") as fh:
                fh.write("\n".join(md_lines) + "\n")

        print(f"Wrote index ({len(entries)} packages) to {out_index} and version info to {out_info}")
        return 0
    except (ValueError, OSError, json.JSONDecodeError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
