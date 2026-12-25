#!/usr/bin/env bash
set -euo pipefail

PKG_FILTER=""
ZYNX_HOME="${ZYNX_HOME:-}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="$REPO_ROOT/dist"
KEEP_WORK=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --package) PKG_FILTER="$2"; shift 2 ;;
    --zynx-home) ZYNX_HOME="$2"; shift 2 ;;
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --keep-work) KEEP_WORK=1; shift ;;
    -h|--help)
      echo "Usage: scripts/verify.sh [--package <zx-name>] [--zynx-home <dir>] [--out-dir <dir>] [--keep-work]"
      exit 0
      ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [[ -z "$ZYNX_HOME" ]]; then
  ZYNX_HOME="$(cd "$REPO_ROOT/.." && pwd)/Zynx"
fi

EXE_SUFFIX=""
HOST_TARGET="linux-x64"
case "$(uname -s)" in
  Darwin) HOST_TARGET="macos-arm64" ;;
  MINGW*|MSYS*|CYGWIN*) HOST_TARGET="windows-x64"; EXE_SUFFIX=".exe" ;;
esac

BIN_ROOT="$ZYNX_HOME/target/bootstrap-native"
ZXPKG="$BIN_ROOT/zxpkg$EXE_SUFFIX"
ZYNXC="$BIN_ROOT/zynxc$EXE_SUFFIX"
if [[ ! -f "$ZYNXC" ]]; then
  ZYNXC="$BIN_ROOT/stage3/zynxc_3$EXE_SUFFIX"
fi
STD_DIR="$ZYNX_HOME/std"

for req in "$ZXPKG" "$ZYNXC" "$STD_DIR"; do
  if [[ ! -e "$req" ]]; then
    echo "Required Zynx toolchain path not found: $req" >&2
    exit 1
  fi
done

SUMS_FILE="$OUT_DIR/SHA256SUMS"
if [[ ! -f "$SUMS_FILE" ]]; then
  echo "Missing $SUMS_FILE. Run scripts/build.sh first." >&2
  exit 1
fi

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print tolower($1)}'
  else
    shasum -a 256 "$1" | awk '{print tolower($1)}'
  fi
}

verify_zp_layout() {
  python3 - "$1" "$2" <<'PY'
import hashlib, re, struct, sys

path, expected_name = sys.argv[1], sys.argv[2]
data = open(path, "rb").read()
if len(data) < 12 or data[:4] != b"ZPX1":
    raise SystemExit(f"{path}: bad ZPX1 magic")
abi, target_id = struct.unpack_from("<II", data, 4)
if abi != 1:
    raise SystemExit(f"{path}: unsupported ABI version {abi}")
if target_id != 0:
    raise SystemExit(f"{path}: target_id={target_id}, expected 0 (platform-independent)")

pos = 12
nlen = struct.unpack_from("<I", data, pos)[0]; pos += 4
pkg_name = data[pos:pos + nlen].decode("utf-8"); pos += nlen
if pkg_name != expected_name:
    raise SystemExit(f"{path}: package name {pkg_name!r} != {expected_name!r}")
vlen = struct.unpack_from("<I", data, pos)[0]; pos += 4 + vlen
if pos + 32 + 4 > len(data):
    raise SystemExit(f"{path}: truncated interface SHA-256")
iface_hash = data[pos:pos + 32]; pos += 32
slen = struct.unpack_from("<I", data, pos)[0]; pos += 4
src = data[pos:pos + slen]; pos += slen
olen = struct.unpack_from("<I", data, pos)[0]; pos += 4
obj = data[pos:pos + olen]; pos += olen
if pos + 32 != len(data):
    raise SystemExit(f"{path}: expected exact 32-byte trailing payload SHA-256 (rem={len(data) - pos})")
digest = data[pos:pos + 32]
if hashlib.sha256(struct.pack("<II", abi, target_id) + src).digest() != iface_hash:
    raise SystemExit(f"{path}: interface SHA-256 mismatch")
if hashlib.sha256(src + obj).digest() != digest:
    raise SystemExit(f"{path}: payload SHA-256 mismatch")
if b"\r\n" in src:
    raise SystemExit(f"{path}: primary source contains CRLF")

if len(obj) < 12 or obj[:4] != b"ZXA1":
    raise SystemExit(f"{path}: missing ZXA1 archive")
aver, count = struct.unpack_from("<II", obj, 4)
if aver != 1:
    raise SystemExit(f"{path}: unsupported ZXA1 version {aver}")

forbidden = (".obj", ".o", ".lib", ".a", ".dll", ".so", ".dylib", ".exe")
apos = 12
prev = None
entries = {}
for _ in range(count):
    rlen = struct.unpack_from("<I", obj, apos)[0]; apos += 4
    rel = obj[apos:apos + rlen].decode("utf-8"); apos += rlen
    mode, mtime, clen = struct.unpack_from("<III", obj, apos); apos += 12
    content = obj[apos:apos + clen]; apos += clen
    if "\\" in rel or rel.startswith("/") or ":" in rel or ".." in rel.split("/"):
        raise SystemExit(f"{path}: unsafe or non-portable entry path {rel!r}")
    if mode != 0o644:
        raise SystemExit(f"{path}: entry {rel!r} mode={oct(mode)}, expected 0o644")
    if mtime != 0:
        raise SystemExit(f"{path}: entry {rel!r} mtime={mtime}, expected 0")
    if prev is not None and prev >= rel:
        raise SystemExit(f"{path}: entries not strictly sorted ({prev!r}, {rel!r})")
    prev = rel
    if rel.lower().endswith(forbidden):
        raise SystemExit(f"{path}: forbidden binary entry {rel!r}")
    if b"\r\n" in content:
        raise SystemExit(f"{path}: entry {rel!r} contains CRLF")
    entries[rel] = content

if "manifest.zm" not in entries or "CHECKSUMS" not in entries:
    raise SystemExit(f"{path}: missing manifest.zm or CHECKSUMS")
if not re.search(r'^kind\s*=\s*"lib"\s*$', entries["manifest.zm"].decode("utf-8"), re.M):
    raise SystemExit(f"{path}: manifest.zm missing kind = \"lib\"")
for line in entries["CHECKSUMS"].decode("utf-8").splitlines():
    t = line.strip()
    if not t:
        continue
    h, rel = t.split(None, 1)
    if rel not in entries or hashlib.sha256(entries[rel]).hexdigest() != h.lower():
        raise SystemExit(f"{path}: CHECKSUMS mismatch for {rel!r}")
PY
}

WORK_DIR="$REPO_ROOT/.work/verify-$$"
mkdir -p "$WORK_DIR"
cleanup() {
  if [[ "$KEEP_WORK" -eq 0 ]]; then
    rm -rf "$WORK_DIR"
  fi
}
trap cleanup EXIT

PACKAGES_ROOT="$REPO_ROOT/packages"
PKG_DIRS=()
if [[ -n "$PKG_FILTER" ]]; then
  PKG_DIRS=("$PACKAGES_ROOT/$PKG_FILTER")
else
  while IFS= read -r d; do
    PKG_DIRS+=("$d")
  done < <(find "$PACKAGES_ROOT" -mindepth 1 -maxdepth 1 -type d -name 'zx-*' | sort)
fi

for dir in "${PKG_DIRS[@]}"; do
  mf="$dir/manifest.zm"
  name="$(python3 -c 'import sys; [print(l.split("=",1)[1].strip().strip("\"")) for l in open(sys.argv[1]) if l.strip().startswith("name")]' "$mf" | head -n1)"
  version="$(python3 -c 'import sys; [print(l.split("=",1)[1].strip().strip("\"")) for l in open(sys.argv[1]) if l.strip().startswith("version")]' "$mf" | head -n1)"
  zp_name="${name}-${version}.zp"
  zp_path="$OUT_DIR/$zp_name"

  expected_sha="$(awk -v f="$zp_name" '$2 == f {print tolower($1)}' "$SUMS_FILE")"
  actual_sha="$(sha256_file "$zp_path")"
  if [[ -z "$expected_sha" || "$actual_sha" != "$expected_sha" ]]; then
    echo "SHA256SUMS mismatch for $zp_name" >&2
    exit 1
  fi
  echo "[ok] SHA256SUMS matches $zp_name ($actual_sha)"

  verify_zp_layout "$zp_path" "$name"
  echo "[ok] Cross-platform ZPX1/ZXA1 layout verified for $name"

  p1="$WORK_DIR/${name}-repro-1.zp"
  p2="$WORK_DIR/${name}-repro-2.zp"
  "$ZXPKG" pack --dir "$dir" -o "$p1" --zynxc "$ZYNXC" --std-dir "$STD_DIR" >/dev/null
  "$ZXPKG" pack --dir "$dir" -o "$p2" --zynxc "$ZYNXC" --std-dir "$STD_DIR" >/dev/null
  s1="$(sha256_file "$p1")"
  s2="$(sha256_file "$p2")"
  if [[ "$s1" != "$s2" || "$s1" != "$actual_sha" ]]; then
    echo "Non-deterministic .zp build for $name" >&2
    exit 1
  fi
  echo "[ok] Deterministic rebuild verified for $name"

  consumer="$WORK_DIR/consumer-$name"
  mkdir -p "$consumer"
  "$ZXPKG" import "$zp_path" --dir "$consumer" --sha256 "$actual_sha"
  "$ZXPKG" verify --dir "$consumer"
  list_out="$("$ZXPKG" list --dir "$consumer")"
  echo "$list_out"
  echo "$list_out" | grep -q "$name" && echo "$list_out" | grep -q "$version" && echo "$list_out" | grep -q " ok"
  echo "[ok] zxpkg import/verify/list verified for $name"

  lib_dir="$WORK_DIR/libs-$name"
  mkdir -p "$lib_dir"
  cp "$zp_path" "$lib_dir/${name}.zp"
  alias="$(printf '%s' "$name" | tr -c 'A-Za-z0-9_' '_')"
  main_zx="$consumer/main.zx"
  pkg_test_dir="$REPO_ROOT/tests/$name"
  pkg_test_main="$pkg_test_dir/main.zx"
  pkg_test_expected="$pkg_test_dir/expected.out"
  if [[ -f "$pkg_test_main" ]]; then
    cp "$pkg_test_main" "$main_zx"
  else
    cat > "$main_zx" <<EOF
import "$name" as $alias;

fn main() => int {
    return 0;
}
EOF
  fi

  zynxc_ver="$("$ZYNXC" --version 2>/dev/null || true)"
  verify_binfmt_py="$ZYNX_HOME/scripts/verify_binfmt.py"
  host_bin=""
  built_bins=()
  for target in windows-x64 linux-x64 macos-arm64; do
    ext=""
    [[ "$target" == "windows-x64" ]] && ext=".exe"
    out_bin="$consumer/main-${target}${ext}"
    "$ZYNXC" build --std-dir "$STD_DIR" --target "$target" -L "$lib_dir" "$main_zx" -o "$out_bin"
    built_bins+=("$out_bin")
    [[ "$target" == "$HOST_TARGET" ]] && host_bin="$out_bin"
  done
  echo "[ok] Cross-target consumer build (windows-x64, linux-x64, macos-arm64) verified for $name"

  if command -v python3 >/dev/null 2>&1 && [[ -f "$verify_binfmt_py" ]]; then
    bf_flags=()
    if [[ "$zynxc_ver" == *"0.6.0-alpha.1"* ]]; then
      bf_flags+=(--allow-no-aslr --allow-no-gnu-stack)
    else
      # Zynx >= 93816f0 validates embedded ZXA1 archives inside ZPX1 `.zp` packages.
      bf_flags+=("$zp_path")
    fi
    python3 "$verify_binfmt_py" "${bf_flags[@]}" "${built_bins[@]}"
    echo "[ok] verify_binfmt.py passed for $name artifacts"
  fi

  run_out="$("$host_bin")"
  if [[ -f "$pkg_test_main" && -f "$pkg_test_expected" ]]; then
    if ! python3 - "$pkg_test_expected" "$run_out" "$name" <<'PY'
import sys
exp_path, actual, pkg = sys.argv[1], sys.argv[2], sys.argv[3]
expected = open(exp_path, "r", encoding="utf-8", newline="").read().replace("\r\n", "\n").rstrip("\n")
actual_norm = actual.replace("\r\n", "\n").rstrip("\n")
if actual_norm != expected:
    raise SystemExit(f"Unexpected output for {pkg}:\nExpected:\n{expected}\nActual:\n{actual_norm}")
PY
    then
      exit 1
    fi
    echo "[ok] Consumer (-L) test output verified for $name"
  else
    echo "[ok] Consumer (-L) run verified for $name"
  fi
done

echo "Verification passed for ${#PKG_DIRS[@]} package(s)."
