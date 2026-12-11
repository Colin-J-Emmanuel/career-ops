#!/usr/bin/env bash
# One-time setup of career-ops on a fresh Oracle Cloud Ubuntu 24.04 VM.
# Safe to re-run: every step checks before it changes anything.
#
# Usage (on the VM, as the default "ubuntu" user):
#   curl -fsSLO https://raw.githubusercontent.com/<you>/career-ops/main/deploy/oracle/bootstrap.sh
#   bash bootstrap.sh <your-github-user> <private-data-repo-name>
#
# Example:
#   bash bootstrap.sh Colin-J-Emmanuel career-data
set -Eeuo pipefail

GH_USER="${1:?usage: bootstrap.sh <github-user> <private-data-repo>}"
DATA_REPO="${2:?usage: bootstrap.sh <github-user> <private-data-repo>}"
CODE_DIR="$HOME/career-ops"
DATA_DIR="$HOME/career-data"
ENV_DIR="$HOME/.config/career-ops"
ENV_FILE="$ENV_DIR/env"
DEPLOY_KEY="$HOME/.ssh/career_data_deploy"

step() { printf '\n==> %s\n' "$*"; }

[[ "$(id -un)" == "ubuntu" ]] || { echo "Run as the ubuntu user (the systemd unit assumes it)."; exit 1; }

step "System packages + automatic security updates"
sudo apt-get update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq git curl ca-certificates unattended-upgrades
sudo dpkg-reconfigure -f noninteractive unattended-upgrades

step "Swap (only if the VM has < 4 GB RAM, e.g. the AMD micro shape)"
mem_kb=$(awk '/MemTotal/ {print $2}' /proc/meminfo)
if (( mem_kb < 4000000 )) && ! swapon --show | grep -q /swapfile; then
  sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile
  sudo mkswap /swapfile >/dev/null && sudo swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
  echo "added 2 GB swap"
else
  echo "skip"
fi

step "Node.js 22 (career-ops needs ^22.13)"
if ! node --version 2>/dev/null | grep -qE '^v(2[2-9]|[3-9][0-9])\.'; then
  curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash - >/dev/null
  sudo apt-get install -y -qq nodejs
fi
node --version

step "Deploy key for the PRIVATE data repo (write access)"
if [[ ! -f "$DEPLOY_KEY" ]]; then
  mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
  ssh-keygen -t ed25519 -N '' -C "career-ops@oracle" -f "$DEPLOY_KEY" >/dev/null
fi
if ! grep -q 'Host github-career-data' "$HOME/.ssh/config" 2>/dev/null; then
  cat >> "$HOME/.ssh/config" <<EOF
Host github-career-data
  HostName github.com
  User git
  IdentityFile $DEPLOY_KEY
  IdentitiesOnly yes
EOF
  chmod 600 "$HOME/.ssh/config"
fi
ssh-keyscan -t ed25519 github.com 2>/dev/null >> "$HOME/.ssh/known_hosts"
sort -u -o "$HOME/.ssh/known_hosts" "$HOME/.ssh/known_hosts"

if ! git ls-remote "git@github-career-data:$GH_USER/$DATA_REPO.git" >/dev/null 2>&1; then
  echo
  echo "Add this key to https://github.com/$GH_USER/$DATA_REPO/settings/keys"
  echo "(Title: oracle-vm, tick 'Allow write access'), then re-run this script:"
  echo
  cat "$DEPLOY_KEY.pub"
  exit 3
fi

step "Code: your public fork"
if [[ ! -d "$CODE_DIR/.git" ]]; then
  git clone -q "https://github.com/$GH_USER/career-ops.git" "$CODE_DIR"
else
  git -C "$CODE_DIR" pull -q --ff-only
fi
cd "$CODE_DIR"
npm ci --no-audit --no-fund --loglevel=error

step "Chromium for Playwright (fetches job descriptions)"
npx --yes playwright install --with-deps chromium >/dev/null

step "Data: your private repo"
if [[ ! -d "$DATA_DIR/.git" ]]; then
  git clone -q "git@github-career-data:$GH_USER/$DATA_REPO.git" "$DATA_DIR"
fi
for f in cv.md config/profile.yml portals.yml; do
  [[ -f "$DATA_DIR/$f" ]] || { echo "Missing $DATA_DIR/$f - push it to $DATA_REPO first (see deploy/oracle/README.md)."; exit 4; }
done
mkdir -p "$DATA_DIR/data" "$DATA_DIR/reports"

step "Secrets file ($ENV_FILE)"
mkdir -p "$ENV_DIR" && chmod 700 "$ENV_DIR"
if [[ ! -f "$ENV_FILE" ]]; then
  read -r -s -p "Gemini API key (free, aistudio.google.com/apikey): " gemini; echo
  read -r -p "ntfy topic for phone alerts (blank to skip): " ntfy
  umask 077
  cat > "$ENV_FILE" <<EOF
GEMINI_API_KEY=$gemini
NTFY_TOPIC=$ntfy
EVAL_LIMIT=15
EOF
fi
chmod 600 "$ENV_FILE"
# The Gemini evaluator also reads <data root>/.env; point it at the same file
# instead of keeping a second copy of the key.
ln -sfn "$ENV_FILE" "$DATA_DIR/.env"
grep -qx '.env' "$DATA_DIR/.gitignore" 2>/dev/null || echo '.env' >> "$DATA_DIR/.gitignore"

step "Health check"
CAREER_OPS_ROOT="$DATA_DIR" node doctor.mjs || echo "(doctor reported issues - read them above)"

step "systemd timer"
sudo install -m 644 deploy/oracle/career-ops.service /etc/systemd/system/career-ops.service
sudo install -m 644 deploy/oracle/career-ops.timer   /etc/systemd/system/career-ops.timer
sudo systemctl daemon-reload
sudo systemctl enable --now career-ops.timer
systemctl list-timers career-ops.timer --no-pager

cat <<EOF

Done. First run now (takes a few minutes):
  sudo systemctl start career-ops.service && journalctl -u career-ops -f
EOF
