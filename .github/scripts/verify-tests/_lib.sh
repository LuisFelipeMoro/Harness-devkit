# shellcheck shell=bash
# Behaviour tests for scripts/verify/ — the mechanical halves of QA, Reviewer and
# Verdict. Each one replaced a model pass, so each one is now the only thing
# checking what it checks. The cases below pin the direction that matters: a
# sensor must never print PASS for something it did not actually see.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
V="$ROOT/plugins/coding-pipeline/scripts/verify"
W="$(mktemp -d "${TMPDIR:-/tmp}/devkit-verify.XXXXXX")"
pass=0; fail=0

check() {   # check <name> <want-exit> <got-exit> [<output> <needle>]
    local ok=1
    [ "$2" = "$3" ] || ok=0
    if [ $# -ge 5 ]; then case "$4" in *"$5"*) ;; *) ok=0 ;; esac; fi
    if [ "$ok" = 1 ]; then pass=$((pass + 1)); else echo "FAIL: $1 — exit $3 (want $2)${5:+, missing '$5'}"; fail=1; fi
}

mkrepo() {  # mkrepo <dir> — create test repo with main/release/feat branches
    local dir="$1"
    mkdir -p "$dir" && cd "$dir" || exit
    git init -q -b main
    printf 'base\n' > base.txt
    git -c user.email=t@t -c user.name=t add base.txt
    git -c user.email=t@t -c user.name=t commit -q -m "base"
    git checkout -q -b release/x-abc
    git checkout -q -b feat/abc-s1
    cd - >/dev/null || exit
}

write_dup_filler() {  # write_dup_filler <path> — a harmless Go file sized
    # comfortably past dup-gate's own --min-lines/--min-tokens floor, so a
    # checkpoint-m.sh fixture that must clear the duplication check isn't
    # reported as "0 lines" against a repo whose only real content is a
    # one-line test stub.
    cat > "$1" <<'GOEOF'
package main

func dupFillerA(t *testing.T) {
	x := 1
	y := 2
	z := x + y
	_ = z
}

func dupFillerB(t *testing.T) {
	x := 1
	y := 2
	z := x + y
	_ = z
}
GOEOF
}

# run_bounded <limit s> <outfile> <cmd...> — run with stdin closed, KILL it if it outlives the limit
# (sets bounded_rc, 124 on expiry), so a hung watchdog fails its row instead of hanging the suite.
run_bounded() {
    local lim="$1" of="$2" p n=0
    shift 2
    "$@" </dev/null >"$of" 2>&1 &
    p=$!
    while kill -0 "$p" 2>/dev/null && [ "$n" -lt $((lim * 5)) ]; do sleep 0.2; n=$((n + 1)); done
    if kill -0 "$p" 2>/dev/null; then
        pkill -KILL -P "$p" 2>/dev/null
        kill -KILL "$p" 2>/dev/null
        wait "$p" 2>/dev/null
        bounded_rc=124
    else
        wait "$p"
        bounded_rc=$?
    fi
}

