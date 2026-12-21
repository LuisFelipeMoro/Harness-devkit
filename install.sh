#!/usr/bin/env bash
# harness-devkit — machine bootstrap.
#
# One entry point that takes a bare machine to a configured setup for each coding
# harness you select (Claude Code, OpenCode, Codex, DeepSeek, generic): detect the
# OS, install what is missing, install the devkit into each harness's home through
# the harness install core, and for Claude wire the hooks into settings.json so the
# guards are actually live rather than merely present.
#
# Re-running is the normal case. The install core compares each harness's recorded
# commit with the source commit and writes nothing for a harness that is up to date.
#
#   bash install.sh                          # install into the harnesses found on PATH
#   bash install.sh --harness claude,codex   # install exactly these harnesses
#   bash install.sh --all                    # install every registered harness
#   bash install.sh --uninstall codex        # remove what a harness's install owns
#   bash install.sh --check                  # report only; never writes
#   bash install.sh --yes                    # no prompts (CI, provisioning)
#   bash install.sh --no-deps                # skip package installation
#   bash install.sh --no-claude-mem          # skip the claude-mem memory layer
#   bash install.sh --force                  # replace user-modified files
#   bash install.sh --dsh-profile NAME       # DeepSeek profile to configure
#   bash install.sh --home DIR               # target home (default: $HOME)
#   bash install.sh --dry-run                # print what would happen
#   bash install.sh --verbose                # print every note and each shared file kept
#
# Deliberately does NOT pipe a downloaded script into a shell — the devkit's own
# destructive-guard blocks that shape, and an installer that breaks its own rule
# is not worth shipping. Anything downloaded is written to disk, its path shown,
# and executed only after confirmation.
set -euo pipefail

DEVKIT_REPO="${DEVKIT_REPO:-https://github.com/LuisFelipeMoro/Harness-devkit.git}"
DEVKIT_HOME="${DEVKIT_HOME:-$HOME/.local/share/harness-devkit}"
TARGET_HOME="${TARGET_HOME:-$HOME}"
PLUGIN_NAME="coding-pipeline"

ASSUME_YES=0
CHECK_ONLY=0
SKIP_DEPS=0
DRY_RUN=0
VERBOSE=0
SKIP_CLAUDE_MEM=0
FORCE=0
ALL_HARNESSES=0
HARNESS_KEYS=""       # comma list from --harness (repeats append)
UNINSTALL_KEYS=""     # comma list from --uninstall (repeats append)
DSH_PROFILE=""
HOME_GIVEN=0          # 1 when --home was passed; otherwise the core follows $XDG_STATE_HOME

# ── argument validation (no I/O: every check here runs before any write) ─────
usage_fail() { printf '%s\n' "$*" >&2; exit 2; }

KEY_LIST_RE='^[a-z][a-z0-9-]{0,31}(,[a-z][a-z0-9-]{0,31})*$'
key_list_ok() { printf '%s' "$1" | grep -Eq "$KEY_LIST_RE"; }

set_home() {
    [ -n "$1" ] || usage_fail "--home needs a directory"
    case "/$1/" in */../*) usage_fail "--home '$1' must not contain a '..' segment" ;; esac
    TARGET_HOME="$1"
    HOME_GIVEN=1
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --yes|-y)    ASSUME_YES=1 ;;
        --check)     CHECK_ONLY=1 ;;
        --no-deps)   SKIP_DEPS=1 ;;
        --no-claude-mem) SKIP_CLAUDE_MEM=1 ;;
        --dry-run)   DRY_RUN=1 ;;
        --verbose)   VERBOSE=1 ;;
        --force)     FORCE=1 ;;
        --all)       ALL_HARNESSES=1 ;;
        --harness)   [ "$#" -ge 2 ] || usage_fail "--harness needs a key list, e.g. --harness claude,codex"
                     shift; key_list_ok "$1" || usage_fail "--harness: '$1' is not a key list (lowercase keys, comma-separated)"
                     HARNESS_KEYS="${HARNESS_KEYS:+$HARNESS_KEYS,}$1" ;;
        --uninstall) [ "$#" -ge 2 ] || usage_fail "--uninstall needs a key list, e.g. --uninstall codex"
                     shift; key_list_ok "$1" || usage_fail "--uninstall: '$1' is not a key list (lowercase keys, comma-separated)"
                     UNINSTALL_KEYS="${UNINSTALL_KEYS:+$UNINSTALL_KEYS,}$1" ;;
        --dsh-profile) [ "$#" -ge 2 ] || usage_fail "--dsh-profile needs a profile name"
                     shift
                     printf '%s' "$1" | grep -Eq '^[A-Za-z0-9_-]{1,64}$' \
                         || usage_fail "--dsh-profile: '$1' must match [A-Za-z0-9_-]{1,64}"
                     DSH_PROFILE="$1" ;;
        --home)      [ "$#" -ge 2 ] || usage_fail "--home needs a directory"
                     shift; set_home "$1" ;;
        --home=*)    set_home "${1#--home=}" ;;
        --help|-h)   sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
        *)           usage_fail "unknown argument: $1 (try --help)" ;;
    esac
    shift
done

if [ "$ALL_HARNESSES" = 1 ] && [ -n "$HARNESS_KEYS" ]; then
    usage_fail "--harness and --all conflict: use one of them"
fi
if [ -n "$UNINSTALL_KEYS" ] && { [ "$ALL_HARNESSES" = 1 ] || [ -n "$HARNESS_KEYS" ]; }; then
    usage_fail "--uninstall names its own keys: use it without --harness or --all"
fi

CLAUDE_DIR="$TARGET_HOME/.claude"

# ── output ───────────────────────────────────────────────────────────────────
say()  { printf '%s\n' "$*"; }
step() { printf '\n\033[1m%s\033[0m\n' "$*"; }
ok()   { printf '  ✓ %s\n' "$*"; }
warn() { printf '  ! %s\n' "$*"; }
die()  { printf '\n✗ %s\n' "$*" >&2; exit 1; }

confirm() {
    [ "$ASSUME_YES" = "1" ] && return 0
    [ -t 0 ] || return 1          # non-interactive and not --yes: decline
    printf '  %s [y/N] ' "$1"
    read -r reply
    case "$reply" in [yY]*) return 0 ;; *) return 1 ;; esac
}

# ── platform ─────────────────────────────────────────────────────────────────
detect_os() {
    case "$(uname -s)" in
        Darwin) echo macos ;;
        Linux)  if grep -qi microsoft /proc/version 2>/dev/null; then echo wsl; else echo linux; fi ;;
        *)      echo unsupported ;;
    esac
}

detect_arch() {
    case "$(uname -m)" in
        arm64|aarch64) echo arm64 ;;
        x86_64|amd64)  echo x86_64 ;;
        *)             uname -m ;;
    esac
}

detect_distro() {
    [ -r /etc/os-release ] || { echo unknown; return; }
    # shellcheck disable=SC1091
    . /etc/os-release
    echo "${ID:-unknown}"
}

# Ordered so a machine with several managers picks the one that owns user-space
# packages: Homebrew on macOS, the system manager on Linux.
detect_pkg_manager() {
    if [ "$(detect_os)" = "macos" ]; then
        command -v brew >/dev/null 2>&1 && { echo brew; return; }
        echo none; return
    fi
    for pm in apt-get dnf yum pacman zypper apk brew; do
        command -v "$pm" >/dev/null 2>&1 && { echo "$pm"; return; }
    done
    echo none
}

pkg_install() {   # pkg_install <package>...
    local pm="$1"; shift
    [ "$#" -gt 0 ] || return 0
    if [ "$DRY_RUN" = "1" ]; then
        say "  would install with $pm: $*"
        return 0
    fi
    case "$pm" in
        brew)    brew install "$@" ;;
        apt-get) sudo apt-get update -qq && sudo apt-get install -y "$@" ;;
        dnf)     sudo dnf install -y "$@" ;;
        yum)     sudo yum install -y "$@" ;;
        pacman)  sudo pacman -S --noconfirm "$@" ;;
        zypper)  sudo zypper install -y "$@" ;;
        apk)     sudo apk add "$@" ;;
        *)       return 1 ;;
    esac
}

# Package names differ per manager; only the ones that actually differ are mapped.
pkg_name() {      # pkg_name <manager> <tool>
    case "$2:$1" in
        python3:pacman) echo python ;;
        python3:apk)    echo python3 ;;
        *)              echo "$2" ;;
    esac
}

# ── dependencies ─────────────────────────────────────────────────────────────
REQUIRED_TOOLS="git python3 curl"
RECOMMENDED_TOOLS="gh shellcheck rg"

tool_pkg() {      # some binaries are not named like their package
    case "$1" in
        rg) echo ripgrep ;;
        *)  echo "$1" ;;
    esac
}

missing_tools() {
    local out=""
    for t in $1; do
        command -v "$t" >/dev/null 2>&1 || out="$out $t"
    done
    printf '%s' "${out# }"
}

install_deps() {
    local pm missing_req missing_rec pkgs
    pm="$(detect_pkg_manager)"
    missing_req="$(missing_tools "$REQUIRED_TOOLS")"
    missing_rec="$(missing_tools "$RECOMMENDED_TOOLS")"

    if [ -z "$missing_req" ] && [ -z "$missing_rec" ]; then
        ok "all dependencies present"
        return 0
    fi

    if [ "$pm" = "none" ]; then
        [ -n "$missing_req" ] && die "missing required tools:$missing_req — no supported package manager found. Install them, then re-run."
        warn "no package manager found; optional tools not installed:$missing_rec"
        return 0
    fi

    pkgs=""
    for t in $missing_req $missing_rec; do
        pkgs="$pkgs $(pkg_name "$pm" "$(tool_pkg "$t")")"
    done
    # shellcheck disable=SC2086
    set -- $pkgs

    say "  missing:${missing_req:+ required:$missing_req}${missing_rec:+ optional:$missing_rec}"
    if confirm "install with $pm?"; then
        # shellcheck disable=SC2086
        pkg_install "$pm" "$@" || warn "package install reported an error; continuing"
    else
        [ -n "$missing_req" ] && die "required tools missing and install declined:$missing_req"
        warn "skipped optional tools:$missing_rec"
    fi
}

# Tools the git-hook gates shell out to. Not in RECOMMENDED_TOOLS because those go
# through the system package manager and these ship via npm. Every one of them is
# optional by design: the hooks WARN and mark the gate UNENFORCED when a tool is
# absent, because a hook that dies on a fresh machine gets uninstalled, and that
# costs every gate rather than one.
GATE_TOOLS_NPM="jscpd"

install_gate_tools() {
    local missing t
    missing="$(missing_tools "$GATE_TOOLS_NPM")"
    [ -z "$missing" ] && { ok "gate tools present ($GATE_TOOLS_NPM)"; return 0; }

    if ! command -v npm >/dev/null 2>&1; then
        warn "npm not found — duplication gate stays UNENFORCED (needs:$missing)"
        return 0
    fi
    if [ "$DRY_RUN" = "1" ]; then say "  would run: npm install -g $missing"; return 0; fi
    say "  the duplication gate (≤3%) needs:$missing"
    if confirm "install with npm?"; then
        for t in $missing; do
            npm install -g "$t" || warn "npm install $t failed — that gate stays UNENFORCED"
        done
    else
        warn "skipped:$missing — duplication gate stays UNENFORCED"
    fi
}

install_claude_code() {
    if command -v claude >/dev/null 2>&1; then
        ok "claude $(claude --version 2>/dev/null | head -1)"
        return 0
    fi
    warn "Claude Code CLI not found"
    if [ "$DRY_RUN" = "1" ]; then say "  would install Claude Code"; return 0; fi
    if command -v npm >/dev/null 2>&1; then
        if confirm "install Claude Code via npm?"; then
            npm install -g @anthropic-ai/claude-code || warn "npm install failed"
            return 0
        fi
    fi
    local installer="${TMPDIR:-/tmp}/claude-install.sh"
    if confirm "download the official installer to $installer for review?"; then
        curl -fsSL https://claude.ai/install.sh -o "$installer" || { warn "download failed"; return 0; }
        say "  downloaded. Review it, then run: bash $installer"
        if confirm "run it now?"; then bash "$installer" || warn "installer failed"; fi
    else
        warn "skipped — install Claude Code yourself, then re-run this script"
    fi
}

# claude-mem (github.com/thedotmack/claude-mem) persists context across sessions —
# the same Memory leg PROGRESS.md serves, but automatic and conversation-level.
# Optional and third-party, so it is opt-out and never fatal.
#
# Preflight is split from the install so the test suite can exercise the gating
# without a network call or a real install. Its upstream docs are explicit that a
# global npm install does not register the hooks; `npx claude-mem install` does.
claude_mem_preflight() {
    # Defaulted rather than bare: the test suite sources this file, and a shell
    # that scopes prefix assignments to the source command would leave it unset.
    if [ "${SKIP_CLAUDE_MEM:-0}" = "1" ]; then
        echo "skipped by --no-claude-mem"; return 1
    fi
    if ! command -v node >/dev/null 2>&1; then
        echo "needs Node.js (>= 20) — not found"; return 1
    fi
    local major
    major="$(node -v 2>/dev/null | sed 's/^v//' | cut -d. -f1)"
    case "$major" in
        ''|*[!0-9]*) echo "could not read the Node.js version"; return 1 ;;
    esac
    if [ "$major" -lt 20 ]; then
        echo "needs Node.js >= 20, found v$major"; return 1
    fi
    command -v npx >/dev/null 2>&1 || { echo "needs npx"; return 1; }
    return 0
}

install_claude_mem() {
    local reason
    if ! reason="$(claude_mem_preflight)"; then
        warn "claude-mem: $reason"
        return 0
    fi
    if [ -d "$HOME/.claude-mem" ]; then
        ok "claude-mem already installed"
        return 0
    fi
    if [ "$DRY_RUN" = "1" ]; then say "  would run: npx --yes claude-mem install"; return 0; fi
    if confirm "install claude-mem (persists context across sessions)?"; then
        npx --yes claude-mem install || warn "claude-mem install failed — continuing without it"
    else
        warn "claude-mem skipped"
    fi
}

# ── source tree ──────────────────────────────────────────────────────────────
# Running from inside a clone uses that clone; otherwise the repo is fetched to
# DEVKIT_HOME. Either way SOURCE_DIR ends up pointing at a checkout.
resolve_source() {
    local script_dir
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [ -f "$script_dir/.claude-plugin/marketplace.json" ]; then
        SOURCE_DIR="$script_dir"
        SOURCE_KIND="local checkout"
        return 0
    fi
    SOURCE_DIR="$DEVKIT_HOME"
    SOURCE_KIND="managed clone"
    if [ -d "$DEVKIT_HOME/.git" ]; then
        [ "$DRY_RUN" = "1" ] && { say "  would fetch updates in $DEVKIT_HOME"; return 0; }
        git -C "$DEVKIT_HOME" fetch --quiet origin || warn "fetch failed; using the checkout as-is"
    else
        [ "$DRY_RUN" = "1" ] && { say "  would clone $DEVKIT_REPO into $DEVKIT_HOME"; return 0; }
        mkdir -p "$(dirname "$DEVKIT_HOME")"
        git clone --quiet "$DEVKIT_REPO" "$DEVKIT_HOME" || die "clone failed: $DEVKIT_REPO"
    fi
}

# Reports whether the checkout is behind its remote. Never rewrites history and
# never touches a dirty or diverged tree — that is the operator's call.
sync_source() {
    git -C "$SOURCE_DIR" rev-parse --git-dir >/dev/null 2>&1 || { warn "source is not a git checkout; using files as-is"; return 0; }
    local branch upstream behind ahead dirty
    branch="$(git -C "$SOURCE_DIR" rev-parse --abbrev-ref HEAD)"
    upstream="$(git -C "$SOURCE_DIR" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null || true)"
    [ -n "$upstream" ] || { ok "on $branch (no upstream to compare)"; return 0; }
    dirty="$(git -C "$SOURCE_DIR" status --porcelain | wc -l | tr -d ' ')"
    behind="$(git -C "$SOURCE_DIR" rev-list --count "HEAD..$upstream" 2>/dev/null || echo 0)"
    ahead="$(git -C "$SOURCE_DIR" rev-list --count "$upstream..HEAD" 2>/dev/null || echo 0)"

    if [ "$behind" = "0" ]; then
        ok "source up to date with $upstream"
        return 0
    fi
    if [ "$dirty" != "0" ] || [ "$ahead" != "0" ]; then
        warn "source is $behind commit(s) behind $upstream but has local work (dirty=$dirty ahead=$ahead) — not touching it"
        return 0
    fi
    if [ "$SOURCE_KIND" = "managed clone" ] || confirm "fast-forward $branch to $upstream ($behind behind)?"; then
        [ "$DRY_RUN" = "1" ] && { say "  would fast-forward $branch"; return 0; }
        git -C "$SOURCE_DIR" merge --ff-only "$upstream" --quiet && ok "fast-forwarded $branch to $upstream"
    else
        warn "left $branch $behind commit(s) behind"
    fi
}

# Staging the hook scripts and wiring settings.json are separate steps, and
# install-global.sh owns the wiring. This proves it happened: a machine with every
# guard on disk and none referenced by settings.json is the silent failure here.
verify_wiring() {   # verify_wiring <plugin-dir> <home>
    python3 - "$1" "$2" <<'PYCHECK'
import json, os, re, sys
plugin, home = sys.argv[1], sys.argv[2]
hooks_dir = os.path.join(plugin, "hooks")
shipped = {f for f in os.listdir(hooks_dir)
           if f.endswith(".sh") and f != "hook-lib.sh"}
# A guard wired only by an agent's frontmatter `hooks:` block
# must not be in settings.json, or it would fire in every session. Those are exempt by name.
agent_wired = set()
agents_dir = os.path.join(plugin, "agents")
for fn in (os.listdir(agents_dir) if os.path.isdir(agents_dir) else []):
    if not fn.endswith(".md"):
        continue
    with open(os.path.join(agents_dir, fn), encoding="utf-8") as fh:
        lines = fh.read().splitlines()
    if not lines or lines[0].strip() != "---":
        continue
    front = lines[1:lines.index("---", 1)] if "---" in lines[1:] else []
    in_hooks = False
    for line in front:
        if re.match(r"^\s*#", line):
            continue
        if re.match(r"^hooks:\s*$", line):
            in_hooks = True
            continue
        if in_hooks and line and not line[0].isspace():
            in_hooks = False
        if in_hooks:
            agent_wired.update(re.findall(r"hooks/([A-Za-z0-9_.-]+\.sh)", line))
settings_path = os.path.join(home, ".claude", "settings.json")
try:
    with open(settings_path, encoding="utf-8") as fh:
        settings = json.load(fh)
except (OSError, json.JSONDecodeError) as exc:
    print("  ! cannot read %s: %s" % (settings_path, exc))
    sys.exit(1)
wired = json.dumps(settings.get("hooks", {}))
missing = sorted(n for n in shipped if n not in wired and n not in agent_wired)
if missing:
    print("  ! not referenced by settings.json: " + ", ".join(missing))
    sys.exit(1)
print("  \u2713 all %d hooks referenced by settings.json" % len(shipped))
PYCHECK
}

# ── harness selection ────────────────────────────────────────────────────────
# The registry belongs to the harness core: load_registry validates every harness.json.
# This reads it read-only and prints one "key detect npm brew" line per harness, in registry
# order; an empty field prints as "-". The module is registered in sys.modules before it runs,
# because dataclasses needs that.
registry_rows() {   # registry_rows <source-dir>
    python3 -I - "$1/plugins/$PLUGIN_NAME/scripts/harness_install.py" "$1/plugins/$PLUGIN_NAME/harnesses" <<'PY'
import importlib.util, pathlib, sys
module_path, harness_root = sys.argv[1], pathlib.Path(sys.argv[2])
spec = importlib.util.spec_from_file_location("harness_install", module_path)
core = importlib.util.module_from_spec(spec)
sys.modules["harness_install"] = core
spec.loader.exec_module(core)
try:
    registry = core.load_registry(harness_root)
except ValueError as exc:
    print("harness registry: %s" % exc, file=sys.stderr)
    sys.exit(1)
for harness in sorted(registry.values(), key=lambda h: h.order):
    fields = [harness.key, harness.detect, harness.install.npm or "", harness.install.brew or ""]
    print(" ".join(field or "-" for field in fields))
PY
}

registered() {   # registered <key>: 0 when the key is in the registry
    printf '%s\n' "$REGISTRY" | awk -v k="$1" '$1 == k { found = 1 } END { exit found ? 0 : 1 }'
}

valid_keys_text() {
    printf '%s\n' "$REGISTRY" | awk '{ printf "%s%s", sep, $1; sep = ", " } END { print "" }'
}

all_keys() {   # comma list of every registered key, registry order
    local key out=""
    while read -r key _; do
        out="${out:+$out,}$key"
    done <<EOF
$REGISTRY
EOF
    printf '%s' "$out"
}

detected_keys() {   # comma list of registered keys whose detect binary is on PATH
    local key detect out=""
    while read -r key detect _; do
        [ "$detect" = "-" ] && continue
        command -v "$detect" >/dev/null 2>&1 || continue
        out="${out:+$out,}$key"
    done <<EOF
$REGISTRY
EOF
    printf '%s' "$out"
}

# An unknown key is refused before anything is written, and the valid keys are listed.
check_known_keys() {   # check_known_keys <comma-list>
    local token
    for token in $(printf '%s' "$1" | tr ',' ' '); do
        registered "$token" || usage_fail "unknown harness '$token'; valid keys: $(valid_keys_text)"
    done
}

# Interactive only on a tty (DEVKIT_FORCE_TTY=1 is the test seam) and never with --yes.
interactive_tty() { [ "${DEVKIT_FORCE_TTY:-0}" = "1" ] || [ -t 0 ]; }

# Numbered multi-select in registry order, pre-checked with the detected CLIs. A number toggles
# its line; an empty line accepts. Sets SELECTED. EOF accepts the current marks, as Enter does.
multiselect_harnesses() {
    local keys="" marks="" det key n=0 i=0 token cur nxt reply
    det=",$(detected_keys),"
    while read -r key _; do
        n=$((n + 1))
        keys="$keys $key"
        case "$det" in *",$key,"*) marks="${marks}1" ;; *) marks="${marks}0" ;; esac
    done <<EOF
$REGISTRY
EOF
    while :; do
        say ""
        say "  Harnesses (type a number to toggle, Enter to accept):"
        i=0
        for key in $keys; do
            i=$((i + 1))
            cur=" "; [ "${marks:$((i - 1)):1}" = 1 ] && cur="x"
            printf '    %s) [%s] %s\n' "$i" "$cur" "$key"
        done
        printf '  > '
        read -r reply || reply=""
        [ -z "$reply" ] && break
        for token in $(printf '%s' "$reply" | tr ',' ' '); do
            case "$token" in
                *[!0-9]*|'') warn "'$token' is not a number"; continue ;;
            esac
            if [ "$token" -lt 1 ] || [ "$token" -gt "$n" ]; then
                warn "$token is out of range 1-$n"; continue
            fi
            cur="${marks:$((token - 1)):1}"
            if [ "$cur" = 1 ]; then nxt=0; else nxt=1; fi
            marks="${marks:0:$((token - 1))}$nxt${marks:$token}"
        done
    done
    SELECTED=""
    i=0
    for key in $keys; do
        i=$((i + 1))
        [ "${marks:$((i - 1)):1}" = 1 ] && SELECTED="${SELECTED:+$SELECTED,}$key"
    done
    [ -n "$SELECTED" ] || usage_fail "no harness selected; type a number to pick one, or use --harness KEY"
}

# Sets SELECTED: the comma list this run installs into.
select_harnesses() {
    if [ "$ALL_HARNESSES" = 1 ]; then
        SELECTED="$(all_keys)"
    elif [ -n "$HARNESS_KEYS" ]; then
        check_known_keys "$HARNESS_KEYS"
        SELECTED="$HARNESS_KEYS"
    elif [ "$ASSUME_YES" = 0 ] && interactive_tty; then
        multiselect_harnesses
    else
        SELECTED="$(detected_keys)"
        [ -n "$SELECTED" ] || usage_fail "no harness CLI found on PATH. Name the harness with --harness KEY, or use --all. Valid keys: $(valid_keys_text)"
    fi
}

has_harness() {   # has_harness <key>: 0 when the key is in SELECTED
    case ",$SELECTED," in
        *",$1,"*) return 0 ;;
        *)        return 1 ;;
    esac
}

# A selected harness whose CLI is absent keeps its files (the core wrote them); its install command
# from harness.json is offered here. npm is preferred, brew second. Claude Code is handled by
# install_claude_code, and a harness with no detect binary (generic) has no CLI to offer. Nothing is
# piped to a shell: a declined, unattended or --no-deps run prints the command and runs nothing.
offer_cli_installs() {
    local key detect npm brew pm pkg cmd
    while read -r key detect npm brew <&3; do
        pm=""; pkg=""; cmd=""
        [ "$detect" = "-" ] && continue
        [ "$key" = claude ] && continue
        has_harness "$key" || continue
        command -v "$detect" >/dev/null 2>&1 && continue
        if [ "$npm" != "-" ]; then cmd="npm install -g $npm"
        elif [ "$brew" != "-" ]; then cmd="brew install $brew"
        else warn "$key: '$detect' not found and harness.json lists no installer"; continue
        fi
        if [ "$npm" != "-" ] && command -v npm >/dev/null 2>&1; then pm=npm; pkg=$npm
        elif [ "$brew" != "-" ] && command -v brew >/dev/null 2>&1; then pm=brew; pkg=$brew
        fi
        warn "$key: '$detect' not found; its files are installed. Install command: $cmd"
        if [ "$DRY_RUN" = "1" ]; then say "  would offer: $cmd"; continue; fi
        if [ "$SKIP_DEPS" = "1" ] || [ -z "$pm" ]; then continue; fi
        if confirm "install $key with $pm?"; then
            if [ "$pm" = npm ]; then npm install -g "$pkg"; else brew install "$pkg"; fi \
                || warn "$key install failed; its files are in place"
        else
            warn "$key CLI not installed; run: $cmd"
        fi
    done 3<<EOF
$REGISTRY
EOF
}

# The harness install core, with this run's options. The core owns the state file,
# so install.sh passes --home only when the caller gave one; otherwise the core
# follows $XDG_STATE_HOME and $HOME exactly as it does when run by hand.
run_core() {   # run_core <--check|--harness|--uninstall> [comma-list]
    local mode="$1" keys="${2:-}"
    set -- python3 -I "$SOURCE_DIR/plugins/$PLUGIN_NAME/scripts/harness_install.py" "$mode"
    [ -z "$keys" ] || set -- "$@" "$keys"
    set -- "$@" --src "$SOURCE_DIR"
    [ "$HOME_GIVEN" = 1 ] && set -- "$@" --home "$TARGET_HOME"
    [ "$FORCE" = 1 ] && set -- "$@" --force
    [ "$DRY_RUN" = 1 ] && set -- "$@" --dry-run
    [ "$VERBOSE" = 1 ] && set -- "$@" --verbose
    [ -z "$DSH_PROFILE" ] || set -- "$@" --dsh-profile "$DSH_PROFILE"
    "$@"
}

# ── main-session model suggestion ───────────────────────────────────────────
# Sonnet for the main session saves money on every turn, but the choice is the operator's: this only
# asks, once per machine. A yes exports DEVKIT_MAIN_MODEL=sonnet, which wire-claude-settings.py
# validates and writes only when settings.json has no model key. --yes and a missing terminal print
# the suggestion and both ways to apply it, and never write the model. The marker is written only
# after the harness core succeeds, so a failed run shows the suggestion again.
MAIN_MODEL_MARKER="main-model-suggested"
MAIN_MODEL_SUGGESTED=0
MAIN_MODEL_FOLDER=""

state_folder() {   # prints the folder the install core keeps its state in; non-zero when it cannot say
    if [ "$HOME_GIVEN" = 1 ]; then
        python3 -I "$SOURCE_DIR/plugins/$PLUGIN_NAME/scripts/harness_install.py" --state-dir --home "$TARGET_HOME"
    else
        python3 -I "$SOURCE_DIR/plugins/$PLUGIN_NAME/scripts/harness_install.py" --state-dir
    fi
}

settings_model_state() {   # prints none | ok | other<TAB>value | unreadable, for settings.json's model key
    python3 -I - "$CLAUDE_DIR/settings.json" <<'PY'
import json, re, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        settings = json.load(fh)
except FileNotFoundError:
    print("none"); sys.exit(0)
except (OSError, ValueError):
    print("unreadable"); sys.exit(0)
if not isinstance(settings, dict):
    print("unreadable"); sys.exit(0)
if "model" not in settings:
    print("none"); sys.exit(0)
value = str(settings["model"])
if "sonnet" in value.lower() or "haiku" in value.lower():
    print("ok"); sys.exit(0)
print("other\t" + re.sub(r"[^A-Za-z0-9._\[\]-]", "?", value)[:64])
PY
}

suggest_main_model() {   # called just before run_core --harness; sets MAIN_MODEL_SUGGESTED when it shows one
    local kind value reply
    MAIN_MODEL_SUGGESTED=0
    has_harness claude || return 0
    [ -z "${DEVKIT_MAIN_MODEL:-}" ] || return 0
    if ! MAIN_MODEL_FOLDER="$(state_folder)"; then
        warn "could not read the install state folder; the main-model suggestion is skipped"
        return 0
    fi
    [ -e "$MAIN_MODEL_FOLDER/$MAIN_MODEL_MARKER" ] && return 0
    IFS=$'\t' read -r kind value <<EOF
$(settings_model_state)
EOF
    case "$kind" in
        none)
            MAIN_MODEL_SUGGESTED=1
            say ""
            say "  Main session model: not set, so Claude Code picks its default (Opus on most plans)."
            say "  devkit skills run their agents on Haiku and Sonnet, but the main session pays its own rate on every turn."
            say "  Suggested: Sonnet for everyday work, and /model opus before /planning a hard design."
            if [ "$DRY_RUN" = 1 ] || [ "$ASSUME_YES" = 1 ] || ! interactive_tty; then
                say "  To apply it: DEVKIT_MAIN_MODEL=sonnet bash install.sh   or, in Claude Code, /model sonnet"
            else
                printf '  Use Sonnet for the main session? [y/N] '
                read -r reply || reply=""
                case "$reply" in
                    [yY]*) export DEVKIT_MAIN_MODEL=sonnet
                           ok "main session model: sonnet (written with the hooks)" ;;
                    *)     warn "main session model left unset" ;;
                esac
            fi
            ;;
        other)
            MAIN_MODEL_SUGGESTED=1
            say ""
            say "  Main session model: settings.json sets \"$value\", so the main session stays on it. Left unchanged."
            say "  Execution skills (/code, /validate-code, /review-code) run well in a Sonnet session."
            say "  In Claude Code, run: /model sonnet   or start the run in a fresh Sonnet session."
            ;;
        *) ;;   # ok: already Sonnet or Haiku. unreadable: the core refuses settings.json and says why.
    esac
}

record_main_model_suggestion() {   # called only after run_core succeeded
    [ "$MAIN_MODEL_SUGGESTED" = 1 ] || return 0
    [ "$DRY_RUN" = 1 ] && return 0
    if mkdir -p "$MAIN_MODEL_FOLDER" && : > "$MAIN_MODEL_FOLDER/$MAIN_MODEL_MARKER"; then
        return 0
    fi
    warn "could not record the main-model suggestion; it will show again next run"
}

# The test suite sources this file to exercise the detection helpers without
# running an install. Nothing else sets DEVKIT_LIB_ONLY.
if [ "${DEVKIT_LIB_ONLY:-0}" = "1" ]; then
    return 0
fi

# ── main ─────────────────────────────────────────────────────────────────────
OS="$(detect_os)"
ARCH="$(detect_arch)"
[ "$OS" = "unsupported" ] && die "unsupported OS: $(uname -s). This installer covers macOS, Linux, and WSL."

step "harness-devkit installer"
say "  os: $OS/$ARCH$([ "$OS" != macos ] && printf ' (%s)' "$(detect_distro)")   package manager: $(detect_pkg_manager)"
say "  target home: $TARGET_HOME"

step "1/4  source and harnesses"
resolve_source
say "  $SOURCE_KIND: $SOURCE_DIR"
REGISTRY="$(registry_rows "$SOURCE_DIR")" || die "harness registry is invalid — see above"
if [ -n "$UNINSTALL_KEYS" ]; then
    check_known_keys "$UNINSTALL_KEYS"
    step "uninstall → $TARGET_HOME"
    run_core --uninstall "$UNINSTALL_KEYS" || die "uninstall failed — see above"
    exit 0
fi
[ "$CHECK_ONLY" = "1" ] || select_harnesses
[ "$DRY_RUN" = "1" ] || sync_source

if [ "$CHECK_ONLY" = "1" ]; then
    step "2/4  dependencies (check only)"
    for t in $REQUIRED_TOOLS $RECOMMENDED_TOOLS claude; do
        if command -v "$t" >/dev/null 2>&1; then ok "$t"; else warn "$t missing"; fi
    done
    for t in $GATE_TOOLS_NPM; do
        if command -v "$t" >/dev/null 2>&1; then ok "$t (gate tool)"
        else warn "$t missing — duplication gate UNENFORCED (npm install -g $t)"; fi
    done
    if [ -d "$HOME/.claude-mem" ]; then
        ok "claude-mem"
    else
        reason="$(claude_mem_preflight)" && warn "claude-mem not installed (eligible)" \
            || warn "claude-mem not installed ($reason)"
    fi
    step "harness installs (read-only)"
    run_core --check || warn "could not read the harness install state"
    say ""
    say "--check made no changes."
    exit 0
fi

say "  harnesses: $SELECTED"
# The restart notice at the end is for a changed settings.json only (claude-mem in step 2 or the hook wiring in
# step 3); on an up-to-date re-run it is noise.
settings_before="$(cksum "$CLAUDE_DIR/settings.json" 2>/dev/null || true)"
step "2/4  dependencies"
if [ "$SKIP_DEPS" = "1" ]; then
    warn "--no-deps: skipping package installation"
else
    install_deps
    install_gate_tools
    if has_harness claude; then
        install_claude_code
        install_claude_mem
    fi
fi

step "3/4  harness installs → $TARGET_HOME"
suggest_main_model
run_core --harness "$SELECTED" || die "harness install failed — see above"
record_main_model_suggestion
settings_after="$(cksum "$CLAUDE_DIR/settings.json" 2>/dev/null || true)"
offer_cli_installs

step "4/4  verify wiring"
if ! has_harness claude; then
    say "  no Claude harness selected: settings.json wiring does not apply"
elif [ "$DRY_RUN" = "1" ]; then
    say "  would verify every shipped hook is referenced by settings.json"
else
    verify_wiring "$SOURCE_DIR/plugins/$PLUGIN_NAME" "$TARGET_HOME" \
        || die "hooks are staged but not active — see the message above"
fi

step "done"
if has_harness claude && [ "$settings_before" != "$settings_after" ]; then
    say "  Restart Claude Code so it re-reads ~/.claude/settings.json."
fi
say "  Verify any time with: bash $SOURCE_DIR/install.sh --check"
say "  Wire git hooks into a repo: bash $CLAUDE_DIR/git-hooks/install.sh"
