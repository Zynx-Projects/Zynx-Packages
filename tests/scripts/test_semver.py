#!/usr/bin/env python3
"""Unit tests for scripts/semver.py."""

from __future__ import annotations

import hashlib
import io
import pathlib
import struct
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout

SCRIPTS_DIR = pathlib.Path(__file__).resolve().parents[2] / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import semver  # noqa: E402


def _build_synthetic_zp(name: str, version: str, manifest_text: str) -> bytes:
    src = b"fn noop() => int { return 0; }\n"
    mf_bytes = manifest_text.encode("utf-8")
    ck_bytes = f"{hashlib.sha256(mf_bytes).hexdigest()}  manifest.zm\n".encode("utf-8")

    entries = [
        ("CHECKSUMS", ck_bytes),
        ("manifest.zm", mf_bytes),
    ]
    zxa = bytearray()
    zxa += b"ZXA1" + struct.pack("<II", 1, len(entries))
    for rel, content in entries:
        rb = rel.encode("utf-8")
        zxa += struct.pack("<I", len(rb)) + rb
        zxa += struct.pack("<III", 0o644, 0, len(content)) + content

    abi = 1
    target_id = 0
    nb = name.encode("utf-8")
    vb = version.encode("utf-8")
    iface_hash = hashlib.sha256(struct.pack("<II", abi, target_id) + src).digest()
    pay_hash = hashlib.sha256(src + bytes(zxa)).digest()

    out = bytearray()
    out += b"ZPX1" + struct.pack("<II", abi, target_id)
    out += struct.pack("<I", len(nb)) + nb
    out += struct.pack("<I", len(vb)) + vb
    out += iface_hash
    out += struct.pack("<I", len(src)) + src
    out += struct.pack("<I", len(zxa)) + zxa
    out += pay_hash
    return bytes(out)


def _build_synthetic_zp_zpe1(name: str, version: str, manifest_text: str) -> bytes:
    """Build an 8-section ZPX1 (ZPE1 footer, codec=0 uncompressed) package for tests."""
    import zlib

    mf_bytes = manifest_text.encode("utf-8")
    ck_bytes = f"{hashlib.sha256(mf_bytes).hexdigest()}  manifest.zm\n".encode("utf-8")
    entries = [("CHECKSUMS", ck_bytes), ("manifest.zm", mf_bytes)]
    zxa = bytearray()
    zxa += b"ZXA1" + struct.pack("<II", 1, len(entries))
    for rel, content in entries:
        rb = rel.encode("utf-8")
        zxa += struct.pack("<I", len(rb)) + rb
        zxa += struct.pack("<III", 0o644, 0, len(content)) + content

    zxi = b"ZXI1" + struct.pack("<III", 1, 0, 0)
    zxb = b"ZXB1" + struct.pack("<II", 1, 0)
    draw = (
        struct.pack("<II", 1, len(zxb)) + zxb
        + struct.pack("<II", 2, len(zxa)) + bytes(zxa)
    )
    nb = name.encode("utf-8")
    vb = version.encode("utf-8")
    cv = b"zynxc-0.7.0"
    flags = 1 | 2 | (2 << 2)  # HAS_ZXB1 | HAS_ZXA1 | O2 (uncompressed codec=0)

    out = bytearray()
    out += b"ZPX1" + struct.pack("<IIII", 1, 0, flags, 0)
    out += struct.pack("<I", len(nb)) + nb
    out += struct.pack("<I", len(vb)) + vb
    out += struct.pack("<I", len(cv)) + cv
    out += struct.pack("<IIII", len(zxi), len(zxi), len(draw), len(draw))
    out += struct.pack("<I", 0)  # header ext count = 0
    out += zxi
    out += draw
    check_off = len(out)

    int_hash = hashlib.sha256(bytes(out)).digest()
    iface_hash = hashlib.sha256(zxi).digest()
    raw_hash = hashlib.sha256(draw).digest()
    rec_pct = 5
    rs_k = 200
    rs_p = rec_pct * 2
    num_stripes = (check_off + rs_k - 1) // rs_k
    parity = bytes(num_stripes * rs_p)

    zxc = bytearray()
    zxc += b"ZXC1" + struct.pack("<I", 1) + int_hash + iface_hash + raw_hash
    zxc += struct.pack("<I", 1) + bytes([rec_pct, rs_k, rs_p, 0])
    zxc += struct.pack("<III", num_stripes, check_off, len(parity))
    zxc += struct.pack("<I", zlib.crc32(bytes(zxc)) & 0xFFFFFFFF)
    out += zxc + parity

    tail_ext_off = len(out)
    out += struct.pack("<I", 0)  # trailer ext count = 0
    total_size = len(out) + 28
    out += struct.pack("<QQQ", check_off, tail_ext_off, total_size) + b"ZPE1"
    return bytes(out)


class TestSemVerParsing(unittest.TestCase):
    def test_valid_versions(self) -> None:
        self.assertEqual(str(semver.parse_version("0.6.0")), "0.6.0")
        self.assertEqual(str(semver.parse_version("v0.6.0-rc.1")), "0.6.0-rc.1")
        v = semver.parse_version("1.2.3-0a.alpha.1+build.001")
        self.assertEqual((v.major, v.minor, v.patch), (1, 2, 3))
        self.assertEqual(v.prerelease, ("0a", "alpha", 1))
        self.assertEqual(v.build, ("build", "001"))

    def test_invalid_versions(self) -> None:
        for bad in (
            "",
            "1",
            "1.2",
            "01.2.3",
            "1.02.3",
            "1.2.03",
            "1.2.3-01",
            "1.2.3-",
            "1.2.3+",
            "1.2.3-alpha..1",
            "1.2.3+bad_meta",
            "vv1.2.3",
            "=1.2.3",
            "1.2.3.4",
        ):
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    semver.parse_version(bad)

    def test_precedence_order(self) -> None:
        ordered = [
            "1.0.0-alpha",
            "1.0.0-alpha.1",
            "1.0.0-alpha.beta",
            "1.0.0-beta",
            "1.0.0-beta.2",
            "1.0.0-beta.11",
            "1.0.0-rc.1",
            "1.0.0",
        ]
        parsed = [semver.parse_version(s) for s in ordered]
        for i in range(len(parsed)):
            for j in range(len(parsed)):
                expected = -1 if i < j else (1 if i > j else 0)
                self.assertEqual(
                    semver.compare_versions(parsed[i], parsed[j]),
                    expected,
                    f"{ordered[i]} vs {ordered[j]}",
                )
        self.assertEqual(
            semver.compare_versions(
                semver.parse_version("1.0.0+20130313144700"),
                semver.parse_version("1.0.0+exp.sha.5114f85"),
            ),
            0,
        )


class TestSemVerRanges(unittest.TestCase):
    def test_basic_operators(self) -> None:
        cases = [
            ("1.2.3", "1.2.3", True),
            ("1.2.3", "=1.2.3", True),
            ("1.2.3+b1", "=1.2.3+b2", True),
            ("1.2.4", "1.2.3", False),
            ("1.2.4", ">1.2.3", True),
            ("1.2.3", ">1.2.3", False),
            ("1.2.3", ">=1.2.3", True),
            ("1.2.3", ">= 1.2.3 < 2.0.0", True),
            ("2.0.0", ">=1.2.3 <2.0.0", False),
            ("1.2.2", "<1.2.3", True),
            ("1.2.3", "<=1.2.3", True),
            ("1.2.4", "<=1.2.3", False),
            ("0.5.0", ">=0.6.0 || <0.6.0", True),
            ("1.5.0", "<1.0.0 || >=1.5.0 <2.0.0", True),
        ]
        for ver, rng, expected in cases:
            with self.subTest(ver=ver, rng=rng):
                self.assertEqual(semver.satisfies(ver, rng), expected)

    def test_tilde_and_caret(self) -> None:
        cases = [
            # Tilde
            ("1.2.3", "~1.2.3", True),
            ("1.2.9", "~1.2.3", True),
            ("1.3.0", "~1.2.3", False),
            ("1.3.0-alpha.1", "~1.2.3", False),
            ("1.2.0", "~1.2", True),
            ("1.2.9", "~1.2", True),
            ("1.3.0", "~1.2", False),
            ("1.0.0", "~1", True),
            ("1.9.9", "~1", True),
            ("2.0.0", "~1", False),
            ("0.2.5", "~0.2.3", True),
            ("0.3.0", "~0.2.3", False),
            ("0.0.0", "~0", True),
            ("0.9.9", "~0", True),
            ("1.0.0", "~0", False),
            # Caret
            ("1.2.3", "^1.2.3", True),
            ("1.9.9", "^1.2.3", True),
            ("2.0.0", "^1.2.3", False),
            ("2.0.0-alpha.1", "^1.2.3", False),
            ("0.2.3", "^0.2.3", True),
            ("0.2.9", "^0.2.3", True),
            ("0.3.0", "^0.2.3", False),
            ("0.0.3", "^0.0.3", True),
            ("0.0.4", "^0.0.3", False),
            ("0.0.4-alpha.1", "^0.0.3", False),
            ("0.0.0", "^0.0.0", True),
            ("0.0.1", "^0.0.0", False),
            ("0.0.9", "^0.0", True),
            ("0.1.0", "^0.0", False),
            ("0.9.9", "^0.x", True),
            ("1.0.0", "^0.x", False),
            ("0.0.9", "^0.0.x", True),
            ("0.1.0", "^0.0.x", False),
            ("1.2.9", "^1.2.x", True),
            ("2.0.0", "^1.2.x", False),
            ("1.2.3-beta.4", "^1.2.3-beta.2", True),
            ("1.2.4-alpha.1", "^1.2.3-beta.2", False),
            ("1.2.4", "^1.2.3-beta.2", True),
            ("0.0.3-beta.2", "^0.0.3-beta", True),
            ("0.0.3", "^0.0.3-beta", True),
            ("0.0.4", "^0.0.3-beta", False),
        ]
        for ver, rng, expected in cases:
            with self.subTest(ver=ver, rng=rng):
                self.assertEqual(semver.satisfies(ver, rng), expected)

    def test_hyphen_and_xranges(self) -> None:
        cases = [
            ("1.2.3", "1.2.3 - 2.3.4", True),
            ("2.3.4", "1.2.3 - 2.3.4", True),
            ("2.3.5", "1.2.3 - 2.3.4", False),
            ("1.2.0", "1.2 - 2.3.4", True),
            ("1.1.9", "1.2 - 2.3.4", False),
            ("2.3.9", "1.2.3 - 2.3", True),
            ("2.4.0", "1.2.3 - 2.3", False),
            ("2.4.0-alpha.1", "1.2.3 - 2.3", False),
            ("1.9.9", "1 - 1", True),
            ("2.0.0", "1 - 1", False),
            ("2.0.0-alpha.1", "1 - 1", False),
            ("1.2.3", "*", True),
            ("1.2.3", "x", True),
            ("1.2.3", "X", True),
            ("1.0.0", "1", True),
            ("1.5.2", "1.x", True),
            ("2.0.0", "1.x", False),
            ("1.2.9", "1.2.x", True),
            ("1.3.0", "1.2.x", False),
            ("1.2.3", "1.*.*", True),
            ("2.0.0", ">1", True),
            ("1.9.9", ">1", False),
            ("2.0.0-alpha.1", ">1", False),
            ("1.3.0-alpha.1", ">1.2", False),
            ("1.3.0", ">1.2", True),
            ("1.2.9", "<=1.2", True),
            ("1.3.0", "<=1.2", False),
            ("0.0.1", ">*", False),
            ("0.0.1", "<*", False),
        ]
        for ver, rng, expected in cases:
            with self.subTest(ver=ver, rng=rng):
                self.assertEqual(semver.satisfies(ver, rng), expected)

    def test_strict_prerelease_semantics(self) -> None:
        cases = [
            # Bounded official package range: >=0.6.0-rc.1 <1.0.0
            ("0.6.0-rc.1", ">=0.6.0-rc.1 <1.0.0", True),
            ("0.6.0-rc.2", ">=0.6.0-rc.1 <1.0.0", True),
            ("0.6.0", ">=0.6.0-rc.1 <1.0.0", True),
            ("0.6.1", ">=0.6.0-rc.1 <1.0.0", True),
            ("0.9.9", ">=0.6.0-rc.1 <1.0.0", True),
            ("0.6.0-beta.1", ">=0.6.0-rc.1 <1.0.0", False),
            ("0.5.9", ">=0.6.0-rc.1 <1.0.0", False),
            ("0.6.1-alpha.1", ">=0.6.0-rc.1 <1.0.0", False),
            ("0.7.0-rc.1", ">=0.6.0-rc.1 <1.0.0", False),
            ("1.0.0-alpha.1", ">=0.6.0-rc.1 <1.0.0", False),
            ("1.0.0-0", ">=0.6.0-rc.1 <1.0.0", False),
            ("1.0.0", ">=0.6.0-rc.1 <1.0.0", False),
            # Other strict prerelease checks
            ("0.6.0-rc.1", ">=0.6.0", False),
            ("0.6.0-rc.1", "^0.6.0", False),
            ("0.6.0-rc.1", "^0.6.0-rc.1", True),
            ("0.6.0-rc.1", ">=0.6.0-beta.1", True),
            ("0.6.0-rc.1", "*", False),
            ("0.6.0-rc.1", ">=0.6.0-rc.1 || >=0.7.0-alpha.1", True),
            ("0.7.0-alpha.1", ">=0.6.0-rc.1 || >=0.7.0-alpha.1", True),
            ("0.6.1-alpha.1", ">=0.6.0-rc.1 || >=0.7.0-alpha.1", False),
            ("0.6.0-rc.1", "=0.6.0-rc.1", True),
            ("0.6.0-rc.1", ">=0.6.0-rc.1 <0.6.0", True),
            ("0.6.0", ">=0.6.0-rc.1 <0.6.0", False),
            ("1.0.0-0", ">=0.6.0-rc.1 <1.0.0-0", False),
            ("1.0.0-alpha.1", ">=0.6.0-rc.1 <1.0.0-0", False),
        ]
        for ver, rng, expected in cases:
            with self.subTest(ver=ver, rng=rng):
                self.assertEqual(semver.satisfies(ver, rng), expected)

    def test_invalid_ranges(self) -> None:
        for bad in (
            "",
            "   ",
            "1.0.0 ||",
            "|| 1.0.0",
            "1.0.0 ||  || 2.0.0",
            "==1.0.0",
            "!=1.0.0",
            ">=1.0.0 && <2.0.0",
            "1.2.x-alpha",
            "1.x.2",
            "x.1.2",
            ">=",
            "1.0.0 -",
            "- 2.0.0",
            ">=1.0.0 - 2.0.0",
            "1.0.0 - 2.0.0 - 3.0.0",
            "01.2.3",
        ):
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    semver.parse_range(bad)


class TestManifestAndZp(unittest.TestCase):
    def test_manifest_engines_parsing(self) -> None:
        text = """
# sample manifest
name = "zx-demo"
version = "0.1.0"

[engines]
zynx = ">=0.6.0-rc.1 <1.0.0" # inline comment

[dependencies]
zx-core = "0.1.0"
"""
        engines = semver.parse_manifest_engines(text)
        self.assertEqual(engines, {"zynx": ">=0.6.0-rc.1 <1.0.0"})

        self.assertEqual(semver.parse_manifest_engines('name = "zx-empty"\n[dependencies]\n'), {})

        for bad in (
            '[engines]\nzynx = ""\n',
            "[engines]\nzynx = >=0.6.0\n",
            '[engines]\nzynx = ">=0.6.0"\nzynx = "<1.0.0"\n',
            '[engines]\nzynx = ">=0.6.0" extra\n',
        ):
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    semver.parse_manifest_engines(bad)

    def test_tool_version_extraction(self) -> None:
        self.assertEqual(semver.extract_tool_version("zynxc 0.6.0-rc.1\n", "zynxc"), "0.6.0-rc.1")
        self.assertEqual(semver.extract_tool_version("zxpkg 0.6.0", "zxpkg"), "0.6.0")
        self.assertEqual(semver.extract_tool_version("zynxc-0.6.0", "zynxc"), "0.6.0")
        self.assertEqual(semver.extract_tool_version("0.6.0-rc.1", "zynxc"), "0.6.0-rc.1")
        with self.assertRaises(ValueError):
            semver.extract_tool_version("zynxc unknown", "zynxc")

    def test_zp_extraction_and_cli_exit_codes(self) -> None:
        src_mf = (
            'name = "zx-demo"\nversion = "0.1.0"\nkind = "lib"\n'
            'exports = ["src/lib.zx"]\n\n[dependencies]\n\n[engines]\n'
            'zynx = ">=0.6.0-rc.1 <1.0.0"\n'
        )
        drifted_mf = src_mf.replace(">=0.6.0-rc.1 <1.0.0", ">=0.6.0 <1.0.0")

        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            mf_path = root / "manifest.zm"
            mf_path.write_text(src_mf, encoding="utf-8", newline="\n")
            good_zp = root / "zx-demo-0.1.0.zp"
            good_zp.write_bytes(_build_synthetic_zp("zx-demo", "0.1.0", src_mf))
            bad_zp = root / "zx-demo-drift.zp"
            bad_zp.write_bytes(_build_synthetic_zp("zx-demo", "0.1.0", drifted_mf))

            self.assertEqual(semver.extract_zp_manifest(good_zp), src_mf)

            def run_cli(*argv: str) -> tuple[int, str, str]:
                out_buf, err_buf = io.StringIO(), io.StringIO()
                with redirect_stdout(out_buf), redirect_stderr(err_buf):
                    code = semver.main(list(argv))
                return code, out_buf.getvalue(), err_buf.getvalue()

            rc, out, _ = run_cli("extract", "--zp", str(good_zp))
            self.assertEqual(rc, 0)
            self.assertEqual(out.strip(), ">=0.6.0-rc.1 <1.0.0")

            rc, _, _ = run_cli("verify-zp-manifest", "--manifest", str(mf_path), "--zp", str(good_zp), "--version", "0.6.0-rc.1")
            self.assertEqual(rc, 0)

            rc, _, err = run_cli("verify-zp-manifest", "--manifest", str(mf_path), "--zp", str(good_zp), "--version", "0.6.0-beta.1")
            self.assertEqual(rc, 1)
            self.assertIn("does not satisfy", err)

            rc, out, _ = run_cli(
                "verify-zp-manifest", "--manifest", str(mf_path), "--zp", str(good_zp),
                "--version", "0.6.0-beta.1", "--allow-mismatch",
            )
            self.assertEqual(rc, 0)
            self.assertIn("[warn]", out)

            # Embedded manifest drift MUST fail even with --allow-mismatch.
            rc, _, err = run_cli(
                "verify-zp-manifest", "--manifest", str(mf_path), "--zp", str(bad_zp),
                "--version", "0.6.0", "--allow-mismatch",
            )
            self.assertEqual(rc, 1)
            self.assertIn("does not match source manifest", err)

    def test_zpe1_layout_and_manifest_extraction(self) -> None:
        src_mf = (
            'name = "zx-demo"\nversion = "0.1.0"\nkind = "lib"\n'
            'exports = ["src/lib.zx"]\n\n[dependencies]\n\n[engines]\n'
            'zynx = ">=0.7.0 <1.0.0"\n'
        )
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            mf_path = root / "manifest.zm"
            mf_path.write_text(src_mf, encoding="utf-8", newline="\n")
            zp_path = root / "zx-demo-0.1.0.zp"
            zp_path.write_bytes(_build_synthetic_zp_zpe1("zx-demo", "0.1.0", src_mf))

            abi, target_id, zxa_ver, mf_text = semver.inspect_zp_archive(
                zp_path, expected_name="zx-demo", validate_layout=True
            )
            self.assertEqual((abi, target_id, zxa_ver), (1, 0, 1))
            self.assertEqual(mf_text, src_mf)

            out_buf, err_buf = io.StringIO(), io.StringIO()
            with redirect_stdout(out_buf), redirect_stderr(err_buf):
                rc = semver.main(["verify-zp-layout", "--zp", str(zp_path), "--name", "zx-demo"])
            self.assertEqual(rc, 0, err_buf.getvalue())

            out_buf, err_buf = io.StringIO(), io.StringIO()
            with redirect_stdout(out_buf), redirect_stderr(err_buf):
                rc = semver.main([
                    "verify-zp-manifest", "--manifest", str(mf_path),
                    "--zp", str(zp_path), "--version", "0.7.0",
                ])
            self.assertEqual(rc, 0, err_buf.getvalue())


if __name__ == "__main__":
    unittest.main()
