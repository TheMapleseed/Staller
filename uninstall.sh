#!/usr/bin/env bash
# Staller — macOS uninstaller. Removes paths recorded in the install receipt.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

VERBOSE=0
DRY_RUN=0
INSTALL_SCOPE="system"

usage() {
  cat >&2 <<EOF
Usage: $(basename "$0") [options]

  --user            Use user-scope receipt (same as install --user)
  --system          Use system receipt (default)
  -n, --dry-run     Print removals without deleting
  -v, --verbose     Verbose logging
  -h, --help        This help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --user) INSTALL_SCOPE="user"; shift ;;
    --system) INSTALL_SCOPE="system"; shift ;;
    -n|--dry-run) DRY_RUN=1; shift ;;
    -v|--verbose) VERBOSE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (try --help)" ;;
  esac
done

require_macos
export INSTALL_SCOPE VERBOSE

RP="$(receipt_path)"
[[ -f "$RP" ]] || die "receipt not found: $RP"

if [[ "$INSTALL_SCOPE" == "system" ]] && ! is_root; then
  die "system uninstall requires sudo (receipt is under /Library)"
fi

PATHS=()
while IFS= read -r line || [[ -n "$line" ]]; do
  [[ -n "$line" ]] && PATHS+=("$line")
done < <(read_receipt_paths)
[[ "${#PATHS[@]}" -gt 0 ]] || die "receipt contains no paths"

_log "Staller uninstall (${#PATHS[@]} paths)"

for p in "${PATHS[@]}"; do
  if [[ "$DRY_RUN" == 1 ]]; then
    if [[ -e "$p" ]]; then
      _log "[dry-run] rm -rf $p"
    else
      verbose "[dry-run] missing: $p"
    fi
  else
    remove_path "$p"
  fi
done

if [[ "$DRY_RUN" == 1 ]]; then
  _log "[dry-run] would remove receipt: $RP"
  exit 0
fi

rm -f "$RP"
verbose "removed receipt: $RP"

# Prune empty Staller support dirs
support_dir="$(dirname "$RP")"
if [[ -d "$support_dir" ]] && [[ -z "$(ls -A "$support_dir" 2>/dev/null)" ]]; then
  rmdir "$support_dir" 2>/dev/null || true
fi

_log "Uninstall complete."
