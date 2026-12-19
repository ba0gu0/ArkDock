#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1:-}" in
  '') mode=generate ;;
  --check) mode=check ;;
  *) printf 'Usage: %s [--check]\n' "$0" >&2; exit 2 ;;
esac

icons=desktop/src-tauri/icons
tauri=desktop/node_modules/.bin/tauri
if [[ ! -x "$tauri" ]]; then
  echo 'Tauri CLI missing: run bun install in desktop/ first.' >&2
  exit 1
fi
scratch="$(mktemp -d "${TMPDIR:-/tmp}/arkdock-icons.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
"$tauri" icon "$icons/icon.svg" --output "$scratch" > "$scratch/render.log" 2>&1 || {
  cat "$scratch/render.log" >&2
  exit 1
}

stale=0
sync_asset() {
  local source="$1" destination="$2"
  if [[ "$destination" == *.icns ]]; then
    if [[ -f "$destination" ]] && python3 scripts/compare_icns.py "$source" "$destination"; then
      return
    fi
  elif cmp -s "$source" "$destination"; then
    return
  fi
  if [[ "$mode" == check ]]; then
    printf 'Stale brand icon: %s\n' "$destination" >&2
    stale=1
  else
    cp "$source" "$destination"
  fi
}

for asset in 32x32.png 128x128.png 128x128@2x.png icon.png icon.icns icon.ico; do
  sync_asset "$scratch/$asset" "$icons/$asset"
done
sync_asset "$scratch/icon.png" mobile/AppScope/resources/base/media/app_icon.png
sync_asset "$scratch/icon.png" mobile/entry/src/main/resources/base/media/icon.png

if (( stale )); then
  echo 'Run bash scripts/generate_icons.sh to sync from the Snap-Dock Modules master SVG.' >&2
  exit 1
fi
echo 'Snap-Dock Modules icon assets are in sync.'
