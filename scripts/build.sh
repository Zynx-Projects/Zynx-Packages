#!/usr/bin/env bash
set -euo pipefail

PKG_FILTER=""
ZYNX_HOME="${ZYNX_HOME:-}"
BIN_DIR="${ZYNX_BIN_DIR:-}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="$REPO_ROOT/dist"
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
    --allow-zynx-mismatch)
      ALLOW_ZYNX_MISMATCH=1; shift ;;
    -h|--help)
      echo "Usage: scripts/build.sh [--package <zx-name>] [--zynx-home <dir>] [--bin-dir <dir>] [--out-dir <dir>] [--allow-zynx-mismatch]"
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

SEMVER_PY="$REPO_ROOT/scripts/semver.py"
if [[ ! -f "$SEMVER_PY" ]]; then
  echo "Required version checker not found: $SEMVER_PY" >&2
  exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 is required to validate [engines].zynx version ranges." >&2
  exit 1
fi

mkdir -p "$OUT_DIR"
WORK_DIR="$REPO_ROOT/.work/build-$$"
mkdir -p "$WORK_DIR"
trap 'rm -rf "$WORK_DIR"' EXIT

parse_manifest_field() {
  local file="$1" field="$2"
  python3 - "$file" "$field" <<'PY'
import re, sys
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
        if field == "exports":
            for m in re.findall(r'"([^"]+)"', v):
                print(m)
        else:
            print(v.strip('"'))
        break
PY
}

topo_sort_packages() {
  python3 - "$PACKAGES_ROOT" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
pkgs = {}
for d in sorted(p for p in root.iterdir() if p.is_dir() and p.name.startswith("zx-")):
    mf = d / "manifest.zm"
    if not mf.is_file():
        raise SystemExit(f"Missing manifest.zm in {d}")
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
    if name != d.name:
        raise SystemExit(f"Manifest name {name!r} does not match directory {d.name!r}")
    pkgs[name] = deps
if not pkgs:
    raise SystemExit(f"No zx-* package directories found under {root}")
indeg = {n: 0 for n in pkgs}
adj = {n: [] for n in pkgs}
for n, deps in pkgs.items():
    for dep in deps:
        if dep not in pkgs:
            raise SystemExit(f"Package {n!r} declares unknown dependency {dep!r}")
        adj[dep].append(n)
        indeg[n] += 1
ready = sorted(n for n, d in indeg.items() if d == 0)
out = []
while ready:
    cur = ready.pop(0)
    out.append(cur)
    for nxt in adj[cur]:
        indeg[nxt] -= 1
        if indeg[nxt] == 0:
            ready.append(nxt)
    ready.sort()
if len(out) != len(pkgs):
    stuck = ", ".join(sorted(n for n, d in indeg.items() if d > 0))
    raise SystemExit(f"Dependency cycle detected among packages: {stuck}")
for n in out:
    print(n)
PY
}

PACKAGES_ROOT="$REPO_ROOT/packages"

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

CHECKED_ENGINES=""
check_engine_compat() {
  local pkg_name="$1" manifest_path="$2"
  case " $CHECKED_ENGINES " in
    *" $pkg_name "*) return 0 ;;
  esac
  if [[ "$ALLOW_ZYNX_MISMATCH" -eq 1 ]]; then
    if ! python3 "$SEMVER_PY" check --manifest "$manifest_path" --zynx-bin "$ZYNXC" --zxpkg-bin "$ZXPKG" --label "$pkg_name" --allow-mismatch; then
      echo "Engine compatibility check failed for '$pkg_name' (pass --allow-zynx-mismatch to override for debugging)." >&2
      exit 1
    fi
  else
    if ! python3 "$SEMVER_PY" check --manifest "$manifest_path" --zynx-bin "$ZYNXC" --zxpkg-bin "$ZXPKG" --label "$pkg_name"; then
      echo "Engine compatibility check failed for '$pkg_name' (pass --allow-zynx-mismatch to override for debugging)." >&2
      exit 1
    fi
  fi
  CHECKED_ENGINES="$CHECKED_ENGINES $pkg_name"
}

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
  while IFS= read -r pname; do
    [[ -z "$pname" ]] && continue
    PKG_DIRS+=("$PACKAGES_ROOT/$pname")
  done < <(topo_sort_packages)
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

ZXPKG_HAS_WITH_SOURCE=0
if "$ZXPKG" --help 2>&1 | grep -q -- "--with-source"; then
  ZXPKG_HAS_WITH_SOURCE=1
fi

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

  while IFS= read -r dep_name; do
    [[ -z "$dep_name" ]] && continue
    check_engine_compat "$dep_name" "$PACKAGES_ROOT/$dep_name/manifest.zm"
  done < <(transitive_deps "$name")
  check_engine_compat "$name" "$mf"

  dep_lib_dir="$WORK_DIR/deps"
  rm -rf "$dep_lib_dir"
  mkdir -p "$dep_lib_dir"
  while IFS= read -r dep_name; do
    [[ -z "$dep_name" ]] && continue
    dmf="$PACKAGES_ROOT/$dep_name/manifest.zm"
    if [[ ! -f "$dmf" ]]; then
      echo "Missing dependency manifest: $dmf (required by $name)" >&2
      exit 1
    fi
    dver="$(parse_manifest_field "$dmf" version)"
    dep_zp="$OUT_DIR/${dep_name}-${dver}.zp"
    if [[ ! -f "$dep_zp" ]]; then
      echo "Missing built dependency '$dep_name' ($dep_zp) required by '$name'. Build dependencies first or omit --package." >&2
      exit 1
    fi
    cp -f "$dep_zp" "$dep_lib_dir/${dep_name}.zp"
  done < <(parse_manifest_field "$mf" dependencies)
  for cand_dir in "$PACKAGES_ROOT"/zx-*; do
    [[ -d "$cand_dir" ]] || continue
    cmf="$cand_dir/manifest.zm"
    [[ -f "$cmf" ]] || continue
    cname="$(parse_manifest_field "$cmf" name)"
    cver="$(parse_manifest_field "$cmf" version)"
    cand_zp="$OUT_DIR/${cname}-${cver}.zp"
    if [[ "$cname" != "$name" && -f "$cand_zp" && ! -f "$dep_lib_dir/${cname}.zp" ]]; then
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
  pack_args=(pack --dir "$dir" -o "$out_file" --zynxc "$ZYNXC" --std-dir "$STD_DIR")
  if [[ "$ZXPKG_HAS_WITH_SOURCE" -eq 1 ]]; then
    pack_args+=(--with-source -L "$dep_lib_dir")
  fi
  "$ZXPKG" "${pack_args[@]}"
done

SUMS_FILE="$OUT_DIR/SHA256SUMS"
: > "$SUMS_FILE"
while IFS= read -r zp; do
  h="$(sha256_file "$zp")"
  printf '%s  %s\n' "$h" "$(basename "$zp")" >> "$SUMS_FILE"
done < <(find "$OUT_DIR" -mindepth 1 -maxdepth 1 -type f -name '*.zp' | sort)

echo "Checksums written to: $SUMS_FILE"
