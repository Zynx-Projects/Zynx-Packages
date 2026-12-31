#!/usr/bin/env python3
"""Zero-dependency Node.js (node-semver) compatible SemVer parser, range matcher,
manifest [engines] reader, and ZPX1/ZXA1 manifest verifier for Zynx-Packages.
"""

from __future__ import annotations

import argparse
import hashlib
import pathlib
import re
import struct
import subprocess
import sys
import zlib
from dataclasses import dataclass
from typing import Dict, List, Optional, Sequence, Tuple, Union

PreIdent = Union[int, str]

_NUM_RE = re.compile(r"^(?:0|[1-9][0-9]*)$")
_PRE_IDENT_RE = re.compile(r"^(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)$")
_BUILD_IDENT_RE = re.compile(r"^[0-9A-Za-z-]+$")
_FULL_VER_RE = re.compile(
    r"^v?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)"
    r"(?:-([0-9A-Za-z.-]+))?(?:\+([0-9A-Za-z.-]+))?$"
)
_PARTIAL_VER_RE = re.compile(
    r"^[v=]?([0-9]+|[xX*])"
    r"(?:\.([0-9]+|[xX*])"
    r"(?:\.([0-9]+|[xX*])"
    r"(?:-([0-9A-Za-z.-]+))?"
    r"(?:\+([0-9A-Za-z.-]+))?)?)?$"
)
_ENGINE_KEY_RE = re.compile(r"^[A-Za-z0-9_-]+$")
_SECTION_RE = re.compile(r"^\[([^\[\]]+)\]\s*(?:(?:#|//).*)?$")
_COMP_OP_RE = re.compile(r"^(>=|<=|>|<|=|\^|~)?(.*)$")
_TIGHTEN_OP_RE = re.compile(r"(>=|<=|>|<|=|\^|~)\s+")
_TOKEN_VER_RE = re.compile(
    r"v?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)"
    r"(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?"
)


def _is_x(part: Optional[str]) -> bool:
    return part is None or part in ("*", "x", "X")


def _parse_prerelease(raw: Optional[str]) -> Tuple[PreIdent, ...]:
    if raw is None:
        return ()
    if not raw:
        raise ValueError("empty prerelease tag")
    out: List[PreIdent] = []
    for ident in raw.split("."):
        if not ident or not _PRE_IDENT_RE.fullmatch(ident):
            raise ValueError(f"invalid prerelease identifier {ident!r}")
        if _NUM_RE.fullmatch(ident):
            out.append(int(ident))
        else:
            out.append(ident)
    return tuple(out)


def _parse_build(raw: Optional[str]) -> Tuple[str, ...]:
    if raw is None:
        return ()
    if not raw:
        raise ValueError("empty build metadata")
    out: List[str] = []
    for ident in raw.split("."):
        if not ident or not _BUILD_IDENT_RE.fullmatch(ident):
            raise ValueError(f"invalid build metadata identifier {ident!r}")
        out.append(ident)
    return tuple(out)


def _parse_numeric_part(part: str, label: str) -> int:
    if not _NUM_RE.fullmatch(part):
        raise ValueError(f"invalid {label} version number {part!r} (leading zeros forbidden)")
    return int(part)


@dataclass(frozen=True)
class SemVer:
    major: int
    minor: int
    patch: int
    prerelease: Tuple[PreIdent, ...] = ()
    build: Tuple[str, ...] = ()

    @property
    def tuple(self) -> Tuple[int, int, int]:
        return (self.major, self.minor, self.patch)

    def format_core(self) -> str:
        base = f"{self.major}.{self.minor}.{self.patch}"
        if self.prerelease:
            pre = ".".join(str(p) for p in self.prerelease)
            return f"{base}-{pre}"
        return base

    def __str__(self) -> str:
        base = self.format_core()
        if self.build:
            return f"{base}+{'.'.join(self.build)}"
        return base


def parse_version(raw: str) -> SemVer:
    text = raw.strip()
    m = _FULL_VER_RE.fullmatch(text)
    if not m:
        raise ValueError(f"invalid SemVer version {raw!r}")
    major = int(m.group(1))
    minor = int(m.group(2))
    patch = int(m.group(3))
    pre = _parse_prerelease(m.group(4))
    build = _parse_build(m.group(5))
    return SemVer(major, minor, patch, pre, build)


def compare_versions(a: SemVer, b: SemVer) -> int:
    if a.tuple != b.tuple:
        return -1 if a.tuple < b.tuple else 1
    ap, bp = a.prerelease, b.prerelease
    if not ap and not bp:
        return 0
    if not ap:
        return 1
    if not bp:
        return -1
    for ai, bi in zip(ap, bp):
        if ai == bi:
            continue
        if isinstance(ai, int) and isinstance(bi, int):
            return -1 if ai < bi else 1
        if isinstance(ai, int):
            return -1
        if isinstance(bi, int):
            return 1
        return -1 if ai < bi else 1
    if len(ap) == len(bp):
        return 0
    return -1 if len(ap) < len(bp) else 1


@dataclass(frozen=True)
class _Partial:
    major: Optional[int]
    minor: Optional[int]
    patch: Optional[int]
    prerelease: Tuple[PreIdent, ...]
    build: Tuple[str, ...]


def _parse_partial(raw: str) -> _Partial:
    m = _PARTIAL_VER_RE.fullmatch(raw.strip())
    if not m:
        raise ValueError(f"invalid version token in range: {raw!r}")
    g_maj, g_min, g_pat, g_pre, g_bld = m.groups()
    maj_x = _is_x(g_maj)
    min_x = _is_x(g_min)
    pat_x = _is_x(g_pat)

    major = None if maj_x else _parse_numeric_part(g_maj, "major")
    minor = None if min_x else _parse_numeric_part(g_min, "minor")
    patch = None if pat_x else _parse_numeric_part(g_pat, "patch")

    if major is None and (minor is not None or patch is not None):
        raise ValueError(f"invalid wildcard version token: {raw!r}")
    if minor is None and patch is not None:
        raise ValueError(f"invalid wildcard version token: {raw!r}")
    if g_pre is not None and (major is None or minor is None or patch is None):
        raise ValueError(f"prerelease tag cannot be combined with wildcard version: {raw!r}")
    if g_bld is not None and (major is None or minor is None or patch is None):
        raise ValueError(f"build metadata cannot be combined with wildcard version: {raw!r}")

    pre = _parse_prerelease(g_pre)
    build = _parse_build(g_bld)
    return _Partial(major, minor, patch, pre, build)


@dataclass(frozen=True)
class Comparator:
    op: str  # "", "=", ">", ">=", "<", "<="
    semver: Optional[SemVer]  # None denotes wildcard ANY (*)
    synthetic: bool = False  # True for desugared -0 upper bounds (never unlocks prereleases)

    def test(self, version: SemVer) -> bool:
        if self.semver is None:
            return True
        cmp = compare_versions(version, self.semver)
        if self.op in ("", "="):
            return cmp == 0
        if self.op == ">":
            return cmp > 0
        if self.op == ">=":
            return cmp >= 0
        if self.op == "<":
            return cmp < 0
        if self.op == "<=":
            return cmp <= 0
        raise ValueError(f"unsupported comparator operator {self.op!r}")


_ANY = Comparator(op="", semver=None, synthetic=True)
_NONE = Comparator(op="<", semver=SemVer(0, 0, 0, (0,)), synthetic=True)


@dataclass(frozen=True)
class ComparatorSet:
    comparators: Tuple[Comparator, ...]

    def test(self, version: SemVer) -> bool:
        for comp in self.comparators:
            if not comp.test(version):
                return False
        if version.prerelease:
            # Strict node-semver rule: prerelease versions only match comparator sets
            # containing an explicit prerelease comparator with the exact same [M, m, p].
            return any(
                (not c.synthetic)
                and c.semver is not None
                and bool(c.semver.prerelease)
                and c.semver.tuple == version.tuple
                for c in self.comparators
            )
        return True


@dataclass(frozen=True)
class RangeSet:
    raw: str
    sets: Tuple[ComparatorSet, ...]

    def test(self, version: SemVer) -> bool:
        return any(cs.test(version) for cs in self.sets)


def _desugar_caret(p: _Partial) -> List[Comparator]:
    if p.major is None:
        return [_ANY]
    if p.minor is None:
        return [
            Comparator(">=", SemVer(p.major, 0, 0)),
            Comparator("<", SemVer(p.major + 1, 0, 0, (0,)), synthetic=True),
        ]
    if p.patch is None:
        if p.major == 0:
            return [
                Comparator(">=", SemVer(0, p.minor, 0)),
                Comparator("<", SemVer(0, p.minor + 1, 0, (0,)), synthetic=True),
            ]
        return [
            Comparator(">=", SemVer(p.major, p.minor, 0)),
            Comparator("<", SemVer(p.major + 1, 0, 0, (0,)), synthetic=True),
        ]
    lower = Comparator(">=", SemVer(p.major, p.minor, p.patch, p.prerelease, p.build))
    if p.major > 0:
        upper = Comparator("<", SemVer(p.major + 1, 0, 0, (0,)), synthetic=True)
    elif p.minor > 0:
        upper = Comparator("<", SemVer(0, p.minor + 1, 0, (0,)), synthetic=True)
    else:
        upper = Comparator("<", SemVer(0, 0, p.patch + 1, (0,)), synthetic=True)
    return [lower, upper]


def _desugar_tilde(p: _Partial) -> List[Comparator]:
    if p.major is None:
        return [_ANY]
    if p.minor is None:
        return [
            Comparator(">=", SemVer(p.major, 0, 0)),
            Comparator("<", SemVer(p.major + 1, 0, 0, (0,)), synthetic=True),
        ]
    if p.patch is None:
        return [
            Comparator(">=", SemVer(p.major, p.minor, 0)),
            Comparator("<", SemVer(p.major, p.minor + 1, 0, (0,)), synthetic=True),
        ]
    return [
        Comparator(">=", SemVer(p.major, p.minor, p.patch, p.prerelease, p.build)),
        Comparator("<", SemVer(p.major, p.minor + 1, 0, (0,)), synthetic=True),
    ]


def _desugar_cmp(op: str, p: _Partial) -> List[Comparator]:
    if p.major is None:
        if op in ("", "=", ">=", "<="):
            return [_ANY]
        return [_NONE]
    if p.minor is None:
        if op in ("", "="):
            return [
                Comparator(">=", SemVer(p.major, 0, 0)),
                Comparator("<", SemVer(p.major + 1, 0, 0, (0,)), synthetic=True),
            ]
        if op == ">=":
            return [Comparator(">=", SemVer(p.major, 0, 0))]
        if op == ">":
            return [Comparator(">=", SemVer(p.major + 1, 0, 0))]
        if op == "<":
            return [Comparator("<", SemVer(p.major, 0, 0, (0,)), synthetic=True)]
        if op == "<=":
            return [Comparator("<", SemVer(p.major + 1, 0, 0, (0,)), synthetic=True)]
    if p.patch is None:
        if op in ("", "="):
            return [
                Comparator(">=", SemVer(p.major, p.minor, 0)),
                Comparator("<", SemVer(p.major, p.minor + 1, 0, (0,)), synthetic=True),
            ]
        if op == ">=":
            return [Comparator(">=", SemVer(p.major, p.minor, 0))]
        if op == ">":
            return [Comparator(">=", SemVer(p.major, p.minor + 1, 0))]
        if op == "<":
            return [Comparator("<", SemVer(p.major, p.minor, 0, (0,)), synthetic=True)]
        if op == "<=":
            return [Comparator("<", SemVer(p.major, p.minor + 1, 0, (0,)), synthetic=True)]
    assert p.major is not None and p.minor is not None and p.patch is not None
    return [Comparator(op, SemVer(p.major, p.minor, p.patch, p.prerelease, p.build))]


def _desugar_hyphen(low_tok: str, high_tok: str) -> List[Comparator]:
    if low_tok.startswith((">", "<", "=", "^", "~")) or high_tok.startswith((">", "<", "=", "^", "~")):
        raise ValueError(f"hyphen range bounds cannot carry operators: {low_tok!r} - {high_tok!r}")
    low = _parse_partial(low_tok)
    high = _parse_partial(high_tok)
    comps: List[Comparator] = []
    if low.major is not None:
        if low.minor is None:
            comps.append(Comparator(">=", SemVer(low.major, 0, 0)))
        elif low.patch is None:
            comps.append(Comparator(">=", SemVer(low.major, low.minor, 0)))
        else:
            comps.append(Comparator(">=", SemVer(low.major, low.minor, low.patch, low.prerelease, low.build)))
    if high.major is not None:
        if high.minor is None:
            comps.append(Comparator("<", SemVer(high.major + 1, 0, 0, (0,)), synthetic=True))
        elif high.patch is None:
            comps.append(Comparator("<", SemVer(high.major, high.minor + 1, 0, (0,)), synthetic=True))
        else:
            comps.append(Comparator("<=", SemVer(high.major, high.minor, high.patch, high.prerelease, high.build)))
    if not comps:
        return [_ANY]
    return comps


def _parse_comparator_set(branch: str) -> ComparatorSet:
    collapsed = " ".join(branch.strip().split())
    if not collapsed:
        raise ValueError("empty comparator set in version range")
    normalized = _TIGHTEN_OP_RE.sub(r"\1", collapsed)
    tokens = normalized.split(" ")
    if "-" in tokens:
        if len(tokens) != 3 or tokens[1] != "-":
            raise ValueError(f"invalid hyphen range syntax: {branch!r}")
        return ComparatorSet(tuple(_desugar_hyphen(tokens[0], tokens[2])))

    comps: List[Comparator] = []
    for tok in tokens:
        if tok == "||" or tok.startswith("||") or tok.endswith("||"):
            raise ValueError(f"invalid range separator in {branch!r}")
        m = _COMP_OP_RE.fullmatch(tok)
        if not m:
            raise ValueError(f"invalid comparator {tok!r}")
        op = m.group(1) or ""
        rest = m.group(2)
        if not rest:
            raise ValueError(f"missing version after operator {op!r}")
        if rest[0] in "><=^~":
            raise ValueError(f"invalid operator sequence in comparator {tok!r}")
        partial = _parse_partial(rest)
        if op == "^":
            comps.extend(_desugar_caret(partial))
        elif op == "~":
            comps.extend(_desugar_tilde(partial))
        else:
            comps.extend(_desugar_cmp(op, partial))
    return ComparatorSet(tuple(comps))


def parse_range(raw: str) -> RangeSet:
    text = raw.strip()
    if not text:
        raise ValueError("empty version range is not allowed")
    branches = text.split("||")
    sets: List[ComparatorSet] = []
    for branch in branches:
        if not branch.strip():
            raise ValueError(f"empty OR branch in version range {raw!r}")
        sets.append(_parse_comparator_set(branch))
    return RangeSet(raw=text, sets=tuple(sets))


def satisfies(version: Union[str, SemVer], range_expr: Union[str, RangeSet]) -> bool:
    ver = version if isinstance(version, SemVer) else parse_version(version)
    rng = range_expr if isinstance(range_expr, RangeSet) else parse_range(range_expr)
    return rng.test(ver)


def _parse_quoted_value(raw_val: str, context: str) -> str:
    s = raw_val.strip()
    if not s.startswith('"'):
        raise ValueError(f"{context}: expected double-quoted string value, got {raw_val!r}")
    out: List[str] = []
    i = 1
    closed = False
    while i < len(s):
        ch = s[i]
        if ch == "\\":
            if i + 1 >= len(s):
                raise ValueError(f"{context}: unterminated escape in string {raw_val!r}")
            nxt = s[i + 1]
            if nxt in ('"', "\\"):
                out.append(nxt)
                i += 2
                continue
            raise ValueError(f"{context}: unsupported escape \\{nxt} in string {raw_val!r}")
        if ch == '"':
            closed = True
            i += 1
            break
        out.append(ch)
        i += 1
    if not closed:
        raise ValueError(f"{context}: unterminated string value {raw_val!r}")
    trailing = s[i:].strip()
    if trailing and not (trailing.startswith("#") or trailing.startswith("//")):
        raise ValueError(f"{context}: unexpected trailing tokens after string: {trailing!r}")
    return "".join(out)


def parse_manifest_engines(manifest_text: str, source: str = "manifest.zm") -> Dict[str, str]:
    engines: Dict[str, str] = {}
    section = ""
    for lineno, raw_line in enumerate(manifest_text.splitlines(), start=1):
        line = raw_line.strip()
        if not line or line.startswith("#") or line.startswith("//"):
            continue
        if line.startswith("["):
            sm = _SECTION_RE.fullmatch(line)
            if not sm:
                raise ValueError(f"{source}:{lineno}: malformed section header {line!r}")
            section = sm.group(1).strip()
            continue
        if section != "engines":
            continue
        if "=" not in line:
            raise ValueError(f"{source}:{lineno}: expected key = \"value\" in [engines], got {line!r}")
        key, val = line.split("=", 1)
        key = key.strip()
        if not _ENGINE_KEY_RE.fullmatch(key):
            raise ValueError(f"{source}:{lineno}: invalid [engines] key {key!r}")
        if key in engines:
            raise ValueError(f"{source}:{lineno}: duplicate [engines] key {key!r}")
        parsed = _parse_quoted_value(val, f"{source}:{lineno} [engines].{key}").strip()
        if not parsed:
            raise ValueError(f"{source}:{lineno}: [engines].{key} must not be empty")
        engines[key] = parsed
    return engines


def read_manifest_zynx_range(manifest_path: pathlib.Path) -> Optional[str]:
    text = manifest_path.read_text(encoding="utf-8")
    engines = parse_manifest_engines(text, source=str(manifest_path))
    zynx_range = engines.get("zynx")
    if zynx_range is not None:
        # Validate syntax eagerly so invalid manifests always fail fast.
        parse_range(zynx_range)
    return zynx_range


_FORBIDDEN_ZP_EXTS = (".obj", ".o", ".lib", ".a", ".dll", ".so", ".dylib", ".exe")


def _zhf1_decompress(comp: bytes, expected_raw_len: int, context: str) -> bytes:
    if len(comp) < 11 or comp[:4] != b"ZHF1":
        raise ValueError(f"{context}: bad ZHF1 magic or truncated header")
    raw_len = struct.unpack_from("<I", comp, 4)[0]
    if raw_len != expected_raw_len:
        raise ValueError(f"{context}: ZHF1 raw_len mismatch ({raw_len} != {expected_raw_len})")
    max_bits = comp[8]
    sym_count = struct.unpack_from("<H", comp, 9)[0]
    if raw_len == 0:
        if max_bits != 0 or sym_count != 0 or len(comp) != 11:
            raise ValueError(f"{context}: invalid empty ZHF1 stream")
        return b""
    if not (1 <= sym_count <= 256) or not (1 <= max_bits <= 24):
        raise ValueError(f"{context}: invalid ZHF1 table bounds")
    pos = 11
    if pos + sym_count * 2 > len(comp):
        raise ValueError(f"{context}: truncated ZHF1 symbol table")
    syms: List[int] = []
    lens: List[int] = []
    bl_count = [0] * 32
    prev = -1
    saw_max = False
    kraft = 0
    for _ in range(sym_count):
        s, l = comp[pos], comp[pos + 1]
        pos += 2
        if s <= prev:
            raise ValueError(f"{context}: ZHF1 symbol table not strictly sorted")
        if l < 1 or l > max_bits:
            raise ValueError(f"{context}: ZHF1 code length out of range")
        if l == max_bits:
            saw_max = True
        prev = s
        syms.append(s)
        lens.append(l)
        bl_count[l] += 1
        kraft += 1 << (max_bits - l)
    if sym_count == 1:
        if not saw_max or max_bits != 1 or pos != len(comp):
            raise ValueError(f"{context}: invalid single-symbol ZHF1 stream")
        return bytes([syms[0]]) * raw_len
    if not saw_max or kraft != (1 << max_bits):
        raise ValueError(f"{context}: invalid ZHF1 Huffman tree (Kraft check failed)")
    first_code = [0] * 32
    first_sym = [0] * 32
    ordered = [0] * sym_count
    fill = [0] * 32
    code_acc = 0
    sym_acc = 0
    for bits in range(1, max_bits + 1):
        code_acc = (code_acc + bl_count[bits - 1]) << 1
        first_code[bits] = code_acc
        first_sym[bits] = sym_acc
        fill[bits] = sym_acc
        sym_acc += bl_count[bits]
    for s, l in zip(syms, lens):
        ordered[fill[l]] = s
        fill[l] += 1
    # Fast canonical lookup table for codes up to 16 bits; fallback bit-by-bit for longer codes.
    fast_bits = min(max_bits, 16)
    fast_sym = [-1] * (1 << fast_bits)
    fast_len = [0] * (1 << fast_bits)
    for bits in range(1, fast_bits + 1):
        cnt_l = bl_count[bits]
        if cnt_l == 0:
            continue
        shift = fast_bits - bits
        fc = first_code[bits]
        fs = first_sym[bits]
        for k in range(cnt_l):
            sym_val = ordered[fs + k]
            base = (fc + k) << shift
            end = base + (1 << shift)
            for idx in range(base, end):
                fast_sym[idx] = sym_val
                fast_len[idx] = bits

    out = bytearray(raw_len)
    bitbuf = 0
    bitcnt = 0
    comp_len = len(comp)
    fast_mask = (1 << fast_bits) - 1
    for opos in range(raw_len):
        while bitcnt < fast_bits and pos < comp_len:
            bitbuf = (bitbuf << 8) | comp[pos]
            pos += 1
            bitcnt += 8
        if bitcnt >= fast_bits:
            peek = (bitbuf >> (bitcnt - fast_bits)) & fast_mask
            fl = fast_len[peek]
            if fl > 0:
                bitcnt -= fl
                bitbuf &= (1 << bitcnt) - 1
                out[opos] = fast_sym[peek]
                continue
        code = 0
        found = False
        for l in range(1, max_bits + 1):
            if bitcnt == 0:
                if pos >= comp_len:
                    raise ValueError(f"{context}: truncated ZHF1 bitstream")
                bitbuf = (bitbuf << 8) | comp[pos]
                pos += 1
                bitcnt += 8
            bitcnt -= 1
            code = (code << 1) | ((bitbuf >> bitcnt) & 1)
            bitbuf &= (1 << bitcnt) - 1
            cnt_l = bl_count[l]
            if cnt_l > 0 and first_code[l] <= code < first_code[l] + cnt_l:
                out[opos] = ordered[first_sym[l] + (code - first_code[l])]
                found = True
                break
        if not found:
            raise ValueError(f"{context}: invalid ZHF1 code in bitstream")
    if pos != comp_len or not (0 <= bitcnt <= 7):
        raise ValueError(f"{context}: trailing bytes after ZHF1 bitstream")
    if bitcnt > 0 and (bitbuf & ((1 << bitcnt) - 1)) != 0:
        raise ValueError(f"{context}: non-zero ZHF1 padding bits")
    return bytes(out)


def _skip_zp_tlv(data: bytes, start: int, limit: int, label: str) -> int:
    if start + 4 > limit:
        raise ValueError(f"{label}: truncated TLV count")
    cnt = struct.unpack_from("<I", data, start)[0]
    pos = start + 4
    for _ in range(cnt):
        if pos + 8 > limit:
            raise ValueError(f"{label}: truncated TLV entry")
        _tag, elen = struct.unpack_from("<II", data, pos)
        pos += 8
        if pos + elen > limit:
            raise ValueError(f"{label}: truncated TLV payload")
        pos += elen
    return pos


def _parse_zxa1_archive(
    obj: bytes,
    zp_path: pathlib.Path,
    validate_layout: bool,
    allow_trailing_checksums: bool = False,
) -> Tuple[int, str]:
    if len(obj) < 12 or obj[:4] != b"ZXA1":
        raise ValueError(f"{zp_path}: missing embedded ZXA1 archive")
    aver, count = struct.unpack_from("<II", obj, 4)
    if aver != 1:
        raise ValueError(f"{zp_path}: unsupported ZXA1 version {aver} (expected 1)")

    apos = 12
    prev: Optional[str] = None
    entries: Dict[str, bytes] = {}
    for idx in range(count):
        if apos + 4 > len(obj):
            raise ValueError(f"{zp_path}: truncated ZXA1 entry path length")
        rlen = struct.unpack_from("<I", obj, apos)[0]
        apos += 4
        if apos + rlen + 12 > len(obj):
            raise ValueError(f"{zp_path}: truncated ZXA1 entry header")
        rel = obj[apos : apos + rlen].decode("utf-8")
        apos += rlen
        mode, mtime, clen = struct.unpack_from("<III", obj, apos)
        apos += 12
        if apos + clen > len(obj):
            raise ValueError(f"{zp_path}: truncated ZXA1 entry content for {rel!r}")
        content = obj[apos : apos + clen]
        apos += clen
        if validate_layout:
            if not rel or "\\" in rel or rel.startswith("/") or ":" in rel or ".." in rel.split("/"):
                raise ValueError(f"{zp_path}: unsafe or non-portable entry path {rel!r}")
            if rel in entries:
                raise ValueError(f"{zp_path}: duplicate entry path {rel!r}")
            if mode != 0o644:
                raise ValueError(f"{zp_path}: entry {rel!r} mode={oct(mode)}, expected 0o644")
            if mtime != 0:
                raise ValueError(f"{zp_path}: entry {rel!r} mtime={mtime}, expected 0")
            # Zynx v0.7.0 appends CHECKSUMS after the sorted source/manifest entries.
            is_trailing_ck = allow_trailing_checksums and rel == "CHECKSUMS" and idx == count - 1
            if not is_trailing_ck:
                if prev is not None and prev >= rel:
                    raise ValueError(f"{zp_path}: entries not strictly sorted ({prev!r}, {rel!r})")
                prev = rel
            if rel.lower().endswith(_FORBIDDEN_ZP_EXTS):
                raise ValueError(f"{zp_path}: forbidden binary entry {rel!r}")
            if b"\r\n" in content:
                raise ValueError(f"{zp_path}: entry {rel!r} contains CRLF")
        entries[rel] = content

    if apos != len(obj):
        raise ValueError(f"{zp_path}: trailing bytes in ZXA1 archive ({len(obj) - apos} bytes)")
    if "manifest.zm" not in entries:
        raise ValueError(f"{zp_path}: embedded ZXA1 archive is missing manifest.zm")
    if validate_layout:
        if "CHECKSUMS" not in entries:
            raise ValueError(f"{zp_path}: embedded ZXA1 archive is missing CHECKSUMS")
        mf_text = entries["manifest.zm"].decode("utf-8")
        if not re.search(r'^kind\s*=\s*"lib"\s*$', mf_text, re.M):
            raise ValueError(f"{zp_path}: manifest.zm missing kind = \"lib\"")
        for line in entries["CHECKSUMS"].decode("utf-8").splitlines():
            t = line.strip()
            if not t:
                continue
            h, rel = t.split(None, 1)
            if rel not in entries or hashlib.sha256(entries[rel]).hexdigest() != h.lower():
                raise ValueError(f"{zp_path}: CHECKSUMS mismatch for {rel!r}")
    return aver, entries["manifest.zm"].decode("utf-8")


def inspect_zp_archive(
    zp_path: pathlib.Path,
    expected_name: Optional[str] = None,
    validate_layout: bool = False,
) -> Tuple[int, int, int, str]:
    """Inspects either 8-section ZPX1 (ZPE1 footer, Zynx >= 0.7.0) or legacy ZPX1 (Zynx 0.6.x).

    Returns (zpx_abi, target_id, zxa_version, manifest_zm_text).
    """
    data = zp_path.read_bytes()
    n = len(data)
    if n < 12 or data[:4] != b"ZPX1":
        raise ValueError(f"{zp_path}: invalid ZPX1 magic")

    # 8-section ZPX1 format (Zynx >= 0.7.0) ends with 28-byte footer ending in b"ZPE1".
    if n >= 40 and data[-4:] == b"ZPE1":
        foff = n - 28
        check_off, tail_ext_off, total_size = struct.unpack_from("<QQQ", data, foff)
        if total_size != n or not (12 <= check_off <= tail_ext_off <= foff):
            raise ValueError(f"{zp_path}: invalid ZPE1 footer offsets or total_size mismatch")
        pos = 4
        if pos + 16 > check_off:
            raise ValueError(f"{zp_path}: truncated ZPX1 meta header")
        abi, target_id, flags, codec = struct.unpack_from("<IIII", data, pos)
        pos += 16
        if abi != 1:
            raise ValueError(f"{zp_path}: unsupported ZPX1 ABI version {abi} (expected 1)")
        if validate_layout and target_id != 0:
            raise ValueError(f"{zp_path}: target_id={target_id}, expected 0 (platform-independent)")
        if target_id not in (0, 1, 2, 3):
            raise ValueError(f"{zp_path}: unknown target_id {target_id}")
        if codec not in (0, 1):
            raise ValueError(f"{zp_path}: unsupported ZPX1 codec {codec}")

        meta_strs: List[str] = []
        for label in ("pkg_name", "pkg_ver", "comp_ver"):
            if pos + 4 > check_off:
                raise ValueError(f"{zp_path}: truncated {label} length")
            blen = struct.unpack_from("<I", data, pos)[0]
            pos += 4
            if pos + blen > check_off:
                raise ValueError(f"{zp_path}: truncated {label} body")
            meta_strs.append(data[pos : pos + blen].decode("utf-8"))
            pos += blen
        pkg_name = meta_strs[0]
        if expected_name is not None and pkg_name != expected_name:
            raise ValueError(f"{zp_path}: package name {pkg_name!r} != {expected_name!r}")

        if pos + 16 > check_off:
            raise ValueError(f"{zp_path}: truncated ZPX1 section lengths")
        iface_raw_len, iface_comp_len, data_raw_len, data_comp_len = struct.unpack_from("<IIII", data, pos)
        pos += 16

        iface_off = _skip_zp_tlv(data, pos, check_off, f"{zp_path}: header ext")
        data_off = iface_off + iface_comp_len
        if data_off + data_comp_len != check_off:
            raise ValueError(f"{zp_path}: ZPX1 section lengths do not match check_off")

        if check_off + 128 > tail_ext_off:
            raise ValueError(f"{zp_path}: truncated ZXC1 checksum header")
        if data[check_off : check_off + 4] != b"ZXC1":
            raise ValueError(f"{zp_path}: bad ZXC1 magic")
        stored_crc = struct.unpack_from("<I", data, check_off + 124)[0]
        actual_crc = zlib.crc32(data[check_off : check_off + 124]) & 0xFFFFFFFF
        if stored_crc != actual_crc:
            raise ValueError(f"{zp_path}: ZXC1 header CRC-32 mismatch")
        hash_algo = struct.unpack_from("<I", data, check_off + 4)[0]
        int_hash = data[check_off + 8 : check_off + 40]
        iface_hash = data[check_off + 40 : check_off + 72]
        raw_hash = data[check_off + 72 : check_off + 104]
        fec_algo = struct.unpack_from("<I", data, check_off + 104)[0]
        rec_pct, rs_k, rs_p, _rsv = struct.unpack_from("<BBBB", data, check_off + 108)
        num_stripes, protected_len, parity_len = struct.unpack_from("<III", data, check_off + 112)
        parity_off = check_off + 128
        if (
            hash_algo != 1
            or fec_algo != 1
            or not (1 <= rec_pct <= 10)
            or rs_k != 200
            or rs_p != rec_pct * 2
            or protected_len != check_off
            or parity_len != num_stripes * rs_p
            or parity_off + parity_len != tail_ext_off
        ):
            raise ValueError(f"{zp_path}: invalid ZXC1 recovery metadata")
        if hashlib.sha256(data[:check_off]).digest() != int_hash:
            raise ValueError(f"{zp_path}: integrity_sha256 mismatch")
        after_te = _skip_zp_tlv(data, tail_ext_off, foff, f"{zp_path}: trailer ext")
        if after_te != foff:
            raise ValueError(f"{zp_path}: trailing bytes in trailer extensions")

        iface_blob = data[iface_off : iface_off + iface_comp_len]
        iraw = _zhf1_decompress(iface_blob, iface_raw_len, f"{zp_path}[iface]") if (codec == 1 and (flags & 16)) else iface_blob
        if hashlib.sha256(iraw).digest() != iface_hash:
            raise ValueError(f"{zp_path}: interface_sha256 mismatch")
        if len(iraw) < 16 or iraw[:4] != b"ZXI1":
            raise ValueError(f"{zp_path}: invalid ZXI1 interface table magic")

        data_blob = data[data_off : data_off + data_comp_len]
        draw = _zhf1_decompress(data_blob, data_raw_len, f"{zp_path}[data]") if codec == 1 else data_blob
        if hashlib.sha256(draw).digest() != raw_hash:
            raise ValueError(f"{zp_path}: raw_data_sha256 mismatch")

        dpos = 0
        zxb1_ok = False
        zxa1_bytes: Optional[bytes] = None
        while dpos < len(draw):
            if dpos + 8 > len(draw):
                raise ValueError(f"{zp_path}: truncated ZPX1 data chunk header")
            ctag, clen = struct.unpack_from("<II", draw, dpos)
            dpos += 8
            if dpos + clen > len(draw):
                raise ValueError(f"{zp_path}: truncated ZPX1 data chunk body")
            cbytes = draw[dpos : dpos + clen]
            if ctag == 1:
                if len(cbytes) < 8 or cbytes[:4] != b"ZXB1" or struct.unpack_from("<I", cbytes, 4)[0] != 1:
                    raise ValueError(f"{zp_path}: invalid ZXB1 chunk")
                zxb1_ok = True
            elif ctag == 2:
                zxa1_bytes = cbytes
            dpos += clen
        if not zxb1_ok and zxa1_bytes is None:
            raise ValueError(f"{zp_path}: data section contains neither ZXB1 nor ZXA1 chunk")
        if zxa1_bytes is None:
            raise ValueError(f"{zp_path}: embedded ZXA1 archive missing (pack with --with-source)")
        zxa_ver, mf_text = _parse_zxa1_archive(
            zxa1_bytes,
            zp_path,
            validate_layout=validate_layout,
            allow_trailing_checksums=True,
        )
        return abi, target_id, zxa_ver, mf_text

    # Legacy uncompressed ZPX1 format (Zynx 0.6.x).
    abi, target_id = struct.unpack_from("<II", data, 4)
    if abi != 1:
        raise ValueError(f"{zp_path}: unsupported ZPX1 ABI version {abi} (expected 1)")
    if validate_layout and target_id != 0:
        raise ValueError(f"{zp_path}: target_id={target_id}, expected 0 (platform-independent)")

    pos = 12
    if pos + 4 > n:
        raise ValueError(f"{zp_path}: truncated package name length")
    nlen = struct.unpack_from("<I", data, pos)[0]
    pos += 4
    if pos + nlen + 4 > n:
        raise ValueError(f"{zp_path}: truncated package name")
    pkg_name = data[pos : pos + nlen].decode("utf-8")
    pos += nlen
    if expected_name is not None and pkg_name != expected_name:
        raise ValueError(f"{zp_path}: package name {pkg_name!r} != {expected_name!r}")

    vlen = struct.unpack_from("<I", data, pos)[0]
    pos += 4
    if pos + vlen + 32 + 4 > n:
        raise ValueError(f"{zp_path}: truncated package version or interface hash")
    pos += vlen
    iface_hash = data[pos : pos + 32]
    pos += 32

    slen = struct.unpack_from("<I", data, pos)[0]
    pos += 4
    if pos + slen + 4 > n:
        raise ValueError(f"{zp_path}: truncated primary source")
    src = data[pos : pos + slen]
    pos += slen

    olen = struct.unpack_from("<I", data, pos)[0]
    pos += 4
    if pos + olen + 32 != n:
        raise ValueError(f"{zp_path}: invalid payload length or missing trailing SHA-256")
    obj = data[pos : pos + olen]
    pos += olen
    pay_hash = data[pos : pos + 32]

    if validate_layout:
        if hashlib.sha256(struct.pack("<II", abi, target_id) + src).digest() != iface_hash:
            raise ValueError(f"{zp_path}: interface SHA-256 mismatch")
        if hashlib.sha256(src + obj).digest() != pay_hash:
            raise ValueError(f"{zp_path}: payload SHA-256 mismatch")
        if b"\r\n" in src:
            raise ValueError(f"{zp_path}: primary source contains CRLF")

    zxa_ver, mf_text = _parse_zxa1_archive(obj, zp_path, validate_layout=validate_layout)
    return abi, target_id, zxa_ver, mf_text


def extract_zp_manifest(zp_path: pathlib.Path) -> str:
    _abi, _target_id, _zxa_ver, mf_text = inspect_zp_archive(zp_path)
    return mf_text


def extract_tool_version(output: str, tool_name: str = "") -> str:
    first_line = ""
    for line in output.splitlines():
        s = line.strip()
        if s:
            first_line = s
            break
    if not first_line:
        raise ValueError(f"empty version output from {tool_name or 'tool'}")
    if tool_name:
        pat = re.compile(rf"^{re.escape(tool_name)}(?:\s+|-)({ _TOKEN_VER_RE.pattern })(?:\s|$)")
        m = pat.match(first_line)
        if m:
            ver = m.group(1)
            if ver.startswith("v"):
                ver = ver[1:]
            parse_version(ver)
            return ver
    if re.fullmatch(_TOKEN_VER_RE.pattern, first_line):
        ver = first_line[1:] if first_line.startswith("v") else first_line
        parse_version(ver)
        return ver
    raise ValueError(f"could not parse {tool_name or 'tool'} version from {first_line!r}")


def detect_tool_version(bin_path: str, tool_name: str) -> str:
    proc = subprocess.run(
        [bin_path, "--version"],
        check=False,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout).strip()
        raise ValueError(f"{tool_name} --version failed (exit {proc.returncode}): {err}")
    combined = proc.stdout if proc.stdout.strip() else proc.stderr
    return extract_tool_version(combined, tool_name=tool_name)


def _resolve_tool_versions(args: argparse.Namespace) -> List[Tuple[str, SemVer]]:
    resolved: List[Tuple[str, SemVer]] = []
    if args.version:
        resolved.append(("zynx", parse_version(args.version)))
    if args.zynx_bin:
        v = detect_tool_version(args.zynx_bin, "zynxc")
        resolved.append(("zynxc", parse_version(v)))
    if args.zxpkg_bin:
        v = detect_tool_version(args.zxpkg_bin, "zxpkg")
        resolved.append(("zxpkg", parse_version(v)))
    if not resolved:
        raise ValueError("specify --version or at least one of --zynx-bin / --zxpkg-bin")
    return resolved


def _check_against_tools(
    label: str,
    zynx_range: Optional[str],
    tools: Sequence[Tuple[str, SemVer]],
    allow_mismatch: bool,
) -> int:
    if zynx_range is None:
        print(f"[ok] {label}: engines.zynx unconstrained")
        return 0

    rng = parse_range(zynx_range)

    # Warn if zynxc and zxpkg versions differ (ignoring build metadata).
    by_name = {name: ver for name, ver in tools}
    if "zynxc" in by_name and "zxpkg" in by_name:
        if by_name["zynxc"].format_core() != by_name["zxpkg"].format_core():
            print(
                f"[warn] {label}: mixed toolchain versions: "
                f"zynxc {by_name['zynxc']} != zxpkg {by_name['zxpkg']}",
                file=sys.stderr,
            )

    failures = [
        f"{name} {ver}"
        for name, ver in tools
        if not rng.test(ver)
    ]
    summary = ", ".join(f"{name} {ver}" for name, ver in tools)
    if failures:
        msg = (
            f"{label}: active toolchain ({', '.join(failures)}) does not satisfy "
            f'engines.zynx = "{zynx_range}"'
        )
        if allow_mismatch:
            print(f"[warn] {msg} (ignored via --allow-mismatch)")
            return 0
        print(f"error: {msg}", file=sys.stderr)
        return 1

    print(f'[ok] {label}: engines.zynx "{zynx_range}" satisfied by {summary}')
    return 0


def _read_source_and_zp_range(
    manifest_arg: Optional[str],
    zp_arg: Optional[str],
    key: str = "zynx",
) -> Optional[str]:
    if manifest_arg:
        text = pathlib.Path(manifest_arg).read_text(encoding="utf-8")
        engines = parse_manifest_engines(text, source=manifest_arg)
        val = engines.get(key)
    elif zp_arg:
        zp_path = pathlib.Path(zp_arg)
        text = extract_zp_manifest(zp_path)
        engines = parse_manifest_engines(text, source=f"{zp_path}:manifest.zm")
        val = engines.get(key)
    else:
        raise ValueError("specify --manifest or --zp")
    if val is not None and key == "zynx":
        parse_range(val)
    return val


def _cmd_extract(args: argparse.Namespace) -> int:
    val = _read_source_and_zp_range(args.manifest, args.zp, key=args.key)
    if val is not None:
        print(val)
    return 0


def _cmd_check(args: argparse.Namespace) -> int:
    if args.range is not None:
        parse_range(args.range)
        zynx_range: Optional[str] = args.range.strip()
        label = args.label or "range"
    elif args.manifest:
        zynx_range = read_manifest_zynx_range(pathlib.Path(args.manifest))
        label = args.label or pathlib.Path(args.manifest).parent.name
    elif args.zp:
        zp_path = pathlib.Path(args.zp)
        engines = parse_manifest_engines(extract_zp_manifest(zp_path), source=f"{zp_path}:manifest.zm")
        zynx_range = engines.get("zynx")
        if zynx_range is not None:
            parse_range(zynx_range)
        label = args.label or zp_path.name
    else:
        raise ValueError("specify one of --range, --manifest, or --zp")

    tools = _resolve_tool_versions(args)
    return _check_against_tools(label, zynx_range, tools, args.allow_mismatch)


def _cmd_verify_zp_manifest(args: argparse.Namespace) -> int:
    mf_path = pathlib.Path(args.manifest)
    zp_path = pathlib.Path(args.zp)
    label = args.label or mf_path.parent.name

    src_range = read_manifest_zynx_range(mf_path)
    zp_engines = parse_manifest_engines(extract_zp_manifest(zp_path), source=f"{zp_path}:manifest.zm")
    zp_range = zp_engines.get("zynx")
    if zp_range is not None:
        parse_range(zp_range)

    if src_range != zp_range:
        print(
            f"error: {label}: embedded ZXA1 manifest.zm engines.zynx ({zp_range!r}) "
            f"does not match source manifest ({src_range!r})",
            file=sys.stderr,
        )
        return 1

    tools = _resolve_tool_versions(args)
    return _check_against_tools(label, src_range, tools, args.allow_mismatch)


def _cmd_check_all(args: argparse.Namespace) -> int:
    packages_dir = pathlib.Path(args.packages_dir)
    pkg_dirs = sorted(
        d for d in packages_dir.iterdir() if d.is_dir() and d.name.startswith("zx-")
    )
    if not pkg_dirs:
        raise ValueError(f"no zx-* package directories found under {packages_dir}")

    ver = parse_version(args.version)
    tools = [("zynx", ver)]
    rc = 0
    for pdir in pkg_dirs:
        mf = pdir / "manifest.zm"
        if not mf.is_file():
            raise ValueError(f"missing manifest.zm in {pdir}")
        zynx_range = read_manifest_zynx_range(mf)
        one_rc = _check_against_tools(pdir.name, zynx_range, tools, args.allow_mismatch)
        if one_rc != 0:
            rc = 1
    return rc


def _cmd_verify_zp_layout(args: argparse.Namespace) -> int:
    inspect_zp_archive(
        pathlib.Path(args.zp),
        expected_name=args.name or None,
        validate_layout=True,
    )
    return 0


def main(argv: Optional[Sequence[str]] = None) -> int:
    ap = argparse.ArgumentParser(
        description="Node.js (node-semver) compatible version range checker for Zynx-Packages"
    )
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_ext = sub.add_parser("extract", help="Extract an [engines] field from manifest.zm or .zp")
    g_ext = p_ext.add_mutually_exclusive_group(required=True)
    g_ext.add_argument("--manifest", help="Path to source manifest.zm")
    g_ext.add_argument("--zp", help="Path to packed .zp archive")
    p_ext.add_argument("--key", default="zynx", help="Key under [engines] (default: zynx)")

    p_chk = sub.add_parser("check", help="Check toolchain version(s) against an engines.zynx range")
    g_chk = p_chk.add_mutually_exclusive_group(required=True)
    g_chk.add_argument("--range", help="Explicit node-semver range string")
    g_chk.add_argument("--manifest", help="Path to source manifest.zm")
    g_chk.add_argument("--zp", help="Path to packed .zp archive")
    p_chk.add_argument("--version", help="Explicit Zynx SemVer version")
    p_chk.add_argument("--zynx-bin", help="Path to zynxc binary")
    p_chk.add_argument("--zxpkg-bin", help="Path to zxpkg binary")
    p_chk.add_argument("--label", default="", help="Package/label name for diagnostics")
    p_chk.add_argument("--allow-mismatch", action="store_true", help="Warn instead of failing on mismatch")

    p_ver = sub.add_parser(
        "verify-zp-manifest",
        help="Verify embedded ZXA1 manifest.zm matches source engines.zynx and satisfies toolchain",
    )
    p_ver.add_argument("--manifest", required=True, help="Path to source manifest.zm")
    p_ver.add_argument("--zp", required=True, help="Path to packed .zp archive")
    p_ver.add_argument("--version", help="Explicit Zynx SemVer version")
    p_ver.add_argument("--zynx-bin", help="Path to zynxc binary")
    p_ver.add_argument("--zxpkg-bin", help="Path to zxpkg binary")
    p_ver.add_argument("--label", default="", help="Package/label name for diagnostics")
    p_ver.add_argument("--allow-mismatch", action="store_true", help="Warn instead of failing on version mismatch")

    p_all = sub.add_parser("check-all", help="Check all zx-* manifests in a directory against a Zynx version")
    p_all.add_argument("--packages-dir", required=True, help="Path to packages/ directory")
    p_all.add_argument("--version", required=True, help="Zynx SemVer version")
    p_all.add_argument("--allow-mismatch", action="store_true", help="Warn instead of failing on mismatch")

    p_lay = sub.add_parser(
        "verify-zp-layout",
        help="Validate ZPX1/ZXA1 cross-platform container layout (8-section ZPE1 or legacy 0.6.x)",
    )
    p_lay.add_argument("--zp", required=True, help="Path to packed .zp archive")
    p_lay.add_argument("--name", default="", help="Expected embedded package name")

    args = ap.parse_args(argv)
    try:
        if args.cmd == "extract":
            return _cmd_extract(args)
        if args.cmd == "check":
            return _cmd_check(args)
        if args.cmd == "verify-zp-manifest":
            return _cmd_verify_zp_manifest(args)
        if args.cmd == "verify-zp-layout":
            return _cmd_verify_zp_layout(args)
        if args.cmd == "check-all":
            return _cmd_check_all(args)
        raise ValueError(f"unknown subcommand {args.cmd!r}")
    except (ValueError, OSError, UnicodeDecodeError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
