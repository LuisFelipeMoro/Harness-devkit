#!/usr/bin/env bash
# checkpoint-m.sh — the mechanical half of a mid-story checkpoint.
#
# A Coder round that only ever hears about the first thing wrong fixes that
# one thing and re-runs blind to the rest — so every check here runs to
# completion and every failure is collected before anything is reported,
# never a bail-out on the first miss. What it checks, composed from sensors
# that already exist rather than re-typed: every Test Case row is actually
# implemented (spec-coverage.sh), the changed-file set is exactly what was
# declared — no silent extra edit, no silent revert, a rename or a deletion
# counted as touching every path it touches — no stray commit sits ahead of
# the base, no `*.devkit-break` marker was left behind by an interrupted
# break-run.sh, a new Go test file is named after its source file, a changed
# page does not block zoom, rendered UI carries reflow, axe and keyboard rows,
# duplication stays under the delivery's own gate
# (git-hooks/dup-gate.sh), the declared agent roster still matches the real
# diff (classify-diff.sh, opt-in via --declared), and an arbitrary gates
# command exits clean (opt-in via --gates).
#
# Usage: checkpoint-m.sh --base <ref> --spec <file.md> --tests <path>...
#            --expect <file>... [--declared cosmetic|light|standard|full]
#            [--allow-commits] [--gates "<cmd>"]
# Exit 0 — every check passed: `M: PASS`.
# Exit 1 — one or more checks failed: one `M: FAIL <check> — <detail>` line
#          per failure, then `M: FAIL (n)`.
# The --gates command runs as the leader of its own process group; a timeout or
# interrupt stops that whole group (TERM, 5 s wall clock, KILL). A process that
# leaves the group (setsid, daemonising) is out of reach of the stop.
# Exit 2 — bad usage, not a git repository, or a sub-sensor itself came back
#          unmeasured (spec-coverage.sh / classify-diff.sh exiting 2) — never
#          folded into an ordinary FAIL, because "could not measure" is not
#          the same claim as "measured and it passed".
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
    echo "usage: checkpoint-m.sh --base <ref> --spec <file.md> --tests <path>..." >&2
    echo "           --expect <file>... [--declared cosmetic|light|standard|full]" >&2
    echo "           [--allow-commits] [--gates \"<cmd>\"]" >&2
    exit 2
}

TMPFILES=()
cleanup_tmp() {
    [ ${#TMPFILES[@]} -gt 0 ] && rm -f "${TMPFILES[@]}"
}
trap cleanup_tmp EXIT
gates_pid=""
# INT/TERM: stop the running gate's whole process group (TERM, 5 s, KILL) before exiting 2,
# so an interrupted checkpoint never orphans its gate.
on_interrupt() {
    [ -n "$gates_pid" ] && stop_group "$gates_pid"
    exit 2
}
trap on_interrupt INT TERM

unmeasured() {
    echo "M: UNMEASURED — $1" >&2
    exit 2
}

# start_group <out> <cmd...> — run <cmd> with stdin closed and stdout+stderr in <out>, as the
# leader of its own process group (the python wrapper calls setpgid(0,0) then execs, so the
# pid it leaves in $grp_pid is also the pgid). Sets grp_pid.
start_group() {
    local of="$1"
    shift
    python3 -c 'import os, sys
os.setpgid(0, 0)
os.execvp(sys.argv[1], sys.argv[1:])' "$@" </dev/null >"$of" 2>&1 &
    grp_pid=$!
}

# stop_group <pgid> — TERM the whole group, poll it until it is gone or 5 s of wall clock have
# passed (date +%s, so a wide tree cannot stretch the bound), then KILL the group unconditionally
# and wait. Stderr is silenced throughout so bash's `Killed` job notice never reaches the output.
stop_group() {
    local pgid="$1" deadline
    {
        kill -TERM -- "-$pgid" 2>/dev/null || kill -TERM "$pgid" 2>/dev/null
        deadline=$(( $(date +%s) + 5 ))
        while kill -0 -- "-$pgid" 2>/dev/null && [ "$(date +%s)" -lt "$deadline" ]; do
            sleep 0.1
        done
        kill -KILL -- "-$pgid" 2>/dev/null
        kill -KILL "$pgid" 2>/dev/null
        wait "$pgid"
    } 2>/dev/null
    return 0
}

# gate_timeout — DEVKIT_GATE_TIMEOUT when it is a positive integer, else 900,
# so a typo in the variable can never turn every gate into an instant timeout.
gate_timeout() {
    local t="${DEVKIT_GATE_TIMEOUT:-900}"
    case "$t" in
        ''|*[!0-9]*) t=900 ;;
    esac
    [ "$t" -gt 0 ] || t=900
    printf '%s' "$t"
}

new_tmp() {  # new_tmp <prefix> — prints the path, registers it for cleanup
    local t
    t=$(mktemp "${TMPDIR:-/tmp}/checkpoint-m.$1.XXXXXX") || unmeasured "could not create a temp file"
    TMPFILES+=("$t")
    printf '%s' "$t"
}

fail_count=0
fail() {  # fail <check> <detail>
    echo "M: FAIL $1 — $2"
    fail_count=$((fail_count + 1))
}

base=""
spec=""
declared=""
gates_cmd=""
allow_commits=0
TESTS=()
EXPECT=()
while [ $# -gt 0 ]; do
    case "$1" in
        --base)
            [ $# -ge 2 ] || usage
            base="$2"
            shift 2
            ;;
        --spec)
            [ $# -ge 2 ] || usage
            spec="$2"
            shift 2
            ;;
        --tests)
            shift
            while [ $# -gt 0 ] && [[ "$1" != --* ]]; do
                TESTS+=("$1")
                shift
            done
            ;;
        --expect)
            shift
            while [ $# -gt 0 ] && [[ "$1" != --* ]]; do
                EXPECT+=("$1")
                shift
            done
            ;;
        --declared)
            [ $# -ge 2 ] || usage
            declared="$2"
            shift 2
            ;;
        --allow-commits)
            allow_commits=1
            shift
            ;;
        --gates)
            [ $# -ge 2 ] || usage
            gates_cmd="$2"
            shift 2
            ;;
        *)
            usage
            ;;
    esac
done

[ -n "$base" ] || usage
[ -n "$spec" ] || usage
[ -f "$spec" ] || { echo "checkpoint-m: usage — no such spec file '$spec'" >&2; exit 2; }
[ ${#TESTS[@]} -gt 0 ] || usage
[ ${#EXPECT[@]} -gt 0 ] || usage

# The gate runs through a python3 launcher; without it the gate cannot be measured at all.
if [ -n "$gates_cmd" ] && ! command -v python3 >/dev/null 2>&1; then
    unmeasured "gates: python3 not found"
fi

if ! git rev-parse --show-toplevel >/dev/null 2>&1; then
    unmeasured "not a git repository"
fi
top="$(git rev-parse --show-toplevel)"
cd "$top" || unmeasured "could not enter repository root $top"

# Same charset/range guard diff-lib.sh applies before ever handing a ref to
# git: a leading dash reads as an option, ".." turns a single ref into a
# range, and a metacharacter reaches a shell somewhere downstream.
if ! [[ "$base" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || [[ "$base" == *".."* ]]; then
    unmeasured "invalid base ref '$base'"
fi
if ! git rev-parse --verify --quiet "$base^{commit}" >/dev/null 2>&1; then
    unmeasured "unknown base ref '$base'"
fi

# ── file-set: git diff <base>...HEAD ∪ git diff HEAD (working tree) ∪ ───────
# ── untracked files, docs/ excluded ─────────────────────────────────────────
touched=()
renamed=()
add_touched() {
    case "$1" in
        docs/*) return 0 ;;
    esac
    touched+=("$1")
}

# A rename/copy status carries two paths (old, new) and both count as
# touched; every other status carries one. Read as an indexed array rather
# than a streaming state machine so a NUL-delimited git diff -z output can be
# walked with a plain index instead of hand-rolled state transitions.
collect_namestatus() {  # collect_namestatus <NUL-delimited name-status file>
    local tmp="$1" t
    local toks=()
    while IFS= read -r -d '' t; do
        toks+=("$t")
    done < "$tmp"
    local i=0 n=${#toks[@]} st
    while [ "$i" -lt "$n" ]; do
        st="${toks[$i]}"
        i=$((i + 1))
        case "$st" in
            R*|C*)
                add_touched "${toks[$i]}"
                add_touched "${toks[$((i + 1))]}"
                case "$st" in
                    R*) renamed+=("${toks[$((i + 1))]}") ;;
                esac
                i=$((i + 2))
                ;;
            *)
                add_touched "${toks[$i]}"
                i=$((i + 1))
                ;;
        esac
    done
}

ns_committed="$(new_tmp ns-committed)"
if ! git diff -z -M --name-status "$base...HEAD" -- >"$ns_committed" 2>/dev/null; then
    unmeasured "git diff $base...HEAD failed"
fi
collect_namestatus "$ns_committed"

ns_worktree="$(new_tmp ns-worktree)"
if ! git diff -z -M --name-status HEAD -- >"$ns_worktree" 2>/dev/null; then
    unmeasured "git diff HEAD (working tree) failed"
fi
collect_namestatus "$ns_worktree"

ns_untracked="$(new_tmp untracked)"
if ! git ls-files --others --exclude-standard -z >"$ns_untracked" 2>/dev/null; then
    unmeasured "git ls-files --others failed"
fi
untracked_f=""
while IFS= read -r -d '' untracked_f; do
    add_touched "$untracked_f"
done < "$ns_untracked"

in_touched() {  # in_touched <path>
    local needle="$1" x
    [ ${#touched[@]} -gt 0 ] || return 1
    for x in "${touched[@]}"; do
        [ "$x" = "$needle" ] && return 0
    done
    return 1
}

in_expect() {  # in_expect <path>
    local needle="$1" x
    [ ${#EXPECT[@]} -gt 0 ] || return 1
    for x in "${EXPECT[@]}"; do
        [ "$x" = "$needle" ] && return 0
    done
    return 1
}

in_seen() {  # in_seen <path> — dedup guard so a file touched by both the
             # committed and working-tree diff is not reported as "extra" twice
    local needle="$1" x
    [ ${#seen[@]} -gt 0 ] || return 1
    for x in "${seen[@]}"; do
        [ "$x" = "$needle" ] && return 0
    done
    return 1
}

for e in "${EXPECT[@]}"; do
    in_touched "$e" || fail "file-set" "missing $e"
done
seen=()
if [ ${#touched[@]} -gt 0 ]; then
    for p in "${touched[@]}"; do
        in_seen "$p" && continue
        seen+=("$p")
        in_expect "$p" || fail "file-set" "extra $p"
    done
fi

# ── spec rows: every Test Case row actually implemented ─────────────────────
sc_out=$(bash "$SCRIPT_DIR/spec-coverage.sh" "$spec" "${TESTS[@]}" 2>&1)
sc_rc=$?
case "$sc_rc" in
    0) : ;;
    1)
        while IFS= read -r line; do
            case "$line" in
                "MISSING ROW: "*) fail "spec-rows" "missing row: ${line#MISSING ROW: }" ;;
            esac
        done <<EOF
$sc_out
EOF
        ;;
    *) unmeasured "spec-coverage: $sc_out" ;;
esac

# ── commits: nothing lands on HEAD beyond --base unless --allow-commits ─────
if [ "$allow_commits" -eq 0 ]; then
    ahead=$(git rev-list --count "$base..HEAD" 2>/dev/null)
    [ -n "$ahead" ] || unmeasured "could not count commits ahead of $base"
    if [ "$ahead" -gt 0 ]; then
        fail "commits" "$ahead commit(s) ahead of $base (pass --allow-commits if that is expected)"
    fi
fi

# ── break-marker: no interrupted break-run.sh left a mutation in place ──────
mk_tmp="$(new_tmp markers)"
find . -name .git -prune -o -name '*.devkit-break' -print0 >"$mk_tmp" 2>/dev/null
marker_f=""
while IFS= read -r -d '' marker_f; do
    fail "break-marker" "leftover marker ${marker_f#./}"
done < "$mk_tmp"

# ── test-file-name: a new Go test file names the source file it tests ───────
# Only paths absent from the base are judged, so a repository's existing names
# never block unrelated work. Pairing is per directory because that is how Go
# groups a package: a same-named source file elsewhere proves nothing.
is_renamed() {  # is_renamed <path>
    local needle="$1" x
    [ ${#renamed[@]} -gt 0 ] || return 1
    for x in "${renamed[@]}"; do
        [ "$x" = "$needle" ] && return 0
    done
    return 1
}

# New-file filter only here; the pairing rule itself lives in go-test-name.sh,
# shared with pre-commit and the Write guard so the three gates cannot drift.
new_go_tests=()
if [ ${#seen[@]} -gt 0 ]; then
    for p in "${seen[@]}"; do
        case "$p" in
            *_test.go) ;;
            *) continue ;;
        esac
        [ -f "$p" ] || continue
        git cat-file -e "$base:$p" 2>/dev/null && continue
        # A moved file keeps the name debt it already had; this diff did not create it.
        is_renamed "$p" && continue
        new_go_tests+=("$p")
    done
fi
if [ ${#new_go_tests[@]} -gt 0 ]; then
    gtn="$SCRIPT_DIR/../../git-hooks/go-test-name.sh"
    [ -f "$gtn" ] || gtn="$HOME/.claude/git-hooks/go-test-name.sh"
    [ -f "$gtn" ] || unmeasured "go-test-name.sh not found beside the devkit git-hooks or in ~/.claude/git-hooks"
    gtn_out=$(bash "$gtn" "${new_go_tests[@]}" 2>&1)
    gtn_rc=$?
    case "$gtn_rc" in
        0) : ;;
        1)
            gtn_lines=0
            while IFS= read -r gtn_line; do
                case "$gtn_line" in
                    "go-test-name: "*)
                        fail "test-file-name" "${gtn_line#go-test-name: }"
                        gtn_lines=$((gtn_lines + 1))
                        ;;
                esac
            done <<EOF
$gtn_out
EOF
            [ "$gtn_lines" -gt 0 ] || fail "test-file-name" "new Go test file not paired with its source (go-test-name.sh exited 1 with no detail)"
            ;;
        *) unmeasured "go-test-name: $gtn_out" ;;
    esac
fi

# ── viewport-zoom: a page this diff touches does not block zoom (WCAG 1.4.4) ─
# Added lines only, so a page's existing markup never blocks unrelated work. The
# scale floor is 2 because 200% is what the criterion requires: maximum-scale=5 passes.
ZOOM_BLOCK='user-scalable *= *(no|0)|maximum-scale *= *[01](\.[0-9]+)?([^0-9.]|$)|userScalable *: *false|maximumScale *: *[01](\.[0-9]+)?([^0-9.]|$)'
check_viewport_zoom() {  # check_viewport_zoom <path>
    local path="$1" added
    case "$path" in
        *.test.*|*.spec.*|*.stories.*) return 0 ;;
        *.html|*.htm|*.js|*.jsx|*.ts|*.tsx|*.vue|*.svelte|*.templ|*.gohtml) ;;
        *) return 0 ;;
    esac
    [ -f "$path" ] || return 0
    if git cat-file -e "$base:$path" 2>/dev/null; then
        added=$(git diff "$base" -- "$path" | grep '^+')
    else
        added=$(cat "$path")
    fi
    printf '%s\n' "$added" | grep -Eiq "$ZOOM_BLOCK" || return 0
    fail "viewport-zoom" "$path — blocks zoom (user-scalable=no, or a maximum scale below 2)"
}

# ── ui-rows: rendered UI names its reflow, axe and keyboard rows ────────────
# jsdom computes no layout, so these are the rows a green component suite cannot
# stand in for. Cosmetic depth carries no Test Case table, so it has nothing to check.
is_rendered_ui() {  # is_rendered_ui <path>
    case "$1" in
        *.test.*|*.spec.*|*.stories.*) return 1 ;;
        *.html|*.htm|*.css|*.scss|*.jsx|*.tsx|*.vue|*.svelte|*.templ|*.gohtml) [ -f "$1" ] ;;
        *) return 1 ;;
    esac
}
ui_file=""
if [ ${#seen[@]} -gt 0 ]; then
    for p in "${seen[@]}"; do
        check_viewport_zoom "$p"
        if [ -z "$ui_file" ] && is_rendered_ui "$p"; then
            ui_file="$p"
        fi
    done
fi
if [ -n "$ui_file" ] && [ "$declared" != "cosmetic" ]; then
    spec_rows=$(awk '/^\| *Test Name *\|/ { t=1; next } t && !/^\|/ { t=0 } t' "$spec")
    for word in 320 axe keyboard; do
        printf '%s\n' "$spec_rows" | grep -iq "$word" \
            || fail "ui-rows" "$ui_file changed, but no Test Case row names '$word' (frontend-hardening-reference.md §9)"
    done
fi

# ── dup: git-hooks/dup-gate.sh, resolved the same way pre-push resolves it ──
# (0 pass, 1 fail, 2 UNENFORCED — already warned by the gate itself — is
# never rendered as a fail here, exactly as pre-push treats it. Any other
# exit — the sub-sensor crashed rather than measured — is unmeasured, never
# folded into a silent pass, same rule the spec-coverage/classify-diff calls
# already apply.)
# DEVKIT_DUP_GATE overrides the resolved path — test-only hook so a fixture
# can stub the sub-sensor's exit code without touching the real dup-gate.sh.
dup_gate="${DEVKIT_DUP_GATE:-}"
if [ -z "$dup_gate" ]; then
    dup_gate="$SCRIPT_DIR/../../git-hooks/dup-gate.sh"
    [ -f "$dup_gate" ] || dup_gate="$HOME/.claude/git-hooks/dup-gate.sh"
fi
if [ -f "$dup_gate" ]; then
    dup_out=$(bash "$dup_gate" 2>&1)
    dup_rc=$?
    case "$dup_rc" in
        0|2) : ;;
        1)
            dup_detail=$(printf '%s\n' "$dup_out" | grep '^FAIL:' | tail -1)
            fail "dup" "${dup_detail:-duplication gate failed}"
            ;;
        *) unmeasured "dup-gate: $dup_out" ;;
    esac
fi

# ── roster: the declared agent roster still matches the real diff (opt-in) ──
if [ -n "$declared" ]; then
    cd_out=$(bash "$SCRIPT_DIR/classify-diff.sh" --diff "$base" --declared "$declared" 2>&1)
    cd_rc=$?
    case "$cd_rc" in
        0) : ;;
        1)
            cd_detail=$(printf '%s\n' "$cd_out" | grep '^ROSTER:' | tail -1)
            fail "roster" "${cd_detail:-roster escalation required}"
            ;;
        *) unmeasured "classify-diff: $cd_out" ;;
    esac
fi

# ── gates: an arbitrary command this checkpoint requires to exit clean ──────
# Skipped once a cheaper check above has failed: M is already FAIL, and the gate chain is the
# slowest part (a full suite), so running it would only be repeated after the fix.
if [ -n "$gates_cmd" ] && [ "$fail_count" -gt 0 ]; then
    echo "M: gates SKIPPED — an earlier check failed; fix it and rerun"
elif [ -n "$gates_cmd" ]; then
    # stdin from /dev/null so a gate that reads it sees EOF, not the caller's
    # open pipe; a watchdog so one that never ends is UNMEASURED, not a wait.
    gates_limit=$(gate_timeout)
    gates_tmp=$(new_tmp gates)
    start_group "$gates_tmp" bash -c "$gates_cmd"
    gates_pid=$grp_pid
    gates_waited=0
    while kill -0 "$gates_pid" 2>/dev/null && [ "$gates_waited" -lt "$gates_limit" ]; do
        sleep 1
        gates_waited=$((gates_waited + 1))
    done
    if kill -0 "$gates_pid" 2>/dev/null; then
        stop_group "$gates_pid"
        rm -f "$gates_tmp"
        unmeasured "gates: TIMEOUT after ${gates_limit}s"
    fi
    # The pid is cleared right after the wait: a late signal must not reach a reaped, possibly
    # reused pid. The group id outlives the leader while any member does, so one KILL stops a
    # descendant left behind (harmless when the group is empty).
    wait "$gates_pid" 2>/dev/null
    gates_rc=$?
    gates_pid=""
    kill -KILL -- "-$grp_pid" 2>/dev/null
    gates_out=$(cat "$gates_tmp")
    rm -f "$gates_tmp"
    if [ "$gates_rc" -ne 0 ]; then
        gates_detail=$(printf '%s\n' "$gates_out" | tail -1)
        fail "gates" "\`$gates_cmd\` exited $gates_rc${gates_detail:+ — $gates_detail}"
    fi
fi

if [ "$fail_count" -gt 0 ]; then
    echo "M: FAIL ($fail_count)"
    exit 1
fi
echo "M: PASS"
exit 0
