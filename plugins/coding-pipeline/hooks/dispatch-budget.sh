#!/usr/bin/env bash
# PreToolUse(Agent|Task) — count subagent dispatches against a session budget.
#
# STANDARDS.md's Sub-agent Discipline caps writers at three per *turn* (read-only fan-out is wider) and nothing per session,
# so a pipeline can spend sixty dispatches without ever breaking the rule. Each
# dispatch is its own request with its own prompt, which is why subagent-heavy
# sessions read as a separate cost line from long ones.
#
# This counts, warns once at the budget, and never blocks: a pipeline legitimately
# needs many dispatches, and a guard that stops one mid-delivery strands the work.
# DEVKIT_DISPATCH_BUDGET tunes it (default 20). That is derived, not guessed: a plan
# (1 map + 2 reviews = 3) + a 5-row /code run (5) + Final proof (1) + /validate-code (2)
# + one score round (3) + /review-code (1) + one score round (2) = 17, + slack = 20. A larger plan legitimately
# exceeds it, which is why this warns once and never blocks.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./hook-lib.sh
. "$SCRIPT_DIR/hook-lib.sh"

devkit_hook_enabled "pre:agent:dispatch-budget" || exit 0

input=$(cat)

# Both warnings go into one advisory: two JSON objects on stdout are not valid output.
warn=""

# ── prompt-size warning — oversized single prompts stalled dispatches ───────
# Advisory only, per dispatch (no session latch): a prompt is either too big
# this time or it is not. DEVKIT_PROMPT_MAX_CHARS/DEVKIT_PROMPT_MAX_FILES tune
# the thresholds; devkit_field is the one JSON reader every hook shares.
prompt="$(devkit_field "$input" tool_input.prompt)"
if [ -n "$prompt" ]; then
    prompt_max_chars="${DEVKIT_PROMPT_MAX_CHARS:-6000}"
    prompt_max_files="${DEVKIT_PROMPT_MAX_FILES:-8}"
    prompt_chars=${#prompt}
    # File-path-shaped tokens: at least one path separator, ending in a
    # dotted extension. A heuristic, not a parser — good enough to flag "this
    # prompt names a pile of files", not to enumerate them precisely.
    prompt_files=$(printf '%s' "$prompt" \
        | grep -oE '[A-Za-z0-9_.~/-]*/[A-Za-z0-9_.-]+\.[A-Za-z0-9]+' \
        | sort -u | wc -l | tr -d ' ')
    if [ "$prompt_chars" -gt "$prompt_max_chars" ] || [ "$prompt_files" -gt "$prompt_max_files" ]; then
        warn="devkit dispatch-budget: prompt is ${prompt_chars} chars and names ${prompt_files} distinct \
file paths (limits: ${prompt_max_chars} chars / ${prompt_max_files} files) — split the task."
    fi
fi

# A session without a state dir still gets the prompt check; only the count is lost.
state="$(devkit_state_dir "$input")" || state=""
if [ -n "$state" ]; then
    printf 'x' >> "$state/dispatches"
    count=$(wc -c < "$state/dispatches" | tr -d ' ')
    budget="${DEVKIT_DISPATCH_BUDGET:-20}"
    if [ "$count" -gt "$budget" ] && [ ! -f "$state/dispatch-warned" ]; then
        : > "$state/dispatch-warned"
        count_warn="devkit dispatch-budget: $count subagent dispatches this session (budget $budget). \
Each one is a separate request with its own prompt. Before the next: can a mechanical \
check answer it — scripts/verify/*.sh, grep, or the gate output you already have? \
Expected shape: 1 coder per Tasks row, qa + stress per round, 1 for /review-code."
        warn="${warn:+$warn }$count_warn"
    fi
fi

[ -n "$warn" ] && devkit_context PreToolUse "$warn"
exit 0
