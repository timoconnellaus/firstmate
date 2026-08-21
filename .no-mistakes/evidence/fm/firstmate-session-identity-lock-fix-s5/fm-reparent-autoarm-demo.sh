#!/usr/bin/env bash
# Operator demonstration: after Claude reparents the session, the Stop auto-arm
# still owns the home (identity match), arms supervision, and the turn-end guard
# releases the Stop instead of blocking blind.
set -u
ROOT=$1
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/fm-reparent-demo.XXXXXX")
DIR="$SCRATCH/home"
cleanup() { [ -z "${OLD:-}" ] || kill "$OLD" 2>/dev/null; rm -rf "$SCRATCH"; }
trap cleanup EXIT

mkdir -p "$DIR/state" "$DIR/bin"
git init -q "$DIR"; git -C "$DIR" -c user.email=t@e.invalid -c user.name=t commit -q --allow-empty -m init
: > "$DIR/AGENTS.md"; : > "$DIR/state/task1.meta"
for f in fm-turnend-guard.sh fm-turnend-guard-grok.sh fm-operational-input.sh \
         fm-supervision-instructions.sh fm-harness.sh fm-primary-scope-lib.sh \
         fm-supervision-lib.sh fm-wake-lib.sh fm-hook-host-lib.sh \
         fm-claude-stop-autoarm.sh fm-session-lock-lib.sh fm-cursor-lib.sh fm-lock.sh; do
  cp "$ROOT/bin/$f" "$DIR/bin/$f"
done
chmod +x "$DIR"/bin/*.sh
mkdir -p "$DIR/docs"; cp -R "$ROOT/docs/supervision-protocols" "$DIR/docs/supervision-protocols"
cat > "$DIR/bin/fm-watch-arm.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$$" >> "$FM_HOME/state/arm-ran"
printf 'watcher: started pid=%s (beacon fresh)\n' "$$"
printf 'stale: fixture-win actionable\n'
exit 0
SH
chmod +x "$DIR/bin/fm-watch-arm.sh"
ln -s /bin/bash "$DIR/fake-claude"

"$DIR/fake-claude" -c 'sleep 300; :' >/dev/null 2>&1 &
OLD=$!
printf '%s\nharness=claude\nsession=sess-demo\n' "$OLD" > "$DIR/state/.lock"
printf '=== the home lock as published before reparenting (session process pid %s) ===\n' "$OLD"
sed 's/^/  /' "$DIR/state/.lock"

printf '\n=== Claude reparents the session; the Stop hook now runs under a NEW claude pid ===\n'
out=$(printf '{"session_id":"sess-demo","stop_hook_active":false}\n' \
  | FM_HOME="$DIR" "$DIR/fake-claude" -c '
      printf "reparented claude session pid: %s\n" "$$"
      "$FM_HOME/bin/fm-claude-stop-autoarm.sh"
    ' 2>&1); rc=$?
printf -- '--- Stop auto-arm output ---\n%s\n--- exit=%s ---\n' "$out" "$rc"
printf 'lock after auto-arm (pid refreshed onto the live session, identity kept):\n'
sed 's/^/  /' "$DIR/state/.lock"
printf 'watcher armed by pid(s): %s\n' "$(tr '\n' ' ' < "$DIR/state/arm-ran" 2>/dev/null || printf '<none>')"
printf 'auto-arm epoch: %s\n' "$(cat "$DIR/state/.claude-autoarm-epoch" 2>/dev/null || printf '<none>')"

printf '\n=== the turn-end guard then releases the Stop (recovery is under way) ===\n'
out=$(printf '{"stop_hook_active":false,"session_id":"sess-demo"}' \
  | CLAUDECODE=1 FM_HOME="$DIR" FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 \
    bash "$DIR/bin/fm-turnend-guard.sh" --claude 2>&1); rc=$?
printf -- '--- guard stdout ---\n%s\n--- exit=%s (0 = Stop allowed) ---\n' "${out:-<empty>}" "$rc"
