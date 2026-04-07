#!/usr/bin/env bash
# Shared helpers for Staller install/uninstall on macOS.

set -euo pipefail

STALLER_ID="${STALLER_ID:-com.staller}"
RECEIPT_DIR_SYSTEM="/Library/Application Support/Staller"
RECEIPT_DIR_USER="${HOME}/Library/Application Support/Staller"
RECEIPT_FILE="install-receipt.json"

_log() { printf '%s\n' "$*" >&2; }
verbose() { [[ "${VERBOSE:-0}" == 1 ]] && _log "[verbose] $*"; }
die() { _log "error: $*"; exit 1; }

is_root() { [[ "$(id -u)" -eq 0 ]]; }

require_macos() {
  [[ "$(uname -s)" == "Darwin" ]] || die "this suite is for macOS only"
}

json_get() {
  python3 - "$@" <<'PY'
import json, sys
path = sys.argv[1]
key = sys.argv[2]
with open(path, encoding="utf-8") as f:
    data = json.load(f)
val = data.get(key)
if val is None:
    sys.exit(1)
if isinstance(val, (dict, list)):
    json.dump(val, sys.stdout)
else:
    print(val)
PY
}

receipt_path() {
  if [[ "${INSTALL_SCOPE:-system}" == "user" ]]; then
    printf '%s/%s\n' "$RECEIPT_DIR_USER" "$RECEIPT_FILE"
  else
    printf '%s/%s\n' "$RECEIPT_DIR_SYSTEM" "$RECEIPT_FILE"
  fi
}

ensure_receipt_dir() {
  local dir
  dir="$(dirname "$(receipt_path)")"
  if [[ ! -d "$dir" ]]; then
    mkdir -p "$dir" || die "cannot create receipt directory: $dir"
  fi
}

# Merge new receipt with existing (for upgrades): union of paths, latest metadata.
write_receipt() {
  local root="$1"
  local manifest_path="$2"
  local dest
  dest="$(receipt_path)"
  ensure_receipt_dir

  python3 - "$root" "$manifest_path" "$dest" "$STALLER_ID" <<'PY'
import json, os, sys
root, manifest_path, receipt_path, staller_id = sys.argv[1:5]

scope = os.environ.get("INSTALL_SCOPE", "system")
home = os.environ.get("HOME", "")


def resolve_dst(dst: str) -> str:
    dst = (dst or "").strip()
    if not dst:
        return ""
    if scope != "user":
        return os.path.normpath(dst)
    if dst.startswith("/Applications/"):
        return os.path.normpath(
            os.path.join(home, "Applications", dst[len("/Applications/") :].lstrip("/"))
        )
    return os.path.normpath(dst)


with open(manifest_path, encoding="utf-8") as f:
    manifest = json.load(f)

items = manifest.get("items") or []
paths = []
for it in items:
    t = it.get("type")
    if t == "dmg":
        raw = it.get("dst", "")
        resolved = resolve_dst(raw)
        if resolved:
            paths.append(resolved)

new_data = {
    "identifier": manifest.get("identifier", staller_id),
    "version": manifest.get("version", "0.0.0"),
    "installed_at": __import__("datetime").datetime.now(__import__("datetime").timezone.utc).isoformat(),
    "install_root": root,
    "manifest_path": manifest_path,
    "paths": paths,
}

if os.path.isfile(receipt_path):
    try:
        with open(receipt_path, encoding="utf-8") as f:
            old = json.load(f)
        old_paths = old.get("paths") or []
        merged = sorted(set(old_paths) | set(paths), key=lambda p: (-len(p), p))
        new_data["paths"] = merged
        new_data["previous_version"] = old.get("version")
    except Exception:
        pass

with open(receipt_path, "w", encoding="utf-8") as f:
    json.dump(new_data, f, indent=2)
    f.write("\n")
PY
  chmod 644 "$dest" 2>/dev/null || true
  verbose "wrote receipt: $dest"
}

read_receipt_paths() {
  local rp
  rp="$(receipt_path)"
  [[ -f "$rp" ]] || die "no receipt at $rp (nothing to uninstall or wrong scope)"
  python3 - "$rp" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    data = json.load(f)
for p in sorted(data.get("paths") or [], key=lambda x: (-len(x), x)):
    print(p)
PY
}

remove_path() {
  local p="$1"
  [[ -e "$p" ]] || { verbose "skip missing: $p"; return 0; }
  if [[ -d "$p" ]]; then
    rm -rf "$p"
  else
    rm -f "$p"
  fi
  verbose "removed: $p"
}
