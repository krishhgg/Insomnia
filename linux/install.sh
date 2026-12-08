#!/usr/bin/env bash
# Install insomnia for the current user. Nothing is installed system-wide.
#   ./install.sh             command + eye icon
#   ./install.sh --autostart also start the eye icon at login
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
bin="${HOME}/.local/bin"
conf="${XDG_CONFIG_HOME:-${HOME}/.config}/insomnia"
autostart="${XDG_CONFIG_HOME:-${HOME}/.config}/autostart"

for cmd in python3 nmcli systemd-inhibit; do
  command -v "$cmd" >/dev/null || { echo "missing: $cmd" >&2; exit 1; }
done

install -Dm755 "$here/bin/insomnia" "$bin/insomnia"
install -Dm755 "$here/bin/insomnia-tray" "$bin/insomnia-tray"
if [ ! -e "$conf/config.ini" ]; then
  install -Dm600 "$here/config.example.ini" "$conf/config.ini"
  echo "wrote $conf/config.ini; set 'hotspot =' to use the hotspot fallback"
fi

if [ "${1:-}" = "--autostart" ]; then
  mkdir -p "$autostart"
  cat >"$autostart/insomnia-tray.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Insomnia
Comment=Eye icon to keep the laptop awake
Exec=$bin/insomnia-tray
Icon=view-reveal-symbolic
X-GNOME-Autostart-enabled=true
EOF
  echo "eye icon will start at login"
fi

if ! python3 -c 'import gi; gi.require_version("AyatanaAppIndicator3", "0.1")' 2>/dev/null; then
  echo "for the eye icon: sudo apt install gir1.2-ayatanaappindicator3-0.1"
fi
case ":$PATH:" in *":$bin:"*) ;; *) echo "add $bin to your PATH" ;; esac
echo "installed. try: insomnia --check"
