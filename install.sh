#!/bin/sh
set -e

if ! command -v jq >/dev/null 2>&1; then
  echo "Error: jq is required but not installed." >&2
  exit 1
fi

if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
  echo "Error: Either curl or wget is required but neither is installed." >&2
  exit 1
fi

download_file() {
  url="$1"
  dest="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$url" -o "$dest"
  else
    wget -qO "$dest" "$url"
  fi
}

find_python3() {
  if command -v python3 >/dev/null 2>&1; then
    if [ "$(python3 -c 'import sys; print(sys.version_info[0])' 2>/dev/null)" = "3" ]; then
      return 0
    fi
  fi
  return 1
}

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALL_DIR="$HOME/.local/share/agy-statusline"
mkdir -p "$INSTALL_DIR"

if [ -f "$SCRIPT_DIR/statusline.py" ] && [ -f "$SCRIPT_DIR/statusline.sh" ] && [ -f "$SCRIPT_DIR/uninstall.sh" ]; then
  cp "$SCRIPT_DIR/statusline.py" "$INSTALL_DIR/statusline.py"
  cp "$SCRIPT_DIR/statusline.sh" "$INSTALL_DIR/statusline.sh"
  cp "$SCRIPT_DIR/uninstall.sh" "$INSTALL_DIR/uninstall.sh"
else
  BASE_URL="https://raw.githubusercontent.com/rogerpousada/agy-cli-statusline/main"
  download_file "${BASE_URL}/statusline.py" "$INSTALL_DIR/statusline.py"
  download_file "${BASE_URL}/statusline.sh" "$INSTALL_DIR/statusline.sh"
  download_file "${BASE_URL}/uninstall.sh" "$INSTALL_DIR/uninstall.sh"
fi
chmod +x "$INSTALL_DIR/statusline.py" "$INSTALL_DIR/statusline.sh" "$INSTALL_DIR/uninstall.sh"

SETTINGS_DIR="$HOME/.gemini/antigravity-cli"
SETTINGS_FILE="$SETTINGS_DIR/settings.json"
SETTINGS_BAK="$SETTINGS_DIR/settings.json.bak"

mkdir -p "$SETTINGS_DIR"

if [ -f "$SETTINGS_FILE" ]; then
  cp "$SETTINGS_FILE" "$SETTINGS_BAK"
else
  echo "{}" > "$SETTINGS_FILE"
fi

if find_python3; then
  STATUSLINE_CMD="$INSTALL_DIR/statusline.py"
else
  STATUSLINE_CMD="$INSTALL_DIR/statusline.sh"
fi
jq --arg cmd "$STATUSLINE_CMD" '. + {altScreenMode: "always", showThinking: true, statusLine: {type: "", command: $cmd, enabled: true}}' "$SETTINGS_FILE" > "${SETTINGS_FILE}.tmp" && mv "${SETTINGS_FILE}.tmp" "$SETTINGS_FILE" && chmod 600 "$SETTINGS_FILE"

echo "Installation successful! ($STATUSLINE_CMD)"
