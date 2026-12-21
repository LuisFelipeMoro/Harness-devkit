# shellcheck shell=bash
# ── release (AC14): the tag lands on a tree that carries its number and a bounded CHANGELOG ──
check_release_manifests_5_1_0() {  # every plugin.json is 5.1.0 and the CHANGELOG has a ## [5.1.0] entry crediting godoctor and selene
    local p bad=0 sec
    for p in coding-pipeline pr-workflow devtools engineering; do
        python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("version") == "5.1.0" else 1)' \
            "$ROOT/plugins/$p/.claude-plugin/plugin.json" || { echo "$p plugin.json is not 5.1.0"; bad=1; }
    done
    grep -q '^## \[5\.1\.0\]' "$ROOT/CHANGELOG.md" || { echo "CHANGELOG has no ## [5.1.0] heading"; bad=1; }
    sec=$(awk '/^## \[5\.1\.0\]/{f=1;next} /^## /{f=0} f' "$ROOT/CHANGELOG.md")
    for needle in godoctor selene; do
        printf '%s\n' "$sec" | grep -qiF -- "$needle" || { echo "## [5.1.0] does not credit $needle"; bad=1; }
    done
    [ "$bad" = 0 ]
}
check_release_manifests_5_1_0; rc=$?
check "release_manifests_5_1_0" 0 "$rc"

check_readme_paths() {  # every relative link and plugins/ path in README resolves; all five keys and the matrix header are named
    local bad=0 t k
    while IFS= read -r t; do
        [ -e "$ROOT/$t" ] || { echo "README path does not resolve: $t"; bad=1; }
    done < <({ grep -oE '\]\([^)#: ]+\)' "$ROOT/README.md" | sed -E 's/^\]\(//; s/\)$//'
               grep -oE '`plugins/[^` <]+`' "$ROOT/README.md" | tr -d '`'; } | sort -u)
    for k in claude opencode codex deepseek generic; do
        grep -qF -- "\`$k\`" "$ROOT/README.md" || { echo "README does not name harness key $k"; bad=1; }
    done
    grep -qF -- '| Harness | Key | Skills | Agents | Hooks | Bootstrap | Status |' "$ROOT/README.md" \
        || { echo "README has no support matrix header"; bad=1; }
    [ "$bad" = 0 ]
}
check_readme_paths; rc=$?
check "readme_paths_resolve" 0 "$rc"

check_no_claude_devkit() {  # no claude-devkit name in any shipped path; CHANGELOG history is exempt
    local hits
    hits=$(grep -rn 'claude-devkit' "$ROOT/README.md" "$ROOT/install.sh" "$ROOT/AGENTS.md" "$ROOT/CLAUDE.md" \
        "$ROOT/.claude-plugin" "$ROOT/plugins" 2>/dev/null)
    if [ -n "$hits" ]; then printf '%s\n' "$hits"; return 1; fi
}
check_no_claude_devkit; rc=$?
check "no_claude_devkit_name_left" 0 "$rc"

check_changelog_folded() {  # exactly five version headings, then one Earlier releases section of <= 25 lines carrying the credits
    local bad=0 n sec lines needle
    n=$(grep -cE '^## \[[0-9]+\.[0-9]+\.[0-9]+\]' "$ROOT/CHANGELOG.md")
    [ "$n" = 5 ] || { echo "$n version headings, want 5"; bad=1; }
    [ "$(grep -cE '^## Earlier releases$' "$ROOT/CHANGELOG.md")" = 1 ] || { echo "want exactly one ## Earlier releases"; bad=1; }
    sec=$(awk '/^## Earlier releases$/{f=1} f' "$ROOT/CHANGELOG.md")
    lines=$(printf '%s\n' "$sec" | wc -l | tr -d ' ')
    [ "$lines" -le 25 ] || { echo "Earlier releases is $lines lines, max 25"; bad=1; }
    for needle in '**JetBrains/go-modern-guidelines** (Apache-2.0)' '**danicat/skills** (Apache-2.0)' 'paraphrased (no text copied)'; do
        printf '%s\n' "$sec" | grep -qF -- "$needle" || { echo "Earlier releases lacks: $needle"; bad=1; }
    done
    [ "$bad" = 0 ]
}
check_changelog_folded; rc=$?
check "release: CHANGELOG keeps five detailed releases and folds the rest" 0 "$rc"
