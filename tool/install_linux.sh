#!/usr/bin/env bash
# Installs the Linux release build: bundle, icons, and desktop launchers.
#
#   tool/install_linux.sh [--no-build] [--uninstall]
#
# Everything this session did by hand — copy the bundle, scale the icon,
# write index.theme, refresh the icon cache, write both .desktop files,
# trust the Desktop copy — in one repeatable command for any PC.
set -euo pipefail

# ------------------------------------------------------------- configuration
APP_NAME="MF935 Companion"
APP_COMMENT="ZTE MF935 MiFi companion — status, SMS, USSD, data"
BINARY_NAME="zte_mf935_app"             # must match linux/CMakeLists.txt
INSTALL_ID="mf935-companion"            # ~/.local/share/<id>/ + <id>.desktop
DESKTOP_LABEL="MF935-Companion"         # ~/Desktop/<label>.desktop
ICON_SRC="art/icon_512.png"             # square PNG in the repo
CATEGORIES="Network;Utility;"
# Parsed from linux/CMakeLists.txt when available (StartupWMClass).
APP_ID_FALLBACK="com.example.zte_mf935_app"

NO_BUILD=0
UNINSTALL=0
PURGE=0
for arg in "$@"; do
  case "$arg" in
    --no-build) NO_BUILD=1 ;;
    --uninstall) UNINSTALL=1 ;;
    --purge) PURGE=1; UNINSTALL=1 ;;
    *) echo "usage: $0 [--no-build] [--uninstall [--purge]]" >&2; exit 1 ;;
  esac
done

REPO="$(cd "$(dirname "$0")/.." && pwd)"
BUNDLE="$REPO/build/linux/x64/release/bundle"
DEST="$HOME/.local/share/$INSTALL_ID"
APPS_DIR="$HOME/.local/share/applications"
ICONS_DIR="$HOME/.local/share/icons/hicolor"
APP_ID="$(grep -E 'set\(APPLICATION_ID' "$REPO/linux/CMakeLists.txt" 2>/dev/null \
  | sed -E 's/.*"([^"]+)".*/\1/' || true)"
APP_ID="${APP_ID:-$APP_ID_FALLBACK}"

if [ "$UNINSTALL" = 1 ]; then
  rm -rf "$DEST" "$APPS_DIR/$INSTALL_ID.desktop" "$HOME/Desktop/$DESKTOP_LABEL.desktop"
  for s in 16 32 48 64 128 256 512; do
    rm -f "$ICONS_DIR/${s}x${s}/apps/$INSTALL_ID.png"
  done
  gtk-update-icon-cache -f "$ICONS_DIR" >/dev/null 2>&1 || true
  update-desktop-database "$APPS_DIR" >/dev/null 2>&1 || true
  # The PC usage collector is a separate systemd service. Remove it so
  # uninstalling the app does not leave a background process behind.
  if [ -f /etc/systemd/system/mf935-netmon.service ] || \
     [ -f /usr/local/lib/mf935/pc_usage_collector.py ]; then
    echo "Removing the PC usage collector (sudo required)…"
    if [ "$PURGE" = 1 ]; then
      sudo "$REPO/tool/setup_pc_usage.sh" --uninstall --purge || true
    else
      sudo "$REPO/tool/setup_pc_usage.sh" --uninstall || true
    fi
  fi
  echo "Uninstalled $APP_NAME."
  exit 0
fi

if [ "$NO_BUILD" = 0 ]; then
  (cd "$REPO" && flutter build linux --release)
fi
[ -x "$BUNDLE/$BINARY_NAME" ] || {
  echo "error: $BUNDLE/$BINARY_NAME missing — build first" >&2; exit 1;
}

# 1. Bundle ---------------------------------------------------------------
# Unlink the binary first: if the app is currently running, overwriting it
# in place fails with "Text file busy" — unlinking lets the old process
# keep its inode while the new file takes its place.
mkdir -p "$DEST"
rm -f "$DEST/$BINARY_NAME"
cp -a "$BUNDLE/." "$DEST/"

# 2. Icons ----------------------------------------------------------------
need_pil=0
command -v python3 >/dev/null && python3 -c "import PIL" 2>/dev/null || need_pil=1
for s in 16 32 48 64 128 256 512; do
  mkdir -p "$ICONS_DIR/${s}x${s}/apps"
  if [ "$need_pil" = 0 ]; then
    python3 - "$REPO/$ICON_SRC" "$ICONS_DIR/${s}x${s}/apps/$INSTALL_ID.png" "$s" <<'EOF'
import sys
from PIL import Image
src = Image.open(sys.argv[1])
s = int(sys.argv[3])
src.resize((s, s), Image.LANCZOS).save(sys.argv[2])
EOF
  else
    cp "$REPO/$ICON_SRC" "$ICONS_DIR/${s}x${s}/apps/$INSTALL_ID.png"
  fi
done
if [ ! -f "$ICONS_DIR/index.theme" ]; then
  {
    echo '[Icon Theme]'; echo 'Name=Hicolor'; echo 'Comment=Fallback theme'
    printf 'Directories='
    IFS=,; echo "16x16/apps,32x32/apps,48x48/apps,64x64/apps,128x128/apps,256x256/apps,512x512/apps"
    for s in 16 32 48 64 128 256 512; do
      echo; echo "[${s}x${s}/apps]"; echo "Size=$s"
      echo 'Context=Applications'; echo 'Type=Fixed'
    done
  } > "$ICONS_DIR/index.theme"
fi
gtk-update-icon-cache -f "$ICONS_DIR" >/dev/null 2>&1 || true

# 3. Launchers -------------------------------------------------------------
ICON_ABS="$ICONS_DIR/512x512/apps/$INSTALL_ID.png"
DESKTOP_FILE="$APPS_DIR/$INSTALL_ID.desktop"
mkdir -p "$APPS_DIR"
cat > "$DESKTOP_FILE" <<EOF
[Desktop Entry]
Version=1.0
Type=Application
Name=$APP_NAME
Comment=$APP_COMMENT
Exec=$DEST/$BINARY_NAME
Icon=$ICON_ABS
Terminal=false
StartupWMClass=$APP_ID
Categories=$CATEGORIES
EOF
cp "$DESKTOP_FILE" "$HOME/Desktop/$DESKTOP_LABEL.desktop"
chmod +x "$HOME/Desktop/$DESKTOP_LABEL.desktop"
gio set "$HOME/Desktop/$DESKTOP_LABEL.desktop" metadata::trusted true 2>/dev/null || true
update-desktop-database "$APPS_DIR" >/dev/null 2>&1 || true
desktop-file-validate "$DESKTOP_FILE" 2>&1 | grep -v 'more than one main category' || true

echo "Installed $APP_NAME → $DEST"
echo "Launchers: $DESKTOP_FILE and ~/Desktop/$DESKTOP_LABEL.desktop"
echo "If the icon looks stale, press F5 on the Desktop or log out/in once."
