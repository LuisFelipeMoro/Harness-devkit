# shellcheck shell=bash
# ── lang-detect.sh: which languages a diff touches (AC20, SEC-7) ─────────────
# Every fixture is a throwaway repo under $W with a repo-level identity, so no
# test depends on the global git config. ld_check_exact compares the whole output,
# because a line-level claim ("go counted 2") is a substring trap otherwise.
LD="$V/lang-detect.sh"
ld_repo() {  # ld_repo <dir> — a repo with one committed base file and no other state
    mkdir -p "$1" && (
        cd "$1" || exit
        git init -q -b main
        printf 'base\n' > base.txt
        git add base.txt
        git -c user.email=t@t -c user.name=t commit -q -m base
    )
}
ld_check_exact() {  # ld_check_exact <name> <want-exit> <got-exit> <got-output> <want-output>
    if [ "$2" = "$3" ] && [ "$4" = "$5" ]; then pass=$((pass + 1)); else echo "FAIL: $1 — exit $3 (want $2), output: $4"; fail=1; fi
}

ld_maps="$W/ld-maps"
ld_repo "$ld_maps"
(
    cd "$ld_maps" || exit
    printf 'package x\n' > a.go
    printf 'package x\n' > a_test.go
    for f in c.ts d.tsx e.kt f.rs g.php h.java i.dart j.css README.md; do printf 'x\n' > "$f"; done
)
out=$(cd "$ld_maps" && bash "$LD" --diff HEAD 2>&1); rc=$?
ld_check_exact "lang-detect: maps extensions" 0 "$rc" "$out" "LANGUAGE: flutter references/languages/flutter.md 1
LANGUAGE: go references/languages/go.md 2
LANGUAGE: html-css references/languages/html-css.md 1
LANGUAGE: java references/languages/java.md 1
LANGUAGE: kotlin references/languages/kotlin.md 1
LANGUAGE: php references/languages/php.md 1
LANGUAGE: react references/languages/react.md 1
LANGUAGE: rust references/languages/rust.md 1
LANGUAGE: typescript references/languages/typescript.md 1
LANGUAGES: flutter go html-css java kotlin php react rust typescript"

ld_next="$W/ld-next"
ld_repo "$ld_next"
(
    cd "$ld_next" || exit
    printf 'export default {}\n' > next.config.mjs
    git add next.config.mjs
    git -c user.email=t@t -c user.name=t commit -q -m "next config"
    mkdir app && printf 'x\n' > app/page.tsx
)
out=$(cd "$ld_next" && bash "$LD" --diff HEAD 2>&1); rc=$?
ld_check_exact "lang-detect: nextjs replaces react" 0 "$rc" "$out" "LANGUAGE: nextjs references/languages/nextjs.md 1
LANGUAGES: nextjs"

ld_htmx="$W/ld-htmx"
ld_repo "$ld_htmx"
(
    cd "$ld_htmx" || exit
    printf '<button hx-get="/x">go</button>\n' > p.html
    printf '<p>plain</p>\n' > q.html
)
out=$(cd "$ld_htmx" && bash "$LD" --diff HEAD 2>&1); rc=$?
ld_check_exact "lang-detect: htmx by content" 0 "$rc" "$out" "LANGUAGE: html-css references/languages/html-css.md 1
LANGUAGE: htmx references/languages/htmx.md 1
LANGUAGES: html-css htmx"

ld_docs="$W/ld-docs"
ld_repo "$ld_docs"
printf 'docs\n' > "$ld_docs/README.md"
out=$(cd "$ld_docs" && bash "$LD" --diff HEAD 2>&1); rc=$?
ld_check_exact "lang-detect: docs only" 0 "$rc" "$out" "LANGUAGES: none"

ld_bad="$W/ld-bad"
ld_repo "$ld_bad"
out=$(cd "$ld_bad" && bash "$LD" --diff nosuchref 2>&1); rc=$?
check "lang-detect: invalid base" 2 "$rc" "$out" "lang-detect: invalid base nosuchref"

ld_opt="$W/ld-opt"
ld_repo "$ld_opt"
out=$(cd "$ld_opt" && bash "$LD" --diff --output=x 2>&1); rc=$?
check "lang-detect: option-looking base refused" 2 "$rc" "$out" "lang-detect: invalid base"
[ ! -e "$ld_opt/x" ] && pass=$((pass + 1)) || { echo "FAIL: lang-detect: option-looking base refused — file x was created"; fail=1; }

ld_tmpl="$W/ld-tmpl"
ld_repo "$ld_tmpl"
(
    cd "$ld_tmpl" || exit
    printf '<button hx-post="/x">go</button>\n' > a.tmpl
    printf '<div>plain</div>\n' > b.tmpl
    printf '{{.Name}}\n{{ if a<b }}x{{ end }}\n' > c.tmpl
)
out=$(cd "$ld_tmpl" && bash "$LD" --diff HEAD 2>&1); rc=$?
ld_check_exact "lang-detect: tmpl by content" 0 "$rc" "$out" "LANGUAGE: html-css references/languages/html-css.md 1
LANGUAGE: htmx references/languages/htmx.md 1
LANGUAGES: html-css htmx"

ld_unc="$W/ld-unc"
ld_repo "$ld_unc"
(
    cd "$ld_unc" || exit
    printf 'package x\n' > a.go
    git add a.go
    git -c user.email=t@t -c user.name=t commit -q -m "add a.go"
    printf 'package y\n' > a.go
    printf 'fn main() {}\n' > b.rs
)
out=$(cd "$ld_unc" && bash "$LD" --diff HEAD 2>&1); rc=$?
ld_check_exact "lang-detect: uncommitted and untracked counted" 0 "$rc" "$out" "LANGUAGE: go references/languages/go.md 1
LANGUAGE: rust references/languages/rust.md 1
LANGUAGES: go rust"

ld_odd="$W/ld-odd"
ld_repo "$ld_odd"
nl_name=$(printf 'x\ny.rs')
(
    cd "$ld_odd" || exit
    printf 'package x\n' > "a b.go"
    printf 'fn main() {}\n' > "$nl_name"
)
out=$(cd "$ld_odd" && bash "$LD" --diff HEAD 2>&1); rc=$?
ld_check_exact "lang-detect: odd file names" 0 "$rc" "$out" "LANGUAGE: go references/languages/go.md 1
LANGUAGE: rust references/languages/rust.md 1
LANGUAGES: go rust"

ld_norepo="$W/ld-norepo"
mkdir -p "$ld_norepo"
out=$(cd "$ld_norepo" && bash "$LD" --diff HEAD 2>&1); rc=$?
ld_check_exact "lang-detect: outside a git repo" 2 "$rc" "$out" "lang-detect: not inside a git repository"

ld_unr="$W/ld-unreadable"
ld_repo "$ld_unr"
printf '<p>plain</p>\n' > "$ld_unr/p.html"
chmod 000 "$ld_unr/p.html"
out=$(cd "$ld_unr" && bash "$LD" --diff HEAD 2>&1); rc=$?
chmod 600 "$ld_unr/p.html"
check "lang-detect: unreadable content file" 2 "$rc" "$out" "lang-detect: cannot read p.html"

ld_sub="$W/ld-subdir"
ld_repo "$ld_sub"
mkdir -p "$ld_sub/sub"
printf 'package x\n' > "$ld_sub/sub/a.go"
printf 'package x\n' > "$ld_sub/b.go"
out=$(cd "$ld_sub/sub" && bash "$LD" --diff HEAD 2>&1); rc=$?
ld_check_exact "lang-detect: untracked counted from a subdirectory" 0 "$rc" "$out" "LANGUAGE: go references/languages/go.md 2
LANGUAGES: go"

