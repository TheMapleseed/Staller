#!/usr/bin/env bash
# Staller — macOS installer: hdiutil attach → ditto .app → hdiutil detach. Receipt for uninstall.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
# shellcheck source=lib/dmg.sh
source "${SCRIPT_DIR}/lib/dmg.sh"

VERBOSE=0
DRY_RUN=0
INSTALL_SCOPE="system"
MANIFEST="${SCRIPT_DIR}/config/manifest.json"

usage() {
  cat >&2 <<EOF
Usage: $(basename "$0") [options]

  --manifest PATH   Alternate manifest (default: config/manifest.json)
  --user            Install for current user (~/Applications/…, user receipt)
  --system          Install for all users (default; sudo for /Applications)
  -n, --dry-run     Print actions only
  -v, --verbose     Verbose logging
  -h, --help        This help

Each manifest item: DMG path (repo-relative or absolute), destination .app path,
optional \"app\" bundle name inside the image (see config/manifest.json).

Then: uninstall.sh with the same --user or --system scope.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --manifest) MANIFEST="$2"; shift 2 ;;
    --user) INSTALL_SCOPE="user"; shift ;;
    --system) INSTALL_SCOPE="system"; shift ;;
    -n|--dry-run) DRY_RUN=1; shift ;;
    -v|--verbose) VERBOSE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (try --help)" ;;
  esac
done

require_macos
[[ -f "$MANIFEST" ]] || die "manifest not found: $MANIFEST"

ROOT="$SCRIPT_DIR"
export INSTALL_SCOPE VERBOSE STALLER_ID

user_applications() {
  printf '%s/Applications\n' "$HOME"
}

apply_user_dest() {
  local dst="$1"
  if [[ "$INSTALL_SCOPE" != "user" ]]; then
    printf '%s\n' "$dst"
    return
  fi
  case "$dst" in
    /Applications/*)
      printf '%s%s\n' "$(user_applications)" "${dst#/Applications}"
      ;;
    *)
      printf '%s\n' "$dst"
      ;;
  esac
}

need_sudo_for() {
  local dst="$1"
  [[ "$INSTALL_SCOPE" == "user" ]] && return 1
  [[ "$dst" == /Applications/* ]] || [[ "$dst" == /Library/* ]]
}

resolve_src() {
  local rel="$1"
  if [[ "$rel" == /* ]]; then
    printf '%s\n' "$rel"
  else
    printf '%s\n' "${ROOT}/${rel}"
  fi
}

run_install_dmg() {
  local src_rel="$1"
  local dst="$2"
  local app_name="${3:-}"
  local dmg_path
  dmg_path="$(resolve_src "$src_rel")"

  if [[ "$DRY_RUN" == 1 ]]; then
    _log "[dry-run] hdiutil attach $dmg_path → ditto <bundle> → $dst → hdiutil detach"
    [[ -z "$app_name" ]] || _log "[dry-run] bundle name: $app_name"
    return 0
  fi

  [[ -f "$dmg_path" ]] || die "DMG not found: $dmg_path"

  local mp=""
  staller_dmg_cleanup() {
    staller_dmg_detach "$mp"
  }
  trap staller_dmg_cleanup EXIT INT HUP

  mp="$(staller_dmg_attach "$dmg_path")"
  verbose "DMG mounted at: $mp"

  local src_app
  src_app="$(staller_dmg_find_app "$mp" "$app_name")"
  verbose "installing bundle: $src_app"

  local parent
  parent="$(dirname "$dst")"
  if [[ ! -d "$parent" ]]; then
    if is_root; then
      mkdir -p "$parent"
    else
      mkdir -p "$parent" || die "cannot create $parent (try sudo or --user)"
    fi
  fi

  ditto --noqtn "$src_app" "$dst"
  verbose "installed: $dst"

  staller_dmg_detach "$mp"
  mp=""
  trap - EXIT INT HUP
}

main() {
  local id ver
  id="$(json_get "$MANIFEST" identifier 2>/dev/null)" || true
  ver="$(json_get "$MANIFEST" version 2>/dev/null)" || true
  [[ -n "$id" ]] || id="$STALLER_ID"
  [[ -n "$ver" ]] || ver="0.0.0"
  _log "Staller install: $id $ver (scope=$INSTALL_SCOPE)"

  STALLER_ID="$id"

  local items_json
  items_json="$(python3 - "$MANIFEST" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    m = json.load(f)
for it in m.get("items") or []:
    if it.get("type") != "dmg":
        continue
    print(
        it.get("src", ""),
        it.get("dst", ""),
        it.get("app") or "",
        sep="\t",
    )
PY
)"

  [[ -n "$items_json" ]] || die "manifest has no dmg items"

  while IFS=$'\t' read -r src_raw dst_raw app_raw; do
    [[ -n "$src_raw" ]] || continue
    dst_raw="${dst_raw#"${dst_raw%%[![:space:]]*}"}"
    dst_raw="${dst_raw%"${dst_raw##*[![:space:]]}"}"
    app_raw="${app_raw#"${app_raw%%[![:space:]]*}"}"
    app_raw="${app_raw%"${app_raw##*[![:space:]]}"}"
    local dst
    dst="$(apply_user_dest "$dst_raw")"

    if need_sudo_for "$dst_raw" && ! is_root; then
      die "destination requires administrator rights: $dst_raw (re-run with sudo, or use --user)"
    fi

    run_install_dmg "$src_raw" "$dst" "$app_raw"
  done <<< "$items_json"

  if [[ "$DRY_RUN" == 1 ]]; then
    _log "[dry-run] would write receipt to $(receipt_path)"
    exit 0
  fi

  if [[ "$INSTALL_SCOPE" == "user" ]]; then
    write_receipt "$ROOT" "$MANIFEST"
  else
    if ! is_root; then
      die "writing system receipt requires root; re-run with sudo"
    fi
    write_receipt "$ROOT" "$MANIFEST"
    chmod 755 "$(dirname "$(receipt_path)")" 2>/dev/null || true
  fi

  _log "Install complete. Uninstall with: ${SCRIPT_DIR}/uninstall.sh $([[ "$INSTALL_SCOPE" == user ]] && echo --user)"
}

main
