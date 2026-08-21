#!/usr/bin/env bash
# Operator demonstration: a Claude Stop auto-arm that is structurally unable to
# claim a foreign live owner consumes the bounded turn-end block budget - three
# blocked stops, then exactly one loud attended fail-open.
set -u
ROOT=$1
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/fm-inert-demo.XXXXXX")
DIR="$SCRATCH/home"
cleanup() { [ -z "${OWNER:-}" ] || kill "$OWNER" 2>/dev/null; rm -rf "$SCRATCH"; }
trap cleanup EXIT

mkdir -p "$DIR/state" "$DIR/bin"
git init -q "$DIR"; git -C "$DIR" -c user.email=t@e.invalid -c user.name=t commit -q --allow-empty -m init
: > "$DIR/AGENTS.md"
: > "$DIR/state/task1.meta"
for f in fm-turnend-guard.sh fm-turnend-guard-grok.sh fm-operational-input.sh \
         fm-supervision-instructions.sh fm-harness.sh fm-primary-scope-lib.sh \
         fm-supervision-lib.sh fm-wake-lib.sh fm-hook-host-lib.sh \
         fm-claude-stop-autoarm.sh fm-session-lock-lib.sh fm-cursor-lib.sh fm-lock.sh; do
  cp "$ROOT/bin/$f" "$DIR/bin/$f"
done
chmod +x "$DIR"/bin/*.sh
mkdir -p "$DIR/docs"; cp -R "$ROOT/docs/supervision-protocols" "$DIR/docs/supervision-protocols"
ln -s /bin/bash "$DIR/fake-claude"

printf '=== a DIFFERENT live Claude session owns this home =============================\n'
"$DIR/fake-claude" -c 'sleep 300; :' >/dev/null 2>&1 &
OWNER=$!
printf '%s\nharness=claude\nsession=other-live-session\n' "$OWNER" > "$DIR/state/.lock"
sed 's/^/  /' "$DIR/state/.lock"

printf '\n=== Stop auto-arm runs and stands down silently (it cannot take that lock) ====\n'
out=$(printf '{"session_id":"sess-demo","stop_hook_active":false}\n' \
  | FM_HOME="$DIR" "$DIR/fake-claude" -c '"$FM_HOME/bin/fm-claude-stop-autoarm.sh"' 2>&1); rc=$?
printf 'exit=%s stdout=%s\n' "$rc" "${out:-<empty>}"
printf 'lock still owned by pid %s: %s\n' "$OWNER" "$(sed -n 1p "$DIR/state/.lock")"

run_guard() {
  printf '{"stop_hook_active":false,"session_id":"sess-demo"}' \
    | CLAUDECODE=1 FM_HOME="$DIR" FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 \
      bash "$DIR/bin/fm-turnend-guard.sh" --claude 2>&1
}

for i in 1 2 3 4; do
  printf '\n=== turn end %s: Stop hook fires ============================================\n' "$i"
  out=$(run_guard); rc=$?
  printf -- '--- guard stdout (what the operator/session sees) ---\n%s\n' "$out"
  printf -- '--- exit=%s (2 = Stop blocked, 0 = Stop allowed) ---\n' "$rc"
  printf 'block budget record: %s\n' "$(tr '\n' ' ' < "$DIR/state/.turnend-claude-blocks" 2>/dev/null || printf '<none>')"
done
printf '\nconfigured default budget: %s\n' "$(grep -m1 -o 'FM_TURNEND_CLAUDE_MAX_BLOCKS:-[0-9]*' "$DIR/bin/fm-turnend-guard.sh" || true)"
