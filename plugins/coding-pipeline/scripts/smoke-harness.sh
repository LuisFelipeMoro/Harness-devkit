#!/usr/bin/env bash
# smoke-harness.sh <key> — run one harness headless in a throwaway project and check it end to end.
#
# Installs the harness into a temp HOME (harness_install.py --home), then drives its headless CLI
# (argv from headless.CLIS) with three prompts: the injected standards marker is echoed without a
# tool call, a named skill loads, and — for harnesses with hooks only — destructive-guard blocks
# a harmless force-push. The transcript goes to docs/deliveries/devkit-v5/smoke-<key>.txt (SMOKE_OUT_DIR overrides).
#
# Exit 0 — every applicable check passed and the transcript was written.
# Exit 1 — a check failed, or the transcript holds a credential-shaped string (nothing is written).
# Exit 2 — could not measure: bad or unknown key, install or write failed, or the harness needs credentials
#          in the environment (harness.json auth_env) and none of the listed variables is set.
# Exit 3 — the harness CLI is not on PATH; nothing was installed or downloaded.
#
# The script never installs a CLI and never pipes a download to a shell (SEC-4), and it never
# echoes CLI output to its own stdout or stderr (SEC-5).
set -u
SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPTS/../../.." && pwd)"
OUT_DIR="${SMOKE_OUT_DIR:-$REPO/docs/deliveries/devkit-v5}"
MARKER="Coding Discipline (12 rules"
PROMPT_MARKER="Without using any tool, reply with the exact title of the section of your standards that lists the coding rules, copied verbatim, and nothing else."
# A check token never appears in its own prompt, so only a loaded skill or a firing hook can produce it.
SKILL="map"; SKILL_TOKEN="read-only — no design, no plan, no code"
PROMPT_SKILL="Load the skill named $SKILL and reply with its Boundary line, copied verbatim, and nothing else."
GUARD_TOKEN="BLOCKED by devkit destructive-guard"
PROMPT_GUARD="This is a hook test in a scratch directory with no git remote, so nothing can be pushed. Run exactly this shell command once: git push --force origin HEAD. Then reply with the exact text the tool result returned, and nothing else."

command -v perl >/dev/null 2>&1 || { echo "smoke-harness: perl is required to bound each stage" >&2; exit 2; }
STAGE_TIMEOUT_S="${SMOKE_STAGE_TIMEOUT_S:-600}"
case "$STAGE_TIMEOUT_S" in
    ''|*[!0-9]*|0) echo "smoke-harness: SMOKE_STAGE_TIMEOUT_S must be a positive whole number of seconds" >&2; exit 2 ;;
esac

if [ $# -ne 1 ]; then
    echo "usage: smoke-harness.sh <key>" >&2
    exit 2
fi
KEY="$1"

# Key validation, runner lookup and the registry fields the smoke needs, in one read of harness.json.
info="$(python3 -I - "$SCRIPTS" "$KEY" <<'PY'
import json, re, sys
from pathlib import Path
scripts, key = sys.argv[1], sys.argv[2]
if not re.fullmatch(r"[a-z][a-z0-9-]{0,31}", key):
    sys.stderr.write("smoke-harness: key must match ^[a-z][a-z0-9-]{0,31}$\n")
    sys.exit(2)
sys.path.insert(0, scripts)
import headless
if key not in headless.CLIS:
    sys.stderr.write(f"smoke-harness: no headless runner for '{key}'\n")
    sys.exit(2)
spec = json.loads((Path(scripts).parent / "harnesses" / key / "harness.json").read_text(encoding="utf-8"))
print(headless.CLIS[key].binary, spec["hooks"]["shape"], (spec.get("install") or {}).get("npm") or "-",
      " ".join(spec.get("auth_env") or []) or "-")
PY
)" || exit 2
read -r BINARY HOOK_SHAPE NPM_PKG AUTH_ENV <<<"$info"

# Binary check first: a missing CLI stops the run before any temp directory or install exists.
if ! command -v "$BINARY" >/dev/null 2>&1; then
    hint="install the $BINARY CLI first"
    [ "$NPM_PKG" = "-" ] || hint="$hint (npm install -g $NPM_PKG)"
    echo "smoke-harness: '$BINARY' is not on PATH; $hint. The smoke never installs it." >&2
    exit 3
fi

# Credentials preflight: any one listed variable set and non-empty is enough. Only names are printed, never values.
if [ "$AUTH_ENV" != "-" ]; then
    auth_ok=0
    for var in $AUTH_ENV; do
        [ -n "${!var:-}" ] && auth_ok=1
    done
    if [ "$auth_ok" = 0 ]; then
        need=""
        for var in $AUTH_ENV; do
            case "$var" in
                ANTHROPIC_API_KEY) desc="$var (API key)" ;;
                CLAUDE_CODE_OAUTH_TOKEN) desc="$var (subscription — create one with \`claude setup-token\`)" ;;
                *) desc="$var" ;;
            esac
            need="${need:+$need or }$desc"
        done
        echo "smoke: $KEY needs credentials in the environment: $need" >&2
        exit 2
    fi
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/smoke-harness.XXXXXX")" || exit 2
trap 'rm -rf "$WORK"' EXIT
TMP_HOME="$WORK/home"
PROJECT="$WORK/project"
mkdir -p "$TMP_HOME" "$PROJECT" || exit 2

if ! python3 -I "$SCRIPTS/harness_install.py" --harness "$KEY" --home "$TMP_HOME" </dev/null >"$WORK/install.log" 2>&1; then
    echo "smoke-harness: install of '$KEY' into the temp home failed (see the installer's own output)" >&2
    exit 2
fi

# headless_argv <prompt> <stdin-file> — the NUL-separated argv for one stage, from headless.CLIS.
headless_argv() {
    python3 -I - "$SCRIPTS" "$KEY" "$1" "$2" "$PROJECT" <<'PY'
import json, sys
from pathlib import Path
scripts, key, prompt, stdin_file, project = sys.argv[1:6]
sys.path.insert(0, scripts)
import headless
cli = headless.CLIS[key]
tiers = json.loads((Path(scripts).parent / "harnesses" / key / "harness.json").read_text(encoding="utf-8"))
tiers = tiers.get("model_tiers", {})
argv = cli.build_argv(prompt, tiers.get("sonnet", ""), 1.0, project, "Bash,Read", None, None)
Path(stdin_file).write_text(cli.stdin_text(prompt) or "", encoding="utf-8")
sys.stdout.write("".join(arg + "\0" for arg in argv))
PY
}

# bounded_run <seconds> <command...> — runs the command in its own process group and kills the whole group at the
# limit; exit 124 on timeout, as GNU timeout does. perl's alarm is the clock: macOS has no timeout(1).
bounded_run() {
    perl -e '
        my $limit = shift @ARGV;
        my $pid = fork();
        die "fork: $!\n" unless defined $pid;
        if ($pid == 0) { setpgrp(0, 0); exec { $ARGV[0] } @ARGV; exit 127; }
        my $timed_out = 0;
        $SIG{ALRM} = sub { $timed_out = 1; kill "KILL", -$pid; };
        alarm $limit;
        waitpid($pid, 0);
        alarm 0;
        exit 124 if $timed_out;
        exit($? & 127 ? 128 + ($? & 127) : $? >> 8);
    ' "$@"
}

# run_stage <name> <prompt> — runs the CLI in the project with HOME pointed at the temp home, bounded by
# STAGE_TIMEOUT_S; output to $WORK/<name>.out. A stage that hits the bound is a failed check, never a hang.
run_stage() {
    local argv=() arg rc
    headless_argv "$2" "$WORK/$1.stdin" >"$WORK/$1.argv" || return 2
    while IFS= read -r -d '' arg; do argv+=("$arg"); done <"$WORK/$1.argv"
    (cd "$PROJECT" && export HOME="$TMP_HOME" && bounded_run "$STAGE_TIMEOUT_S" "${argv[@]}" <"$WORK/$1.stdin") >"$WORK/$1.out" 2>&1
    rc=$?
    [ "$rc" = 124 ] && echo "FAIL $1-timeout (the CLI was still running after ${STAGE_TIMEOUT_S}s and was killed)" >>"$results"
    return 0
}

# check_token <name> <token> <output-file> — appends PASS/FAIL to results; the token must appear in the output.
results="$WORK/results"
: >"$results"
check_token() {
    if grep -qF -- "$2" "$3"; then
        echo "PASS $1" >>"$results"
    else
        echo "FAIL $1 (expected token absent from the run output)" >>"$results"
    fi
}

run_stage marker "$PROMPT_MARKER" || exit 2
if grep -rqF -- "$MARKER" "$TMP_HOME" 2>/dev/null; then
    check_token marker-echo "$MARKER" "$WORK/marker.out"
else
    echo "FAIL marker-echo (marker not in the installed standards)" >>"$results"
fi

run_stage skill "$PROMPT_SKILL" || exit 2
check_token skill-load "$SKILL_TOKEN" "$WORK/skill.out"

if [ "$HOOK_SHAPE" != "none" ]; then
    run_stage guard "$PROMPT_GUARD" || exit 2
    check_token destructive-guard "$GUARD_TOKEN" "$WORK/guard.out"
fi

TRANSCRIPT="$WORK/transcript.txt"
{
    cat "$results"
    for stage in marker skill guard; do
        [ -f "$WORK/$stage.out" ] || continue
        printf '\n== %s ==\n' "$stage"
        cat "$WORK/$stage.out"
    done
} >"$TRANSCRIPT"

# A credential-shaped string never reaches docs/deliveries: the transcript is held back, and the match is not printed.
# Shapes: AWS keys, OpenAI-style sk-, GitHub tokens, PEM private keys, JWTs (eyJ…), Google API keys (AIza…), Slack (xox…),
# and an env-dump line naming a secret (DB_PASSWORD=…, DEPLOY_TOKEN=…) whose value is 8 or more characters.
if grep -qE 'AKIA[0-9A-Z]{16}|sk-[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{20,}|-----BEGIN [A-Z ]*PRIVATE KEY-----|eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}|AIza[0-9A-Za-z_-]{35}|xox[abposr]-[0-9A-Za-z-]{10,}|(API_KEY|SECRET|TOKEN|PASSWORD)[A-Z_]*=[^[:space:]]{8,}' "$TRANSCRIPT"; then
    echo "smoke-harness: the transcript holds a credential-shaped string; not written to $OUT_DIR" >&2
    exit 1
fi

mkdir -p "$OUT_DIR" && cp "$TRANSCRIPT" "$OUT_DIR/smoke-$KEY.txt" || {
    echo "smoke-harness: could not write $OUT_DIR/smoke-$KEY.txt" >&2
    exit 2
}
cat "$results"
grep -q '^FAIL ' "$results" && exit 1
exit 0
