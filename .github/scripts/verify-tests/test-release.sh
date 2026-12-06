# shellcheck shell=bash
# ── release (AC14): the tag lands on a tree that carries its number and a bounded CHANGELOG ──
check_release_manifests() {  # every plugin.json is 4.0.0 and the CHANGELOG has a ## [4.0.0] entry naming BREAKING
    local p bad=0
    for p in coding-pipeline pr-workflow devtools engineering; do
        python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("version") == "4.0.0" else 1)' \
            "$ROOT/plugins/$p/.claude-plugin/plugin.json" || { echo "$p plugin.json is not 4.0.0"; bad=1; }
    done
    grep -q '^## \[4\.0\.0\]' "$ROOT/CHANGELOG.md" || { echo "CHANGELOG has no ## [4.0.0] heading"; bad=1; }
    awk '/^## \[4\.0\.0\]/{f=1;next} /^## /{f=0} f' "$ROOT/CHANGELOG.md" | grep -qF 'BREAKING' \
        || { echo "## [4.0.0] does not name BREAKING"; bad=1; }
    [ "$bad" = 0 ]
}
check_release_manifests; rc=$?
check "release: v4.0.0 in every manifest and the CHANGELOG" 0 "$rc"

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
