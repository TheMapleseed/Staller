#!/usr/bin/env bash
# Mount downloaded .dmg images, locate .app bundles, detach. macOS hdiutil.

set -euo pipefail

# Attach DMG; print absolute mount point to stdout. Dies on failure.
staller_dmg_attach() {
  local dmg_path="$1"
  [[ -f "$dmg_path" ]] || die "DMG not found: $dmg_path"
  python3 - "$dmg_path" <<'PY'
import plistlib
import subprocess
import sys

dmg = sys.argv[1]
try:
    out = subprocess.check_output(
        [
            "hdiutil",
            "attach",
            dmg,
            "-nobrowse",
            "-readonly",
            "-plist",
        ],
        stderr=subprocess.STDOUT,
    )
except subprocess.CalledProcessError as e:
    sys.stderr.buffer.write(e.output)
    sys.exit(e.returncode)

pl = plistlib.loads(out)
for ent in pl.get("system-entities") or []:
    mp = ent.get("mount-point")
    if mp:
        print(mp)
        sys.exit(0)
sys.stderr.write("error: no mount-point in hdiutil -plist output\n")
sys.exit(1)
PY
}

staller_dmg_detach() {
  local mp="$1"
  [[ -n "$mp" ]] || return 0
  hdiutil detach "$mp" -quiet 2>/dev/null || hdiutil detach "$mp" -force -quiet || true
}

# Print path to one .app inside mount (top-level first, then shallow search).
staller_dmg_find_app() {
  local mp="$1"
  local want="${2:-}"

  if [[ -n "$want" ]]; then
    case "$want" in
      *.app) ;;
      *) want="${want}.app" ;;
    esac
    if [[ -d "$mp/$want" ]]; then
      printf '%s\n' "$mp/$want"
      return 0
    fi
    local hit
    hit="$(find "$mp" -maxdepth 8 -name "$want" -type d 2>/dev/null | head -1)"
    [[ -n "$hit" ]] || die "DMG has no bundle named $want (set \"app\" in manifest to the exact .app name)"
    printf '%s\n' "$hit"
    return 0
  fi

  local hits=()
  local line
  while IFS= read -r line; do
    [[ -n "$line" ]] && hits+=("$line")
  done < <(find "$mp" -maxdepth 1 -name "*.app" -type d 2>/dev/null)

  if [[ "${#hits[@]}" -eq 1 ]]; then
    printf '%s\n' "${hits[0]}"
    return 0
  fi
  if [[ "${#hits[@]}" -gt 1 ]]; then
    die "DMG contains multiple .app bundles; set \"app\" in manifest to one of: $(printf '%s ' "${hits[@]##*/}")"
  fi

  hits=()
  while IFS= read -r line; do
    [[ -n "$line" ]] && hits+=("$line")
  done < <(find "$mp" -maxdepth 3 -name "*.app" -type d 2>/dev/null)

  if [[ "${#hits[@]}" -eq 1 ]]; then
    printf '%s\n' "${hits[0]}"
    return 0
  fi
  if [[ "${#hits[@]}" -gt 1 ]]; then
    die "DMG contains multiple .app bundles under subfolders; set \"app\" in manifest to the bundle name to install"
  fi

  die "no .app bundle found in DMG (expected at top level or within one subfolder)"
}
