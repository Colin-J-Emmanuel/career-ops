#!/usr/bin/env bash
# One unattended career-ops run: pull data -> scan -> evaluate -> push data.
#
# Run by career-ops.service (systemd). Safe to run by hand:
#   sudo systemctl start career-ops.service    # same as the timer
#   bash deploy/oracle/career-ops-daily.sh     # directly, as the ubuntu user
#
# Exit codes (systemd marks the unit failed on anything but 0):
#   0  scan read at least one board, evaluation step finished, data pushed
#   1  a step failed (see journalctl -u career-ops)
#   2  scan could not read ANY board (network/DNS outage) - nothing evaluated
set -Eeuo pipefail

CODE_DIR="${CODE_DIR:-$HOME/career-ops}"
DATA_DIR="${CAREER_OPS_ROOT:-$HOME/career-data}"
EVAL_LIMIT="${EVAL_LIMIT:-15}"          # max offers evaluated per run (free-tier quota guard)
EVAL_CONCURRENCY="${EVAL_CONCURRENCY:-1}"
# In $HOME, not /tmp: the service has PrivateTmp, so a /tmp lock would not be
# shared between a timer run and a manual run.
LOCK_FILE="$HOME/.cache/career-ops-daily.lock"
mkdir -p "$(dirname "$LOCK_FILE")"

export CAREER_OPS_ROOT="$DATA_DIR"

log() { printf '[%s] %s\n' "$(date -Is)" "$*"; }

notify() {
  # Optional phone push via ntfy.sh (free, no account). Set NTFY_TOPIC in the
  # env file to a long random string; subscribe to it in the ntfy app.
  [[ -n "${NTFY_TOPIC:-}" ]] || return 0
  curl -fsS --max-time 10 -H "Title: career-ops" -d "$1" "https://ntfy.sh/${NTFY_TOPIC}" >/dev/null || true
}

# One run at a time: a slow evaluation must not overlap the next timer tick.
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  log "another run holds $LOCK_FILE - exiting"
  exit 0
fi

sync_data() {
  # Always attempted, even after a failed step, so partial results are kept.
  cd "$DATA_DIR"
  git add -A
  if git diff --cached --quiet; then
    log "data: nothing new to push"
  else
    git -c user.name="career-ops bot" -c user.email="career-ops@localhost" \
      commit -q -m "run $(date +%F): scan + evaluate"
    git push -q origin HEAD
    log "data: pushed"
  fi
}

on_exit() {
  local rc=$?
  sync_data || { log "data push failed"; rc=1; }
  if [[ $rc -ne 0 ]]; then notify "Run failed (exit $rc). ssh in: journalctl -u career-ops -n 100"; fi
  exit "$rc"
}
trap on_exit EXIT

log "data: pull"
git -C "$DATA_DIR" pull -q --rebase --autostash

cd "$CODE_DIR"

log "scan: start (zero LLM tokens)"
set +e
node scan.mjs --quiet
scan_rc=$?
set -e
case "$scan_rc" in
  0) log "scan: ok" ;;
  2) log "scan: every board failed - skipping evaluation"; exit 2 ;;
  *) log "scan: error $scan_rc"; exit 1 ;;
esac

log "evaluate: up to $EVAL_LIMIT pending offers on Gemini free tier"
set +e
node batch-evaluate-gemini.mjs --limit "$EVAL_LIMIT" --concurrency "$EVAL_CONCURRENCY"
eval_rc=$?
set -e

new_reports=$(git -C "$DATA_DIR" status --porcelain -- reports | grep -c '^??' || true)
case "$eval_rc" in
  0)  log "evaluate: done"
      notify "Run ok: ${new_reports} new report(s). Open your career-data repo." ;;
  75) # Gemini's daily free quota ran out. Not a failure: the remaining
      # offers stay pending and the next run continues from them.
      log "evaluate: daily quota reached after ${new_reports} report(s); rest stays pending"
      notify "Quota reached: ${new_reports} new report(s), the rest tomorrow." ;;
  *)  log "evaluate: some offers failed (exit $eval_rc)"; exit 1 ;;
esac
