#!/usr/bin/env bash
set -euo pipefail

PKG_FILTER=""
ZYNX_HOME="${ZYNX_HOME:-}"
BIN_DIR="${ZYNX_BIN_DIR:-}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="$REPO_ROOT/dist"
KEEP_WORK=0
ALLOW_ZYNX_MISMATCH=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --package)
      [[ $# -lt 2 ]] && { echo "Missing value for --package" >&2; exit 2; }
      PKG_FILTER="$2"; shift 2 ;;
    --zynx-home)
      [[ $# -lt 2 ]] && { echo "Missing value for --zynx-home" >&2; exit 2; }
      ZYNX_HOME="$2"; shift 2 ;;
    --bin-dir)
      [[ $# -lt 2 ]] && { echo "Missing value for --bin-dir" >&2; exit 2; }
      BIN_DIR="$2"; shift 2 ;;
    --out-dir)
      [[ $# -lt 2 ]] && { echo "Missing value for --out-dir" >&2; exit 2; }
      OUT_DIR="$2"; shift 2 ;;
    --keep-work) KEEP_WORK=1; shift ;;
    --allow-zynx-mismatch) ALLOW_ZYNX_MISMATCH=1; shift ;;
    -h|--help)
      echo "Usage: scripts/verify.sh [--package <zx-name>] [--zynx-home <dir>] [--bin-dir <dir>] [--out-dir <dir>] [--keep-work] [--allow-zynx-mismatch]"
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

LOCAL_TOOLCHAIN="$REPO_ROOT/.toolchain"
if [[ -n "$BIN_DIR" ]]; then
  BIN_ROOT="$BIN_DIR"
elif [[ -f "$LOCAL_TOOLCHAIN/zxpkg$EXE_SUFFIX" && -f "$LOCAL_TOOLCHAIN/zynxc$EXE_SUFFIX" ]]; then
  BIN_ROOT="$LOCAL_TOOLCHAIN"
  echo "[info] Using local toolchain override: $BIN_ROOT"
else
  BIN_ROOT="$ZYNX_HOME/target/bootstrap-native"
fi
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

SEMVER_PY="$REPO_ROOT/scripts/semver.py"
if [[ ! -f "$SEMVER_PY" ]]; then
  echo "Required version checker not found: $SEMVER_PY" >&2
  exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 is required to validate [engines].zynx version ranges." >&2
  exit 1
fi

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

parse_manifest_field() {
  local file="$1" field="$2"
  python3 - "$file" "$field" <<'PY'
import sys
path, field = sys.argv[1], sys.argv[2]
section = ""
for raw in open(path, encoding="utf-8"):
    line = raw.strip()
    if not line or line.startswith("#") or line.startswith("//"):
        continue
    if line.startswith("[") and line.endswith("]"):
        section = line[1:-1].strip()
        continue
    if "=" not in line:
        continue
    k, v = [p.strip() for p in line.split("=", 1)]
    if field == "dependencies":
        if section == "dependencies":
            print(k)
        continue
    if section:
        continue
    if k == field:
        print(v.strip('"'))
        break
PY
}

transitive_deps() {
  python3 - "$PACKAGES_ROOT" "$1" <<'PY'
import pathlib, sys
root, target = pathlib.Path(sys.argv[1]), sys.argv[2]
pkgs = {}
for d in sorted(p for p in root.iterdir() if p.is_dir() and p.name.startswith("zx-")):
    mf = d / "manifest.zm"
    if not mf.is_file():
        continue
    name = ""
    deps = []
    sec = ""
    for raw in mf.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or line.startswith("//"):
            continue
        if line.startswith("[") and line.endswith("]"):
            sec = line[1:-1].strip()
            continue
        if "=" not in line:
            continue
        k, v = (p.strip() for p in line.split("=", 1))
        if sec == "dependencies":
            deps.append(k)
        elif not sec and k == "name":
            name = v.strip('"')
    pkgs[name] = deps
state = {}
out = []
def visit(n):
    st = state.get(n, 0)
    if st == 2:
        return
    if st == 1:
        raise SystemExit(f"Dependency cycle involving {n!r}")
    state[n] = 1
    for dep in pkgs.get(n, []):
        if dep not in pkgs:
            raise SystemExit(f"Unknown dependency {dep!r} referenced by {n!r}")
        visit(dep)
    state[n] = 2
    if n != target:
        out.append(n)
visit(target)
for n in out:
    print(n)
PY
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

CHECKED_ZP_ENGINES=""
verify_zp_engine_manifest() {
  local pkg_name="$1" manifest_path="$2" zp_file="$3"
  local cache_key="${pkg_name}|${zp_file}"
  case " $CHECKED_ZP_ENGINES " in
    *" $cache_key "*) return 0 ;;
  esac
  if [[ "$ALLOW_ZYNX_MISMATCH" -eq 1 ]]; then
    if ! python3 "$SEMVER_PY" verify-zp-manifest --manifest "$manifest_path" --zp "$zp_file" --zynx-bin "$ZYNXC" --zxpkg-bin "$ZXPKG" --label "$pkg_name" --allow-mismatch; then
      echo "Embedded manifest / engine compatibility check failed for '$pkg_name' ($zp_file)." >&2
      exit 1
    fi
  else
    if ! python3 "$SEMVER_PY" verify-zp-manifest --manifest "$manifest_path" --zp "$zp_file" --zynx-bin "$ZYNXC" --zxpkg-bin "$ZXPKG" --label "$pkg_name"; then
      echo "Embedded manifest / engine compatibility check failed for '$pkg_name' ($zp_file)." >&2
      exit 1
    fi
  fi
  CHECKED_ZP_ENGINES="$CHECKED_ZP_ENGINES $cache_key"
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
  if [[ ! "$PKG_FILTER" =~ ^zx-[A-Za-z0-9._-]+$ ]]; then
    echo "Invalid package name '$PKG_FILTER': must start with 'zx-'." >&2
    exit 1
  fi
  if [[ ! -d "$PACKAGES_ROOT/$PKG_FILTER" ]]; then
    echo "Package directory not found: $PACKAGES_ROOT/$PKG_FILTER" >&2
    exit 1
  fi
  PKG_DIRS=("$PACKAGES_ROOT/$PKG_FILTER")
else
  while IFS= read -r d; do
    PKG_DIRS+=("$d")
  done < <(find "$PACKAGES_ROOT" -mindepth 1 -maxdepth 1 -type d -name 'zx-*' | sort)
fi

if [[ ${#PKG_DIRS[@]} -eq 0 ]]; then
  echo "No zx-* package directories found under $PACKAGES_ROOT." >&2
  exit 1
fi

for dir in "${PKG_DIRS[@]}"; do
  mf="$dir/manifest.zm"
  if [[ ! -f "$mf" ]]; then
    echo "Missing manifest.zm in $dir" >&2
    exit 1
  fi
  name="$(parse_manifest_field "$mf" name)"
  version="$(parse_manifest_field "$mf" version)"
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

  verify_zp_engine_manifest "$name" "$mf" "$zp_path"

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
  while IFS= read -r dep_name; do
    [[ -z "$dep_name" ]] && continue
    dmf="$PACKAGES_ROOT/$dep_name/manifest.zm"
    dver="$(parse_manifest_field "$dmf" version)"
    dep_zp="$OUT_DIR/${dep_name}-${dver}.zp"
    if [[ ! -f "$dep_zp" ]]; then
      echo "Built dependency not found: $dep_zp (required by $name)" >&2
      exit 1
    fi
    verify_zp_engine_manifest "$dep_name" "$dmf" "$dep_zp"
    dep_sha="$(sha256_file "$dep_zp")"
    "$ZXPKG" import "$dep_zp" --dir "$consumer" --sha256 "$dep_sha"
  done < <(transitive_deps "$name")
  "$ZXPKG" import "$zp_path" --dir "$consumer" --sha256 "$actual_sha"
  "$ZXPKG" verify --dir "$consumer"
  list_out="$("$ZXPKG" list --dir "$consumer")"
  echo "$list_out"
  echo "$list_out" | grep -q "$name" && echo "$list_out" | grep -q "$version" && echo "$list_out" | grep -Eq '(^|[[:space:]])ok($|[[:space:]])'
  echo "[ok] zxpkg import/verify/list verified for $name"

  lib_dir="$WORK_DIR/libs-$name"
  mkdir -p "$lib_dir"
  for cand_dir in "$PACKAGES_ROOT"/zx-*; do
    [[ -d "$cand_dir" ]] || continue
    cmf="$cand_dir/manifest.zm"
    [[ -f "$cmf" ]] || continue
    cname="$(parse_manifest_field "$cmf" name)"
    cver="$(parse_manifest_field "$cmf" version)"
    cand_zp="$OUT_DIR/${cname}-${cver}.zp"
    if [[ -f "$cand_zp" ]]; then
      cp -f "$cand_zp" "$lib_dir/${cname}.zp"
    fi
  done
  cp -f "$zp_path" "$lib_dir/${name}.zp"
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

  chmod +x "$host_bin"
  run_err_file="$WORK_DIR/${name}-stderr.log"
  set +e
  run_out="$("$host_bin" 2>"$run_err_file")"
  run_rc=$?
  set -e
  if [[ "$run_rc" -ne 0 ]]; then
    echo "Consumer binary exited with $run_rc for $name" >&2
    if [[ -n "$run_out" ]]; then
      echo "--- stdout ---" >&2
      echo "$run_out" >&2
    fi
    if [[ -s "$run_err_file" ]]; then
      echo "--- stderr ---" >&2
      cat "$run_err_file" >&2
    fi
    exit "$run_rc"
  fi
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
