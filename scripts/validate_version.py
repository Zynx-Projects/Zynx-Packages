#!/usr/bin/env python3
"""Validate Zynx-Packages global version rules (V<MAJOR>.<MINOR>.<PATCH>).

Rules:
  - Format: uppercase 'V' + three non-negative integers without leading zeros.
  - MAJOR (1st): compatible Zynx major version (matches Zynx v<MAJOR>.y.z).
  - MINOR (2nd): incremented on breaking package changes; NEVER resets on MAJOR bump.
  - PATCH (3rd): incremented on package updates; resets to 0 when MINOR increments.
"""

from __future__ import annotations

import argparse
import pathlib
import re
import subprocess
import sys
from typing import Optional, Tuple

GLOBAL_VER_RE = re.compile(r"^V(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$")
STABLE_ZYNX_VER_RE = re.compile(r"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$")


def parse_global_version(raw: str, label: str = "global version") -> Tuple[int, int, int]:
    m = GLOBAL_VER_RE.match(raw)
    if not m:
        raise ValueError(
            f"invalid {label} {raw!r}: expected V<MAJOR>.<MINOR>.<PATCH> "
            "(uppercase 'V', no leading zeros, no prerelease suffix)"
        )
    return int(m.group(1)), int(m.group(2)), int(m.group(3))


def parse_stable_zynx_version(raw: str) -> Tuple[int, int, int]:
    ver = raw[1:] if raw.startswith("v") else raw
    m = STABLE_ZYNX_VER_RE.match(ver)
    if not m:
        raise ValueError(
            f"invalid Zynx stable version {raw!r}: expected <MAJOR>.<MINOR>.<PATCH> "
            "(stable releases only; prerelease/draft versions are not allowed)"
        )
    return int(m.group(1)), int(m.group(2)), int(m.group(3))


def check_transition(prev_str: str, cur_str: str) -> None:
    p_maj, p_min, p_pat = parse_global_version(prev_str, "previous version")
    c_maj, c_min, c_pat = parse_global_version(cur_str, "current version")

    if c_maj < p_maj:
        raise ValueError(
            f"invalid version transition {prev_str} -> {cur_str}: "
            f"MAJOR (compatible Zynx version) cannot regress ({c_maj} < {p_maj})"
        )
    if c_min < p_min:
        raise ValueError(
            f"invalid version transition {prev_str} -> {cur_str}: "
            f"MINOR (breaking-change counter) must never reset or regress ({c_min} < {p_min})"
        )
    if c_min > p_min:
        if c_pat != 0:
            raise ValueError(
                f"invalid version transition {prev_str} -> {cur_str}: "
                f"PATCH must reset to 0 when MINOR increments (got {c_pat})"
            )
    else:
        if c_pat < p_pat:
            raise ValueError(
                f"invalid version transition {prev_str} -> {cur_str}: "
                f"PATCH cannot regress when MINOR is unchanged ({c_pat} < {p_pat})"
            )
        if c_maj == p_maj and c_pat == p_pat:
            raise ValueError(
                f"invalid version transition {prev_str} -> {cur_str}: "
                "version must advance beyond previous tag"
            )


def find_previous_git_tag(exclude_tag: Optional[str]) -> Optional[str]:
    proc = subprocess.run(
        ["git", "tag", "--list", "V[0-9]*.[0-9]*.[0-9]*"],
        capture_output=True,
        text=True,
        check=True,
    )
    candidates = []
    for line in proc.stdout.splitlines():
        t = line.strip()
        if not t or (exclude_tag and t == exclude_tag):
            continue
        if GLOBAL_VER_RE.match(t):
            candidates.append((parse_global_version(t), t))
    if not candidates:
        return None
    candidates.sort(key=lambda item: item[0])
    return candidates[-1][1]


def main() -> int:
    ap = argparse.ArgumentParser(description="Validate Zynx-Packages V<MAJOR>.<MINOR>.<PATCH> version")
    ap.add_argument("--version-file", default="VERSION", help="Path to VERSION SSOT file")
    ap.add_argument("--tag", default="", help="Optional git release tag that must match VERSION")
    ap.add_argument("--zynx-version", default="", help="Optional Zynx stable version (e.g. 0.6.0)")
    ap.add_argument("--prev-tag", default="", help="Optional explicit previous global tag for transition check")
    ap.add_argument("--check-git-tags", action="store_true", help="Check transition against latest V* git tag")
    ap.add_argument("--github-output", default="", help="Optional path to append GitHub Actions outputs")
    args = ap.parse_args()

    try:
        vpath = pathlib.Path(args.version_file)
        if not vpath.is_file():
            raise ValueError(f"version file not found: {vpath}")
        raw_content = vpath.read_text(encoding="utf-8")
        if "\r" in raw_content:
            raise ValueError(f"version file contains CR line endings: {vpath}")
        lines = [line.strip() for line in raw_content.splitlines() if line.strip()]
        if len(lines) != 1:
            raise ValueError(f"version file {vpath} must contain exactly one non-empty line, got {len(lines)}")
        cur_ver = lines[0]
        c_maj, c_min, c_pat = parse_global_version(cur_ver, f"{vpath}")

        if args.tag:
            parse_global_version(args.tag, "release tag")
            if args.tag != cur_ver:
                raise ValueError(f"release tag {args.tag!r} does not match {vpath} ({cur_ver!r})")

        if args.zynx_version:
            z_maj, _, _ = parse_stable_zynx_version(args.zynx_version)
            if c_maj != z_maj:
                raise ValueError(
                    f"global version {cur_ver} MAJOR ({c_maj}) does not match "
                    f"Zynx stable version {args.zynx_version} MAJOR ({z_maj})"
                )

        if args.prev_tag and args.check_git_tags:
            raise ValueError("use either --prev-tag or --check-git-tags, not both")

        prev_tag: Optional[str] = args.prev_tag or None
        if args.check_git_tags:
            prev_tag = find_previous_git_tag(args.tag or None)

        if prev_tag:
            check_transition(prev_tag, cur_ver)

        if args.github_output:
            with open(args.github_output, "a", encoding="utf-8", newline="\n") as fh:
                fh.write(f"global_version={cur_ver}\n")
                fh.write(f"global_major={c_maj}\n")
                fh.write(f"global_minor={c_min}\n")
                fh.write(f"global_patch={c_pat}\n")
                if prev_tag:
                    fh.write(f"previous_tag={prev_tag}\n")

        print(cur_ver)
        return 0
    except ValueError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    except subprocess.CalledProcessError as exc:
        print(f"error: git command failed: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
