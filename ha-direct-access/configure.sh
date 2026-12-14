#!/bin/bash
# configure.sh — Write your HA connection details into a local, gitignored
# .secrets/connection.md instead of into the shared SKILL.md. SKILL.md keeps
# {{HA_IP}}/{{HA_TOKEN}} placeholders and an absolute path to this file so
# Claude (via Desktop Commander) reads real values from disk at runtime,
# never from the packaged .skill artifact.

set -e

SKILL_DIR="$(cd "$(dirname "$0")" && pwd)"
SKILL_FILE="$SKILL_DIR/SKILL.md"
SECRETS_DIR="$SKILL_DIR/.secrets"
SECRETS_FILE="$SECRETS_DIR/connection.md"
EXAMPLE_FILE="$SKILL_DIR/.secrets.example/connection.md"

if [ ! -f "$SKILL_FILE" ]; then
  echo "Error: SKILL.md not found at $SKILL_FILE"
  exit 1
fi

echo ""
echo "HA Direct Access Skill — Configuration"
echo "======================================="
echo "Writes your HA connection details into $SECRETS_FILE"
echo "(gitignored, local only — never committed, never zipped into the .skill artifact)."
echo ""

read -r -p "HA IP address (e.g. 192.0.2.10): " HA_IP
read -r -p "SSH private key path [~/.ssh/id_ed25519]: " SSH_KEY_PATH
SSH_KEY_PATH="${SSH_KEY_PATH:-$HOME/.ssh/id_ed25519}"
SSH_KEY_PATH="${SSH_KEY_PATH/#\~/$HOME}"
read -r -s -p "SSH password, only if NOT using key-based auth (leave blank otherwise): " SSH_PASSWORD
echo ""
read -r -s -p "Long-lived API token (hidden): " HA_TOKEN
echo ""

echo ""
echo "  HA IP:        $HA_IP"
echo "  SSH key:      $SSH_KEY_PATH"
echo "  SSH Password: ${SSH_PASSWORD:+[set]}${SSH_PASSWORD:-[not set — using key-based auth]}"
echo "  API Token:    [set]"
echo "  Secrets file: $SECRETS_FILE"
echo ""
read -r -p "Confirm? (y/n): " CONFIRM

if [ "$CONFIRM" != "y" ] && [ "$CONFIRM" != "Y" ]; then
  echo "Cancelled."
  exit 0
fi

# Escape characters sed treats specially in a replacement (\, & and the | delimiter)
sed_escape() { printf '%s' "$1" | sed -e 's/[\\&|]/\\&/g'; }

# Owner-only: the file can hold the API token and an SSH password
mkdir -p "$SECRETS_DIR"
chmod 700 "$SECRETS_DIR"
cp "$EXAMPLE_FILE" "$SECRETS_FILE"
chmod 600 "$SECRETS_FILE"

sed -i.bak \
  -e "s|{{HA_IP}}|$(sed_escape "$HA_IP")|g" \
  -e "s|{{HA_TOKEN}}|$(sed_escape "$HA_TOKEN")|g" \
  -e "s|{{SSH_KEY_PATH}}|$(sed_escape "$SSH_KEY_PATH")|g" \
  "$SECRETS_FILE"

if [ -n "$SSH_PASSWORD" ]; then
  printf '| SSH Password | %s |\n' "$SSH_PASSWORD" >> "$SECRETS_FILE"
fi

rm -f "${SECRETS_FILE}.bak"

# Point SKILL.md's fallback instructions at the absolute path of this
# skill's .secrets directory (used by claude.ai + Desktop Commander, which
# has no relative-path context of its own).
sed -i.bak "s|{{SKILL_PATH}}|$(sed_escape "$SKILL_DIR")|g" "$SKILL_FILE"
rm -f "${SKILL_FILE}.bak"

echo ""
echo "Done. Wrote $SECRETS_FILE and set {{SKILL_PATH}} in SKILL.md."
echo ""
echo "IMPORTANT: $SECRETS_DIR is gitignored — verify it's never committed or"
echo "included when you package/share the .skill file."
echo ""
echo "Next: package and install. From the repo root:"
echo ""
echo "  python3 package.py"
echo ""
echo "Then upload ha-direct-access.skill to claude.ai → Settings → Skills."
