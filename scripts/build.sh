#!/usr/bin/env bash
set -euo pipefail

PKG_FILTER=""
ZYNX_HOME="${ZYNX_HOME:-}"
BIN_DIR="${ZYNX_BIN_DIR:-}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="$REPO_ROOT/dist"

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
    -h|--help)
      echo "Usage: scripts/build.sh [--package <zx-name>] [--zynx-home <dir>] [--bin-dir <dir>] [--out-dir <dir>]"
      exit 0
      ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [[ -z "$ZYNX_HOME" ]]; then
  ZYNX_HOME="$(cd "$REPO_ROOT/.." && pwd)/Zynx"
fi

EXE_SUFFIX=""
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) EXE_SUFFIX=".exe" ;;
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
    echo "Required Zynx toolchain path not found: $req (set ZYNX_HOME or --zynx-home)" >&2
    exit 1
  fi
done

mkdir -p "$OUT_DIR"
WORK_DIR="$REPO_ROOT/.work/build-$$"
mkdir -p "$WORK_DIR"
trap 'rm -rf "$WORK_DIR"' EXIT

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
import re, sys
path, field = sys.argv[1], sys.argv[2]
in_sec = False
for raw in open(path, encoding="utf-8"):
    line = raw.strip()
    if not line or line.startswith("#") or line.startswith("//"):
        continue
    if line.startswith("["):
        in_sec = True
        continue
    if in_sec or "=" not in line:
        continue
    k, v = [p.strip() for p in line.split("=", 1)]
    if k == field:
        if field == "exports":
            for m in re.findall(r'"([^"]+)"', v):
                print(m)
        else:
            print(v.strip('"'))
        break
PY
}

for dir in "${PKG_DIRS[@]}"; do
  base="$(basename "$dir")"
  mf="$dir/manifest.zm"
  if [[ ! -f "$mf" ]]; then
    echo "Missing manifest.zm in $dir" >&2
    exit 1
  fi
  name="$(parse_manifest_field "$mf" name)"
  version="$(parse_manifest_field "$mf" version)"
  kind="$(parse_manifest_field "$mf" kind)"
  if [[ "$name" != "$base" || ! "$name" =~ ^zx-[A-Za-z0-9._-]+$ ]]; then
    echo "Manifest name '$name' invalid or does not match directory '$base'." >&2
    exit 1
  fi
  if [[ -z "$version" || ! "$version" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "Invalid version '$version' in $mf." >&2
    exit 1
  fi
  if [[ "$kind" != "lib" ]]; then
    echo "Unsupported kind '$kind' in $mf (expected 'lib')." >&2
    exit 1
  fi

  dep_lib_dir="$WORK_DIR/deps"
  rm -rf "$dep_lib_dir"
  mkdir -p "$dep_lib_dir"
  for cand_dir in "$PACKAGES_ROOT"/zx-*; do
    [[ -d "$cand_dir" ]] || continue
    cmf="$cand_dir/manifest.zm"
    [[ -f "$cmf" ]] || continue
    cname="$(parse_manifest_field "$cmf" name)"
    cver="$(parse_manifest_field "$cmf" version)"
    cand_zp="$OUT_DIR/${cname}-${cver}.zp"
    if [[ "$cname" != "$name" && -f "$cand_zp" ]]; then
      cp -f "$cand_zp" "$dep_lib_dir/${cname}.zp"
    fi
  done

  exports_found=0
  while IFS= read -r exp; do
    [[ -z "$exp" ]] && continue
    exports_found=1
    exp_path="$dir/$exp"
    if [[ ! -f "$exp_path" ]]; then
      echo "Exported file not found: $exp_path" >&2
      exit 1
    fi
    echo "[check] $name: $exp"
    check_zp="$WORK_DIR/${name}-check.zp"
    rm -f "$check_zp"
    "$ZYNXC" build --lib=zp --std-dir "$STD_DIR" -L "$dep_lib_dir" "$exp_path" -o "$check_zp"
    rm -f "$check_zp"
  done < <(parse_manifest_field "$mf" exports)

  if [[ "$exports_found" -eq 0 ]]; then
    echo "Missing exports in $mf." >&2
    exit 1
  fi

  out_file="$OUT_DIR/${name}-${version}.zp"
  echo "[pack]  $name $version -> $out_file"
  "$ZXPKG" pack --dir "$dir" -o "$out_file" --zynxc "$ZYNXC" --std-dir "$STD_DIR"
done

SUMS_FILE="$OUT_DIR/SHA256SUMS"
: > "$SUMS_FILE"
while IFS= read -r zp; do
  h="$(sha256_file "$zp")"
  printf '%s  %s\n' "$h" "$(basename "$zp")" >> "$SUMS_FILE"
done < <(find "$OUT_DIR" -mindepth 1 -maxdepth 1 -type f -name '*.zp' | sort)

echo "Checksums written to: $SUMS_FILE"
