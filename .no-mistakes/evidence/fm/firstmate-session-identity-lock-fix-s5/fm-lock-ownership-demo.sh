#!/usr/bin/env bash
# Operator demonstration of per-home session-lock ownership across Claude Code
# process reparenting, driving the real bin/fm-lock.sh in real process trees.
set -u
ROOT=$1
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/fm-lock-demo.XXXXXX")
cleanup() { [ -z "${LIVE:-}" ] || kill "$LIVE" 2>/dev/null; rm -rf "$SCRATCH"; }
trap cleanup EXIT

CLAUDE="$SCRATCH/claude"
ln -s /bin/bash "$CLAUDE"
LOCK="$ROOT/bin/fm-lock.sh"

section() { printf '\n========================================================================\n%s\n========================================================================\n' "$1"; }

# Run <cmd-file> inside a REAL process named `claude` - the shape the ancestry
# walk sees for a Claude Code session. FM_SESSION_* mirror what the SessionStart
# bridge (bin/fm-sessionstart-run.sh) exports into ordinary commands: the session
# identity plus the pid of the session process that published it.
in_session() {  # <home> <identity|-> <script>
  local home=$1 identity=$2 script=$3
  if [ "$identity" = - ]; then
    FM_HOME="$home" FM_ROOT_OVERRIDE="$ROOT" FM_LOCK_BIN="$LOCK" "$CLAUDE" "$script"
  else
    FM_HOME="$home" FM_ROOT_OVERRIDE="$ROOT" FM_LOCK_BIN="$LOCK" \
      FM_SESSION_HARNESS=claude FM_SESSION_ID="$identity" \
      "$CLAUDE" -c 'export FM_SESSION_PUBLISHER_PID=$$; . "$1"' bash "$script"
  fi
}

new_home() { local dir="$SCRATCH/$1"; mkdir -p "$dir/state"; printf '%s\n' "$dir"; }
start_live_session() { "$CLAUDE" -c 'sleep 300; :' >/dev/null 2>&1 &  printf '%s\n' "$!"; }

cat > "$SCRATCH/acquire.sh" <<'SH'
printf '(claude session pid %s)\n' "$$"
printf '$ bin/fm-lock.sh status\n'; "$FM_LOCK_BIN" status
printf '$ bin/fm-lock.sh; echo "exit=$?"\n'; "$FM_LOCK_BIN"; printf 'exit=%s\n' "$?"
printf '$ cat state/.lock\n'; sed 's/^/  /' "$FM_HOME/state/.lock"
SH

section "1. Legacy bare-PID lock: unchanged ancestry ownership, record left byte-for-byte alone"
H=$(new_home legacy)
cat > "$SCRATCH/legacy.sh" <<'SH'
printf '%s\n' "$$" > "$FM_HOME/state/.lock"
printf '(legacy bare-pid record written by claude session pid %s)\n' "$$"
printf '$ bin/fm-lock.sh\n'; "$FM_LOCK_BIN"
printf '$ bin/fm-lock.sh status\n'; "$FM_LOCK_BIN" status
printf '$ cat state/.lock\n'; sed 's/^/  /' "$FM_HOME/state/.lock"
SH
in_session "$H" - "$SCRATCH/legacy.sh"

section "2. Fresh acquire publishes the structured record (numeric pid line 1 + harness + session)"
H=$(new_home fresh)
in_session "$H" sess-alpha "$SCRATCH/acquire.sh"

section "3. Reparented session: same identity, different LIVE pid -> ownership kept, pid refreshed"
H=$(new_home reparent)
LIVE=$(start_live_session)
printf '%s\nharness=claude\nsession=sess-alpha\n' "$LIVE" > "$H/state/.lock"
printf 'The recorded session process (claude pid %s) is still ALIVE; Claude has\nreparented the session, so hooks/commands now run under a different claude pid.\n\nBEFORE:\n' "$LIVE"
sed 's/^/  /' "$H/state/.lock"
in_session "$H" sess-alpha "$SCRATCH/acquire.sh"

section "4. A genuinely competing LIVE session (different identity) still refuses"
printf 'Same live recorded owner (claude pid %s), but this session published a\ndifferent identity.\n\n' "$LIVE"
printf '%s\nharness=claude\nsession=sess-alpha\n' "$LIVE" > "$H/state/.lock"
in_session "$H" sess-beta "$SCRATCH/acquire.sh"
printf 'record after refusal (owner untouched):\n'; sed 's/^/  /' "$H/state/.lock"

section "5. Mangled record still naming that live owner is refused, not silently repaired"
printf '%s\nharness=claude\n!! truncated write !!\n' "$LIVE" > "$H/state/.lock"
printf 'MANGLED RECORD naming live claude pid %s:\n' "$LIVE"; sed 's/^/  /' "$H/state/.lock"
in_session "$H" sess-beta "$SCRATCH/acquire.sh"
printf 'record after refusal (untouched):\n'; sed 's/^/  /' "$H/state/.lock"
kill "$LIVE" 2>/dev/null || true; wait "$LIVE" 2>/dev/null || true; LIVE=

section "6. In-process re-identification (/clear, /compact): the one live owner keeps its lock"
H=$(new_home reident)
cat > "$SCRATCH/reident.sh" <<'SH'
printf '(claude session pid %s, identity %s)\n' "$$" "$FM_SESSION_ID"
printf '$ bin/fm-lock.sh\n'; "$FM_LOCK_BIN"
printf 'BEFORE:\n'; sed 's/^/  /' "$FM_HOME/state/.lock"
printf '\n-- /clear re-publishes a NEW session_id for the SAME live process --\n'
export FM_SESSION_ID=sess-alpha-after-clear
printf '$ bin/fm-lock.sh; echo "exit=$?"\n'; "$FM_LOCK_BIN"; printf 'exit=%s\n' "$?"
printf 'AFTER:\n'; sed 's/^/  /' "$FM_HOME/state/.lock"
SH
in_session "$H" sess-alpha "$SCRATCH/reident.sh"

section "7. Dead recorded owner stays reclaimable; a mangled record naming nobody is repaired"
H=$(new_home stale)
DEAD=$("$CLAUDE" -c 'printf "%s\n" "$$"')
printf '%s\nharness=claude\nsession=sess-gone\n' "$DEAD" > "$H/state/.lock"
printf 'BEFORE (recorded pid %s has exited):\n' "$DEAD"; sed 's/^/  /' "$H/state/.lock"
in_session "$H" sess-new "$SCRATCH/acquire.sh"
H=$(new_home stale-mangled)
printf '%s\nharness=claude\n!! truncated write !!\n' "$DEAD" > "$H/state/.lock"
printf '\nMANGLED RECORD naming no live owner (pid %s exited):\n' "$DEAD"; sed 's/^/  /' "$H/state/.lock"
in_session "$H" sess-new "$SCRATCH/acquire.sh"

section "8. Identity inherited from a HOSTING session never owns that host's lock"
H=$(new_home nested)
cat > "$SCRATCH/host.sh" <<'SH'
export FM_SESSION_HARNESS=claude FM_SESSION_ID=sess-host FM_SESSION_PUBLISHER_PID=$$
printf 'host claude session pid %s claims the home:\n' "$$"
printf '$ bin/fm-lock.sh\n'; "$FM_LOCK_BIN"
sed 's/^/  /' "$FM_HOME/state/.lock"
printf '\nnested claude session started INSIDE the host, inheriting its identity:\n'
"$FM_CLAUDE_BIN" "$FM_NESTED_SCRIPT"
printf 'record after (host still owns it):\n'; sed 's/^/  /' "$FM_HOME/state/.lock"
SH
cat > "$SCRATCH/nested.sh" <<'SH'
printf '(nested claude session pid %s; inherited identity %s published by pid %s)\n' \
  "$$" "$FM_SESSION_ID" "$FM_SESSION_PUBLISHER_PID"
printf '$ bin/fm-lock.sh; echo "exit=$?"\n'; "$FM_LOCK_BIN"; printf 'exit=%s\n' "$?"
SH
FM_HOME="$H" FM_ROOT_OVERRIDE="$ROOT" FM_LOCK_BIN="$LOCK" FM_CLAUDE_BIN="$CLAUDE" \
  FM_NESTED_SCRIPT="$SCRATCH/nested.sh" "$CLAUDE" "$SCRATCH/host.sh"
printf '\n'
