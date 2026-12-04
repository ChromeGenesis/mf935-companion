#!/usr/bin/env bash
# Installs (or removes) the per-app PC data usage collector.
#
#   sudo tool/setup_pc_usage.sh
#   sudo tool/setup_pc_usage.sh --uninstall
#
# The collector runs nethogs as root, accumulates per-app totals, and
# writes /var/lib/mf935/pc_usage.json (mode 0644). The Flutter app only
# reads that file, so it never needs root itself.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT_SRC="$REPO/tool/pc_usage_collector.py"
UNIT_SRC="$REPO/tool/mf935-netmon.service"
SCRIPT_DST="/usr/local/lib/mf935/pc_usage_collector.py"
UNIT_DST="/etc/systemd/system/mf935-netmon.service"
DATA_DIR="/var/lib/mf935"

if [ "$(id -u)" -ne 0 ]; then
  echo "error: run with sudo (installs a systemd service)" >&2
  exit 1
fi

UNINSTALL=0
PURGE=0
for arg in "$@"; do
  case "$arg" in
    --uninstall) UNINSTALL=1 ;;
    --purge) PURGE=1; UNINSTALL=1 ;;
    *) echo "usage: $0 [--uninstall [--purge]]" >&2; exit 1 ;;
  esac
done

if [ "$UNINSTALL" = 1 ]; then
  systemctl disable --now mf935-netmon 2>/dev/null || true
  rm -f "$UNIT_DST" "$SCRIPT_DST"
  systemctl daemon-reload
  if [ "$PURGE" = 1 ]; then
    rm -rf "$DATA_DIR"
    echo "Removed mf935-netmon and $DATA_DIR."
  else
    echo "Removed mf935-netmon. History kept in $DATA_DIR."
    echo "Add --purge to delete the history too."
  fi
  echo "nethogs is a system package; remove it with 'sudo apt remove nethogs' if nothing else uses it."
  exit 0
fi

command -v nethogs >/dev/null || {
  echo "error: nethogs is not installed. Install it first:" >&2
  echo "  sudo apt install nethogs" >&2
  exit 1
}

install -Dm755 "$SCRIPT_SRC" "$SCRIPT_DST"
install -Dm644 "$UNIT_SRC" "$UNIT_DST"
mkdir -p "$DATA_DIR"
chmod 755 "$DATA_DIR"

systemctl daemon-reload
systemctl enable --now mf935-netmon
sleep 1
systemctl --no-pager --full status mf935-netmon | head -12 || true
echo
echo "Collector installed. The app reads $DATA_DIR/pc_usage.json."
echo "Uninstall with: sudo tool/setup_pc_usage.sh --uninstall"
