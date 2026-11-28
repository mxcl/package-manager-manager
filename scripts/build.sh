#!/bin/bash
set -euo pipefail

usage() {
  echo 'Usage: scripts/build.sh [--install] [--run]'
}
run=false
for arg in "$@"; do
  case "$arg" in
    --install) ;; # Installation is the default.
    --run) run=true ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 64 ;;
  esac
done

root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/scripts/build-app.bash"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
app="$work/$app_name.app"
codesign_args=(--force --sign "$sign_identity")
if [[ "$sign_identity" != "-" ]]; then
  codesign_args+=(--options runtime --timestamp=none)
fi
build_app "$app" "" \
  -Xswiftc -no-whole-module-optimization \
  -Xswiftc -disable-cmo \
  -Xswiftc -incremental

kill_existing() {
  pkill -x "$executable" 2>/dev/null || true
  pkill -x "$helper_executable" 2>/dev/null || true
  for _ in {1..50}; do
    { pgrep -x "$executable" >/dev/null || pgrep -x "$helper_executable" >/dev/null; } || return 0
    sleep 0.1
  done
  pkill -9 -x "$executable" 2>/dev/null || true
  pkill -9 -x "$helper_executable" 2>/dev/null || true
}

final_app="${APP_PATH:-/Applications/$app_name.app}"
if $run || [[ "$final_app" == "/Applications/$app_name.app" ]]; then
  kill_existing
fi
mkdir -p "$(dirname "$final_app")"
rm -rf "$final_app"
mv "$app" "$final_app"
printf 'Installed %s\n' "$final_app"
if $run; then
  open "$final_app"
fi
