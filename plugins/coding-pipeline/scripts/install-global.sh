#!/usr/bin/env bash
# Full global install — copies every plugin's agents/skills/hooks flat into
# ~/.claude/, wires the hook graph into settings.json, and installs git hooks.
#
# This is the file-copy stage. `install.sh` at the repo root is the machine
# bootstrap that also handles OS detection, dependencies, and repo sync, and it
# calls this script. Run this one directly when the machine is already set up and
# only the devkit files need refreshing.
#
# The devkit is a multi-plugin marketplace (coding-pipeline, engineering, devtools,
# pr-workflow). This script walks ALL of them: skills are directory-format
# (skills/<name>/SKILL.md with an optional references/ subfolder), agents live
# under each plugin's agents/, and the shared hooks / git-hooks / references /
# STANDARDS.md live under coding-pipeline.
#
# Platform support:
#   Linux / macOS  — run directly: bash plugins/coding-pipeline/scripts/install-global.sh
#
# ┌─ USE THIS SCRIPT when ────────────────────────────────────────────────────┐
# │  • Private/internal fork not published to public GitHub                   │
# │  • No internet at install time                                            │
# │  • You are the repo owner iterating on the devkit itself — edit locally,  │
# │    run this, changes land in ~/.claude/ immediately without a             │
# │    git push + `claude plugin update` cycle                                │
# │  • You want files flat in ~/.claude/ rather than namespaced under         │
# │    ~/.claude/plugins/cache/                                               │
# └───────────────────────────────────────────────────────────────────────────┘
#
# ┌─ SKIP THIS SCRIPT and use the plugin when ────────────────────────────────┐
# │  • Distributing to teammates from a public GitHub repo                    │
# │    → `claude plugin install github:LuisFelipeMoro/Harness-devkit`          │
# │  • You want `claude plugin update` for version management                 │
# └───────────────────────────────────────────────────────────────────────────┘
#
# Safe on existing ~/.claude/:
#   - Same-named agents/skills/references are updated to the new version
#   - Your custom files with different names are untouched
#   - ~/.claude/CLAUDE.md is NEVER overwritten — an @include line is injected
#     once; re-running is idempotent
#
# Only the files Claude actually reads are copied per skill (SKILL.md +
# references/*.md). SkillSpec tool artifacts (skill.spec.yml, deps.toml,
# source/, imports/, resources/, .skillspec/) are skipped by design.
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN="$(cd "$SCRIPT_DIR/.." && pwd)"                 # plugins/coding-pipeline (canonical hooks/STANDARDS.md)
PLUGINS="$(cd "$SCRIPT_DIR/../.." && pwd)"           # plugins/
GLOBAL="$HOME/.claude"

# Detect fresh vs existing install for clearer output
if [ -d "$GLOBAL/agents" ] || [ -f "$GLOBAL/CLAUDE.md" ]; then
    echo "Updating existing ~/.claude/ ..."
    MODE="update"
else
    echo "Creating fresh ~/.claude/ ..."
    MODE="fresh"
fi

mkdir -p "$GLOBAL/agents" "$GLOBAL/skills" "$GLOBAL/references" \
         "$GLOBAL/hooks"  "$GLOBAL/git-hooks" "$GLOBAL/devkit"

# ── Agents (every plugin that ships them) ────────────────────────────────────
agent_count=0
for agent_dir in "$PLUGINS"/*/agents; do
    [ -d "$agent_dir" ] || continue
    if ls "$agent_dir"/*.md >/dev/null 2>&1; then
        cp "$agent_dir"/*.md "$GLOBAL/agents/"
        agent_count=$((agent_count + $(ls "$agent_dir"/*.md | wc -l)))
    fi
done
echo "✓ agents — $agent_count installed (your custom agents left untouched)"

# ── Skills (directory-format, all plugins) ───────────────────────────────────
# Copy ONLY SKILL.md + references/*.md so the flat install stays clean and does
# not carry SkillSpec tool scaffolding that Claude never reads.
skill_count=0
for skill_dir in "$PLUGINS"/*/skills/*/; do
    [ -f "$skill_dir/SKILL.md" ] || continue
    skill_name="$(basename "$skill_dir")"
    dest="$GLOBAL/skills/$skill_name"
    mkdir -p "$dest"
    cp "$skill_dir/SKILL.md" "$dest/SKILL.md"
    if ls "$skill_dir"references/*.md >/dev/null 2>&1; then
        mkdir -p "$dest/references"
        cp "$skill_dir"references/*.md "$dest/references/"
    fi
    rm -f "$GLOBAL/skills/${skill_name}.md"   # drop any stale flat file
    skill_count=$((skill_count + 1))
done
echo "✓ skills — $skill_count installed (directory format, stale flat files removed)"

# ── Shared references (non-skill; currently coding-pipeline only) ─────────────────────
for ref_dir in "$PLUGINS"/*/references; do
    [ -d "$ref_dir" ] || continue
    ls "$ref_dir"/*.md >/dev/null 2>&1 && cp "$ref_dir"/*.md "$GLOBAL/references/"
    # Nested reference sets (e.g. references/languages/*.md) are one file per
    # language on purpose — the index is useless without them.
    for sub_dir in "$ref_dir"/*/; do
        [ -d "$sub_dir" ] || continue
        sub_name="$(basename "$sub_dir")"
        mkdir -p "$GLOBAL/references/$sub_name"
        ls "$sub_dir"*.md >/dev/null 2>&1 && cp "$sub_dir"*.md "$GLOBAL/references/$sub_name/"
    done
done
echo "✓ shared references"

# ── Sensor scripts the skills and agents run (verify/*, estimate-run.py, harness-metrics.py) ─
# Skills cite them plugin-relative (`scripts/verify/break-run.sh`); in a flat
# install that path resolves under ~/.claude/devkit/. verify/ scripts source each
# other by their own directory, so the subfolder is copied as one unit.
mkdir -p "$GLOBAL/devkit/scripts/verify"
cp "$PLUGIN/scripts/verify/"*.sh "$PLUGIN/scripts/verify/"*.py "$GLOBAL/devkit/scripts/verify/"
# harness-metrics.py runs verify/falsification.sh from its own directory — staged as a sibling.
# headless.py is the run-state reader estimate-run.py, harness-metrics.py and drive.py import — staged beside them.
# tasks_state.py is the Tasks-table parser estimate-run.py imports — staged beside it too.
# symbol-index.py is the reuse index /map runs on flat installs too. bench.py and bench/ are maintainer tools for a checkout only — never staged here.
cp "$PLUGIN/scripts/estimate-run.py" "$PLUGIN/scripts/harness-metrics.py" "$PLUGIN/scripts/headless.py" "$PLUGIN/scripts/drive.py" "$PLUGIN/scripts/tasks_state.py" "$PLUGIN/scripts/symbol-index.py" "$GLOBAL/devkit/scripts/"
chmod +x "$GLOBAL/devkit/scripts/verify/"* "$GLOBAL/devkit/scripts/estimate-run.py" "$GLOBAL/devkit/scripts/harness-metrics.py" "$GLOBAL/devkit/scripts/headless.py" "$GLOBAL/devkit/scripts/drive.py" "$GLOBAL/devkit/scripts/tasks_state.py" "$GLOBAL/devkit/scripts/symbol-index.py"
echo "✓ sensor scripts staged to ~/.claude/devkit/scripts/"

# ── CLAUDE.md — never overwrite the user's lines ────────────────────────────
# Devkit standards land in ~/.claude/devkit/STANDARDS.md. The devkit owns exactly one
# @include line in ~/.claude/CLAUDE.md: any line under ~/.claude/devkit/ (a stale
# devkit/CLAUDE.md include, or a duplicate) is replaced in place by the current one,
# and every other line is kept as the user wrote it.
INCLUDE_LINE="@~/.claude/devkit/STANDARDS.md"
cp "$PLUGIN/STANDARDS.md" "$GLOBAL/devkit/STANDARDS.md"

if [ ! -f "$GLOBAL/CLAUDE.md" ]; then
    printf '%s\n' "$INCLUDE_LINE" > "$GLOBAL/CLAUDE.md"
    echo "✓ CLAUDE.md created with @include → devkit/STANDARDS.md"
else
    # Written beside the target, then copied over it, so the file keeps its mode and inode.
    claude_md_tmp="$(mktemp "$GLOBAL/CLAUDE.md.XXXXXX")"
    awk -v inc="$INCLUDE_LINE" '
        index($0, "@~/.claude/devkit/") == 1 { if (!done) print inc; done = 1; next }
        { print }
        END { if (!done) { print ""; print inc } }
    ' "$GLOBAL/CLAUDE.md" > "$claude_md_tmp"
    if cmp -s "$claude_md_tmp" "$GLOBAL/CLAUDE.md"; then
        rm -f "$claude_md_tmp"
        echo "✓ CLAUDE.md — @include already present, skipped"
    else
        cat "$claude_md_tmp" > "$GLOBAL/CLAUDE.md"
        rm -f "$claude_md_tmp"
        echo "✓ CLAUDE.md — @include set (your existing content preserved)"
    fi
fi

# ── Claude Code hooks (every plugin that ships *.sh) ─────────────────────────
for hook_dir in "$PLUGINS"/*/hooks; do
    [ -d "$hook_dir" ] || continue
    if ls "$hook_dir"/*.sh >/dev/null 2>&1; then
        cp "$hook_dir"/*.sh "$GLOBAL/hooks/"
    fi
done
chmod +x "$GLOBAL/hooks/"*.sh 2>/dev/null || true
hook_count=$(ls "$GLOBAL/hooks/"*.sh 2>/dev/null | grep -vc 'hook-lib\.sh$' || true)
echo "✓ Claude Code hooks — $hook_count scripts staged to ~/.claude/hooks/"

# ── Git hook templates (canonical set under coding-pipeline) ─────────────────────────
if ls "$PLUGIN/git-hooks/"* >/dev/null 2>&1; then
    # Files only: a stray gitignored dir (__pycache__) makes cp exit non-zero.
    for f in "$PLUGIN/git-hooks/"*; do
        [ -f "$f" ] || continue
        cp "$f" "$GLOBAL/git-hooks/"
    done
    chmod +x "$GLOBAL/git-hooks/pre-commit" \
             "$GLOBAL/git-hooks/pre-push" \
             "$GLOBAL/git-hooks/commit-msg" \
             "$GLOBAL/git-hooks/install.sh" 2>/dev/null || true
    echo "✓ git-hook templates staged to ~/.claude/git-hooks/"
fi

# ── Wire git hooks into current repo ────────────────────────────────────────
if git rev-parse --show-toplevel >/dev/null 2>&1; then
    echo ""
    echo "Wiring git hooks into current repo..."
    bash "$PLUGIN/git-hooks/install.sh"
else
    echo "Not in a git repo — git hooks not wired."
    echo "To install later in any repo: bash ~/.claude/git-hooks/install.sh"
fi

echo ""
if [ "$MODE" = "fresh" ]; then
    echo "✅ Fresh install complete — $skill_count skills, $agent_count agents."
else
    echo "✅ Update complete — $skill_count skills, $agent_count agents; existing customizations preserved."
fi
echo ""
# Staging the scripts is not enough — Claude Code only runs them if settings.json
# points at them, so wire it here instead of printing JSON to paste by hand. The
# graph is derived from hooks.json, so it cannot drift from what was just copied.
if python3 "$SCRIPT_DIR/wire-claude-settings.py" "$PLUGIN" --home "$HOME"; then
    :
else
    echo "! settings.json was not wired — the hooks are staged but inactive."
    echo "  Fix the reported problem, then re-run:"
    echo "  python3 $SCRIPT_DIR/wire-claude-settings.py $PLUGIN"
fi
echo ""
echo "Restart Claude Code so it re-reads ~/.claude/settings.json."
