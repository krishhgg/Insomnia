#!/usr/bin/env bash
# Remove insomnia. Your config is kept unless you pass --purge.
set -euo pipefail

cfg="${XDG_CONFIG_HOME:-${HOME}/.config}"
pkill -TERM -f "${HOME}/.local/bin/insomnia-tray" 2>/dev/null || true
rm -f "${HOME}/.local/bin/insomnia" "${HOME}/.local/bin/insomnia-tray" "$cfg/autostart/insomnia-tray.desktop"
if [ "${1:-}" = "--purge" ]; then
  rm -rf "$cfg/insomnia"
fi
echo "insomnia removed"
