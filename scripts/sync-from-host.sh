#!/usr/bin/env bash
# Sync sanitized, non-secret desktop & AI dev-tool configs from the live host into dots/dotfiles/.
# Strictly excludes all tokens, OAuth credentials, API keys, chat histories, and local paths.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_DIR"

mkdir -p \
  dotfiles/niri/dms \
  dotfiles/dms/plugins/QQMusicIsland \
  dotfiles/kitty \
  dotfiles/local-bin \
  dotfiles/applications \
  dotfiles/pi/agent/prompts \
  dotfiles/pi/agent/themes \
  dotfiles/pi/agent/extensions \
  dotfiles/agy

# 1. Niri
[ -f "$HOME/.config/niri/config.kdl" ] && cp -a "$HOME/.config/niri/config.kdl" dotfiles/niri/config.kdl
[ -f "$HOME/.config/niri/dms/binds-custom.kdl" ] && cp -a "$HOME/.config/niri/dms/binds-custom.kdl" dotfiles/niri/dms/binds-custom.kdl

# 2. DMS + Unified Dynamic Island plugin
for f in settings.json plugin_settings.json tokyonight.json; do
  if [ -f "$HOME/.config/dms/$f" ]; then
    sed "s|$HOME|\$HOME|g" "$HOME/.config/dms/$f" > "dotfiles/dms/$f"
  fi
done
rm -rf dotfiles/dms/plugins/QQMusicIsland/*
for f in plugin.json QQMusicIslandWidget.qml lunar.js island-data.mjs; do
  [ -f "$HOME/.config/dms/plugins/QQMusicIsland/$f" ] && cp -a "$HOME/.config/dms/plugins/QQMusicIsland/$f" "dotfiles/dms/plugins/QQMusicIsland/$f"
done

# 3. Kitty
[ -f "$HOME/.config/kitty/kitty.conf" ] && cp -a "$HOME/.config/kitty/kitty.conf" dotfiles/kitty/kitty.conf
[ -f "$HOME/.config/kitty/tokyo-night.conf" ] && cp -a "$HOME/.config/kitty/tokyo-night.conf" dotfiles/kitty/tokyo-night.conf

# 4. Niri AI drawer toggle script & portable .desktop entries
[ -f "$HOME/.local/bin/niri-toggle-app" ] && cp -a "$HOME/.local/bin/niri-toggle-app" dotfiles/local-bin/niri-toggle-app
rm -rf dotfiles/applications/*
for f in "$HOME/.local/share/applications"/ai-*.desktop "$HOME/.local/share/applications"/web-*.desktop; do
  [ -f "$f" ] || continue
  base="$(basename "$f")"
  sed "s|$HOME|\$HOME|g" "$f" > "dotfiles/applications/$base"
done

# 5. Pi Coding Agent (non-secret configs only; auth.json/.env/secrets/sessions/models-store excluded)
for f in AGENTS.md settings.json keybindings.json; do
  [ -f "$HOME/.pi/agent/$f" ] && cp -a "$HOME/.pi/agent/$f" "dotfiles/pi/agent/$f"
done
rm -rf dotfiles/pi/agent/prompts/* dotfiles/pi/agent/themes/* dotfiles/pi/agent/extensions/*
cp -a "$HOME/.pi/agent/prompts/"*.md dotfiles/pi/agent/prompts/ 2>/dev/null || true
cp -a "$HOME/.pi/agent/themes/"*.json dotfiles/pi/agent/themes/ 2>/dev/null || true
cp -a "$HOME/.pi/agent/extensions/"*.ts dotfiles/pi/agent/extensions/ 2>/dev/null || true

# 6. Agy CLI (non-secret configs only; OAuth tokens, DBs, history, logs excluded)
[ -f "$HOME/.gemini/config/AGENTS.md" ] && cp -a "$HOME/.gemini/config/AGENTS.md" dotfiles/agy/AGENTS.md
[ -f "$HOME/.gemini/antigravity-cli/statusline.sh" ] && cp -a "$HOME/.gemini/antigravity-cli/statusline.sh" dotfiles/agy/statusline.sh
if [ -f "$HOME/.gemini/antigravity-cli/settings.json" ]; then
  node -e '
    const fs = require("fs");
    const obj = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    obj.trustedWorkspaces = [];
    fs.writeFileSync(process.argv[2], JSON.stringify(obj, null, 2) + "\n");
  ' "$HOME/.gemini/antigravity-cli/settings.json" dotfiles/agy/settings.json
fi

echo "Sanitized configs synced into $REPO_DIR/dotfiles/"
git status -sb
