#!/usr/bin/env bash
# launch-kit - prepare a folder for its GitHub launch. Dry-run by default.
#
# Checks:
#   1. Is this folder a Git repository?
#   2. README / LICENSE / .gitignore / project metadata present?
#   3. Does the README reference files that do not exist, differ in case
#      from the tracked path, or document scripts / managers / runtimes that
#      contradict the manifest or lack their executable bit?
#   4. Likely secrets and personal absolute paths in tracked files?
#   5. GitHub protections (branch rules, Dependabot, secret push protection):
#      enabled via the gh CLI with --apply, or explained for manual setup.
#   6. Prints a launch checklist; --apply also writes LAUNCH-CHECKLIST.md.
#
# Usage:
#   launch-kit.sh                  dry-run checks on the current folder
#   launch-kit.sh --path DIR       check another folder
#   launch-kit.sh --apply          enable GitHub guards + write the checklist
#   launch-kit.sh --strict         exit 2 when local warnings remain
#   launch-kit.sh --json           machine-readable findings and checklist
#
# Dry-run by default. Never deletes files, never force-pushes, never touches
# remotes, never publishes anything. Guard payloads mirror gh-guard exactly.
# Requires: git. Optional: gh CLI (only used for the GitHub guards).
# Requires bash 3.2+ (the version stock macOS ships); nothing here needs bash 4.

set -u

TARGET="."
APPLY=0
STRICT=0
JSON_OUT=0
VERSION="1.0.0"

BRANCH_JSON='{"name":"protect-default-branch","target":"branch","enforcement":"active","conditions":{"ref_name":{"include":["~DEFAULT_BRANCH"],"exclude":[]}},"bypass_actors":[],"rules":[{"type":"deletion"},{"type":"non_fast_forward"}]}'
SECRET_JSON='{"security_and_analysis":{"secret_scanning_push_protection":{"status":"enabled"}}}'

# --- output -------------------------------------------------------------------

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    C_OK=$'\033[32m'; C_WARN=$'\033[33m'; C_ERR=$'\033[31m'; C_SEC=$'\033[36m'; C_OFF=$'\033[0m'
else
    C_OK=""; C_WARN=""; C_ERR=""; C_SEC=""; C_OFF=""
fi

ui()      { [ "$JSON_OUT" -eq 1 ] || printf '%s\n' "$*"; }
ok()      { [ "$JSON_OUT" -eq 1 ] || printf '%s[+]%s %s\n' "$C_OK" "$C_OFF" "$1"; }
warn()    { [ "$JSON_OUT" -eq 1 ] || printf '%s[!]%s %s\n' "$C_WARN" "$C_OFF" "$1"; }
err()     { [ "$JSON_OUT" -eq 1 ] || printf '%s[x]%s %s\n' "$C_ERR" "$C_OFF" "$1"; }
section() { [ "$JSON_OUT" -eq 1 ] || printf '\n%s== %s ==%s\n' "$C_SEC" "$1" "$C_OFF"; }

usage() {
    printf 'Usage: launch-kit.sh [--path DIR] [--apply] [--dry-run] [--strict] [--json]\n' >&2
    exit 1
}

json_escape() {
    local s=$1
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    s=${s//$'\n'/\\n}
    s=${s//$'\r'/\\r}
    s=${s//$'\t'/\\t}
    printf '%s' "$s"
}

# --- checks -------------------------------------------------------------------

is_git_repo() { [ -e "$1/.git" ]; }

find_project_files() {
    F_README=""; F_LICENSE=""; F_GITIGNORE=""; F_METADATA=""
    local f b lower
    while IFS= read -r -d '' f; do
        b=${f##*/}
        lower=$(printf '%s' "$b" | tr '[:upper:]' '[:lower:]')
        case $lower in
            readme*)                    [ -z "$F_README" ]  && F_README=$b ;;
            license*|licence*|copying*) [ -z "$F_LICENSE" ] && F_LICENSE=$b ;;
        esac
        if [ "$lower" = ".gitignore" ] && [ -z "$F_GITIGNORE" ]; then F_GITIGNORE=$b; fi
        if [ -z "$F_METADATA" ]; then
            case $lower in
                package.json|pyproject.toml|setup.py|setup.cfg|requirements.txt|cargo.toml|go.mod|pom.xml|build.gradle|build.gradle.kts|gemfile|composer.json|mix.exs|deno.json|*.csproj)
                    F_METADATA=$b ;;
            esac
        fi
    done < <(find "$1" -maxdepth 1 -type f -print0 2>/dev/null)
}

check_env_note() {
    # Prints a warning sentence if .env exists but is not ignored; else nothing.
    [ -f "$1/.env" ] || return 0
    if [ -z "$F_GITIGNORE" ]; then printf '.env exists but there is no .gitignore'; return 0; fi
    if grep -qi '\.env' "$1/$F_GITIGNORE" 2>/dev/null; then return 0; fi
    printf '.env exists but is not covered by .gitignore'
}

find_local_sensitive() {  # $1 root; untracked, unignored sensitive files (names only)
    is_git_repo "$1" || return 0
    command -v git >/dev/null 2>&1 || return 0
    local f b lower rel
    while IFS= read -r -d '' f; do
        b=${f##*/}
        lower=$(printf '%s' "$b" | tr '[:upper:]' '[:lower:]')
        rel=${f#"$1"/}
        case $lower in
            .env) continue ;;
            .env.example|.env.sample|.env.template) continue ;;
            .env.*|*.pem|*.p12|*.pfx|*.key|id_rsa|id_ed25519|.npmrc|.pypirc|.netrc|.git-credentials) ;;
            *)
                # Credential stores live in a known folder, not at any depth.
                case $(printf '%s' "$rel" | tr '[:upper:]' '[:lower:]') in
                    .aws/credentials|*/.aws/credentials) ;;
                    .docker/config.json|*/.docker/config.json) ;;
                    *) continue ;;
                esac ;;
        esac
        printf '%s\n' "$rel"
    done < <(git -C "$1" ls-files --others --exclude-standard -z 2>/dev/null)
}

scan_targets() {
    # Tracked files in a git repo (what would actually get published);
    # otherwise a plain folder walk for pre-repo folders and empty repos.
    if is_git_repo "$1" && command -v git >/dev/null 2>&1; then
        local rel r
        rel=$(git -C "$1" ls-files 2>/dev/null) || rel=""
        if [ -n "$rel" ]; then
            while IFS= read -r r; do [ -n "$r" ] && printf '%s/%s\n' "$1" "$r"; done <<<"$rel"
            return 0
        fi
    fi
    find "$1" \
        \( -name .git -o -name node_modules -o -name .venv -o -name venv -o -name dist -o -name build -o -name target -o -name vendor -o -name __pycache__ \) -prune \
        -o -type f -print 2>/dev/null | head -n 3000
}

# Quote character classes (kept as variables because quoting them inline in
# the regex below is unreadable). Note: brackets must not be nested, or the
# regex engine mis-parses the character class.
QOPT='["'"'"']'             # ["']              optional opening quote
QVAL='[^[:space:]"'"'"']'   # [^[:space:]"']    value chars: no whitespace, no quotes

SECRET_NAME=( "private key block" "AWS access key" "GitHub token" "Google API key" "Slack token" "OpenAI-style key" "Stripe live key" "npm token" "credential assignment" )
SECRET_REGEX=( \
    '-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----' \
    'AKIA[0-9A-Z]{16}' \
    'gh[pousr]_[A-Za-z0-9]{20,}' \
    'AIza[0-9A-Za-z_-]{35}' \
    'xox[baprs]-[A-Za-z0-9-]{10,}' \
    'sk-[A-Za-z0-9_-]{20,}' \
    'sk_live_[0-9A-Za-z]{16,}' \
    'npm_[A-Za-z0-9]{36}' \
    "(api[_-]?key|api[_-]?secret|secret[_-]?key|secret[_-]?access[_-]?key|access[_-]?key|access[_-]?token|auth[_-]?token|client[_-]?secret)[[:space:]]*[=:][[:space:]]*${QOPT}?${QVAL}{8,}" \
)

PATH_NAME=( "Windows user path" "Unix home path" "absolute Windows path" )
PATH_REGEX=( '[A-Za-z]:\\Users\\' '/(Users|home)/[A-Za-z0-9._-]+' '[A-Za-z]:\\[^[:space:]]' )

# Values like "YOUR_API_KEY_HERE", "$env:TOKEN" or "_authToken=$TOKEN" are
# references, not secrets: the value is a variable, so there is nothing in the
# file to rotate. Only a literal can be a credential.
PLACEHOLDER_REGEX='your[_-]?(key|token|secret|password|api)|example|placeholder|change[_-]?me|<[^>]+>|\$\{[^}]*\}|\$env:|\$[a-z_][a-z0-9_]*|%[a-z_][a-z0-9_]*%|process\.env'

find_matches() {  # $1 = dir, $2 = "secrets" | "paths"; prints "name -> path:line"
    local dir=$1
    local -a names regexes
    if [ "$2" = "secrets" ]; then
        names=(${SECRET_NAME[@]+"${SECRET_NAME[@]}"}); regexes=(${SECRET_REGEX[@]+"${SECRET_REGEX[@]}"})
    else
        names=(${PATH_NAME[@]+"${PATH_NAME[@]}"});   regexes=(${PATH_REGEX[@]+"${PATH_REGEX[@]}"})
    fi
    local had_nc=0
    shopt -q nocasematch && had_nc=1
    shopt -s nocasematch
    local f sz ln line i val low
    while IFS= read -r f; do
        [ -f "$f" ] || continue
        case $f in
            *.png|*.jpg|*.jpeg|*.gif|*.ico|*.pdf|*.zip|*.gz|*.tgz|*.7z|*.rar|*.exe|*.dll|*.so|*.dylib|*.bin|*.woff|*.woff2|*.ttf|*.eot|*.otf|*.mp3|*.mp4|*.mov|*.avi|*.jar|*.class|*.pyc|*.pdb|*.node|*.sqlite|*.sqlite3|*.db) continue ;;
        esac
        sz=$(wc -c <"$f" 2>/dev/null) || continue
        [ "$sz" -le 1048576 ] || continue
        ln=0
        while IFS= read -r line || [ -n "$line" ]; do
            ln=$((ln + 1))
            for i in "${!names[@]}"; do
                if [[ $line =~ ${regexes[$i]} ]]; then
                    val=${BASH_REMATCH[0]}
                    low=$(printf '%s' "$val" | tr '[:upper:]' '[:lower:]')
                    if ! printf '%s' "$low" | grep -Eq "$PLACEHOLDER_REGEX"; then
                        printf '%s -> %s:%s\n' "${names[$i]}" "${f#"$dir"/}" "$ln"
                    fi
                    break
                fi
            done
        done <"$f"
    done < <(scan_targets "$dir")
    [ "$had_nc" -eq 1 ] || shopt -u nocasematch
}

convert_to_slug() {
    # https://github.com/OWNER/REPO(.git) | git@github.com:OWNER/REPO(.git) -> OWNER/REPO
    local s
    s=$(printf '%s' "$1" | sed -E -n 's|.*github\.com[/:]([^/]+)/([^/]+).*$|\1/\2|p') || return 0
    [ -n "$s" ] || return 0
    printf '%s\n' "$s" | sed -E 's/\.git$//; s|/$||'
}

# --- documentation drift ------------------------------------------------------
# Narrow on purpose: root README only, path-shaped tokens only, and no
# generated files, placeholders, URLs or module specifiers. A path that exists
# relative to the README (or the repo root) is not drift.

# One phrasing for "the docs require runtime X", shared with the PowerShell port.
VERSION_CLAIM_RE='(requires?|needs?|minimum( of)?|at least|must (use|run|have))[[:space:]]+(a[[:space:]]+)?(node(\.js)?|python)[[:space:]]*(version[[:space:]]*(is|of)?[[:space:]]*)?(>=|v)?[[:space:]]*[0-9]{1,3}(\.[0-9]+){0,2}'
NPM_BUILTINS=' install i add remove rm uninstall update upgrade global link unlink publish pack init create exec dlx ci audit config cache why outdated run test start stop restart version help '

# Indexed array, not an associative one: stock macOS bash is 3.2.
# Array word expansions are written ${a[@]+"${a[@]}"} everywhere below: bash 3.2
# treats an empty array as unset under `set -u` and exits, and only 4.4 dropped that.
DOC_SEEN=()

doc_seen() {  # $1 target; records it, returns 1 when it was already recorded
    local i=0
    while [ "$i" -lt "${#DOC_SEEN[@]}" ]; do
        [ "${DOC_SEEN[$i]}" = "$1" ] && return 1
        i=$((i + 1))
    done
    DOC_SEEN[${#DOC_SEEN[@]}]=$1
    return 0
}

doc_commands() {  # $1 readme; prints "line<TAB>token<TAB>context"
    [ -f "$1" ] || return 0
    awk '
        {
            # A CRLF README keeps its CR in $0, which would make every token a
            # different path ("docs/guide.md\r") and silently drop the checks
            # that depend on an exact match.
            sub(/\r$/, "")
            ctx=$0
            gsub(/\t/, " ", ctx)
            line=$0
            gsub(/^[ \t]+/, "", line)
            gsub(/[ \t]+$/, "", line)
            print NR "\t" line "\t" ctx
            rest=line
            while (match(rest, /`[^`]*`/)) {
                print NR "\t" substr(rest, RSTART + 1, RLENGTH - 2) "\t" ctx
                rest=substr(rest, RSTART + RLENGTH)
            }
        }
    ' "$1"
}

doc_token() {  # $1 token, $2 line; prints the path token or nothing
    local t=$1 last
    t=${t#"${t%%[![:space:]]*}"}
    while :; do
        case ${t: -1} in
            '.'|','|';'|':'|')'|']'|'}') t=${t%?} ;;
            *) break ;;
        esac
    done
    [ -n "$t" ] || return 0
    [ "${#t}" -le 120 ] || return 0
    case $t in
        *" "*|*"<"*|*">"*|*'$'*|*"{"*|*"}"*|*"*"*|*"|"*|*"("*|*")"*|*"^"*|*"@"*|*"="*|*"#"*) return 0 ;;
    esac
    case $t in
        /*|\\*|~*|-*|http*|git@*|[A-Za-z]:*) return 0 ;;
    esac
    case $t in *://*) return 0 ;; esac
    last=${t##*/}
    case $last in
        *.json|*.yaml|*.yml|*.toml|*.ini|*.cfg|*.env|*.md|*.txt|*.py|*.js|*.ts|*.jsx|*.tsx|*.sh|*.ps1|*.sql|*.csv|*.pem|*.key|*.conf|*.lock|*.html|*.xml|*.vue) ;;
        *) return 0 ;;
    esac
    case $last in *.min.js|*.map) return 0 ;; esac
    case "/$t/" in
        */node_modules/*|*/dist/*|*/build/*|*/out/*|*/target/*|*/coverage/*|*/.venv/*|*/venv/*|*/vendor/*|*/__pycache__/*|*/.next/*) return 0 ;;
    esac
    case $2 in
        *wget*|*curl*|*touch*|*mkdir*|*"cp "*|*"mv "*|*copy*|*move*|*generate*|*produces*|*creates*|*delete*|*remove*|*extension*|*wrote*|*writing*|*download*|*scaffold*|*--out*|*--output*|*output-path*|*"-o "*) return 0 ;;
    esac
    if [[ $2 == *"]("* ]]; then
        case ${2%%']('*} in *"$t"*) return 0 ;; esac
    fi
    case $t in */*) ;; *) return 0 ;; esac
    printf '%s\n' "$t"
}


# Parallel indexed arrays (path, git mode) in git listing order, because
# associative arrays need bash 4. Lookups are linear; a README references far
# fewer paths than a repo tracks.
DOC_TRACKED=()
DOC_TRACKED_MODE=()
DOC_TRACKED_ROOT=""
DOC_TRACKED_STATE=0  # 0 unset, 1 loaded, 2 unavailable (no git or not a repo)

doc_tracked() {  # $1 root; true when the git file list is available
    if [ "$DOC_TRACKED_ROOT" = "$1" ] && [ "$DOC_TRACKED_STATE" -ne 0 ]; then
        [ "$DOC_TRACKED_STATE" -eq 1 ]
        return
    fi
    DOC_TRACKED_ROOT=$1
    DOC_TRACKED=(); DOC_TRACKED_MODE=()
    DOC_TRACKED_STATE=2
    if command -v git >/dev/null 2>&1 && git -C "$1" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        local entry meta path mode
        while IFS= read -r -d '' entry; do
            meta=${entry%%$'\t'*}
            path=${entry#*$'\t'}
            [ -n "$path" ] || continue
            mode=${meta%% *}
            DOC_TRACKED[${#DOC_TRACKED[@]}]=$path
            DOC_TRACKED_MODE[${#DOC_TRACKED_MODE[@]}]=$mode
        done < <(git -C "$1" ls-files -s -z 2>/dev/null)
        DOC_TRACKED_STATE=1
    fi
    [ "$DOC_TRACKED_STATE" -eq 1 ]
}

doc_tracked_has() {  # $1 path; true when git tracks exactly that path
    local i=0
    while [ "$i" -lt "${#DOC_TRACKED[@]}" ]; do
        [ "${DOC_TRACKED[$i]}" = "$1" ] && return 0
        i=$((i + 1))
    done
    return 1
}

doc_tracked_actual() {  # $1 documented path; prints the tracked path, matched case-insensitively
    local i=0
    while [ "$i" -lt "${#DOC_TRACKED[@]}" ]; do
        # doc_missing sets nocasematch, so this quoted compare ignores case.
        if [[ ${DOC_TRACKED[$i]} == "$1" ]]; then
            printf '%s' "${DOC_TRACKED[$i]}"
            return 0
        fi
        i=$((i + 1))
    done
    return 1
}

doc_tracked_mode() {  # $1 path; prints the git mode recorded for that exact path
    local i=0
    while [ "$i" -lt "${#DOC_TRACKED[@]}" ]; do
        if [ "${DOC_TRACKED[$i]}" = "$1" ]; then
            printf '%s' "${DOC_TRACKED_MODE[$i]}"
            return 0
        fi
        i=$((i + 1))
    done
    return 1
}

doc_advisory_path() {  # $1 token; credential stores the secrets check warns about
    # Naming these in a README is advice ("never commit .npmrc"), not a promise
    # that the project ships them, so they are not documentation references.
    # File *types* such as *.pem are deliberately absent: a documented
    # "certs/site.pem" is a real file reference and must still be checked.
    local lower
    lower=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    case $lower in
        .npmrc|.pypirc|.netrc|.git-credentials|id_rsa|id_ed25519) return 0 ;;
        .env|.env.*) return 0 ;;
        .aws/credentials|*/.aws/credentials) return 0 ;;
        .docker/config.json|*/.docker/config.json) return 0 ;;
    esac
    return 1
}

doc_missing() {  # $1 root, $2 readme; prints "kind|file:line|message"
    local root=$1 doc=$2 docdir base ln tok ctx t rel actual trimmed had_nc=0 first=0 case_fix=0 direct=0
    [ -f "$doc" ] || return 0
    docdir=$(dirname "$doc")
    base=${doc#"$root"/}
    DOC_SEEN=()
    shopt -q nocasematch && had_nc=1
    shopt -s nocasematch
    while IFS=$'\t' read -r ln tok ctx; do
        t=$(doc_token "$tok" "$ctx")
        [ -n "$t" ] || continue
        doc_advisory_path "$t" && continue
        first=1
        doc_seen "$t" || first=0
        rel=""; actual=""; case_fix=0
        if [ -e "$root/$t" ]; then
            rel=$t
        elif [ -e "$docdir/$t" ]; then
            rel=${docdir#"$root"}
            rel=${rel#/}
            if [ -n "$rel" ]; then rel="$rel/$t"; else rel=$t; fi
        elif doc_tracked "$root"; then
            actual=$(doc_tracked_actual "$t")
            if [ -n "$actual" ]; then rel=$actual; case_fix=1; fi
        fi
        while [ "${rel#./}" != "$rel" ]; do rel=${rel#./}; done
        if doc_tracked "$root" && [ -n "$rel" ]; then
            actual=$(doc_tracked_actual "$rel")
            if [ "$case_fix" -eq 1 ] || { ! doc_tracked_has "$rel" && [ -n "$actual" ]; }; then
                [ "$first" -eq 1 ] && printf 'case-mismatch|%s:%s|documented path %s differs in case from tracked path %s\n' "$base" "$ln" "$t" "$actual"
                rel=$actual
            elif ! doc_tracked_has "$rel"; then
                [ "$first" -eq 1 ] && printf 'untracked-resource|%s:%s|documentation references a file that exists but is not tracked by git: %s\n' "$base" "$ln" "$t"
                rel=""
            fi
        elif [ "$first" -eq 1 ] && [ -z "$rel" ]; then
            printf 'missing-resource|%s:%s|documentation references a file that does not exist: %s\n' "$base" "$ln" "$t"
        fi
        case $rel in *.sh|*.bash) ;; *) continue ;; esac
        [ "$(doc_tracked_mode "$rel")" = "100644" ] || continue
        trimmed=${ctx#"${ctx%%[![:space:]]*}"}
        trimmed=${trimmed#\$ }
        direct=0
        case $trimmed in
            "./${t#./}"|"./${t#./} "*) direct=1 ;;
        esac
        [ "$direct" -eq 1 ] || continue
        printf 'executable-bit|%s:%s|documented script is invoked directly but is not executable in git: %s\n' "$base" "$ln" "$t"
    done < <(doc_commands "$doc")
    [ "$had_nc" -eq 1 ] || shopt -u nocasematch
}

pkg_scripts() {  # $1 root
    local out
    [ -f "$1/package.json" ] || return 0
    out=$(awk '/"scripts"[[:space:]]*:/{f=1;next} f&&/^[[:space:]]*}/{exit} f' "$1/package.json" 2>/dev/null |
        sed -n 's/^[[:space:]]*"\([^"]*\)"[[:space:]]*:.*/\1/p')
    if [ -z "$out" ]; then
        # One-line "scripts": { ... } object.
        out=$(sed -n 's/.*"scripts"[[:space:]]*:[[:space:]]*{\([^}]*\)}.*/\1/p' "$1/package.json" 2>/dev/null |
            grep -o '"[^"]*"[[:space:]]*:' | sed 's/[[:space:]]*:$//; s/^"//; s/"$//')
    fi
    [ -n "$out" ] && printf '%s\n' "$out"
    return 0
}

pkg_node() {  # $1 root; the engines pin only, never a dependency named "node"
    [ -f "$1/package.json" ] || return 0
    sed -n '/"engines"[[:space:]]*:/,/}/p' "$1/package.json" 2>/dev/null |
        sed -n 's/.*"node"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1
}

version_drift() {  # $1 label, $2 claim, $3 pin; 0 = mismatch
    local label=$1 c p
    c=$(printf '%s' "$2" | grep -oE '^[0-9]+(\.[0-9]+)?' | head -n1)
    p=$(printf '%s' "$3" | grep -oE '[0-9]+(\.[0-9]+)*' | head -n1)
    [ -n "$c" ] && [ -n "$p" ] || return 1
    if [ "$label" = "Node.js" ]; then
        [ "${c%%.*}" != "${p%%.*}" ] && return 0
    else
        [ "$(printf '%s' "$c" | cut -d. -f1-2)" != "$(printf '%s' "$p" | cut -d. -f1-2)" ] && return 0
    fi
    return 1
}

doc_drift() {  # $1 root, $2 readme; prints "kind|source|message"
    local root=$1 doc=$2 base ln tok ctx raw row name verb
    local locked docmgr nlocked pin pinlabel pinksource label claim scripts
    base=${doc#"$root"/}

    doc_missing "$root" "$doc"

    # 1. A documented npm/yarn script the manifest does not define.
    scripts=$(pkg_scripts "$root")
    if [ -n "$scripts" ]; then
        while IFS=$'\t' read -r ln tok ctx; do
            case $tok in
                "npm run "*|"yarn "*|"pnpm "*|"bun run "*) ;;
                *) continue ;;
            esac
            name=$(printf '%s' "$tok" | sed -nE 's/^(npm run|yarn|pnpm|bun run)[[:space:]]+([A-Za-z0-9:._-]+)[[:space:]]*$/\2/p')
            verb=$(printf '%s' "$tok" | sed -nE 's/^(npm run|yarn|pnpm|bun run)[[:space:]]+.*$/\1/p')
            [ -n "$name" ] || continue
            case $NPM_BUILTINS in *" $name "*) continue ;; esac
            printf '%s\n' "$scripts" | grep -qxF "$name" && continue
            printf 'missing-script|%s:%s|documented command %s %s has no matching package.json script\n' "$base" "$ln" "$verb" "$name"
        done < <(doc_commands "$doc")
    fi

    # 2. One Node lockfile but the docs install with another manager.
    locked=""
    [ -f "$root/package-lock.json" ] && locked="$locked npm"
    [ -f "$root/yarn.lock" ]         && locked="$locked yarn"
    [ -f "$root/pnpm-lock.yaml" ]    && locked="$locked pnpm"
    [ -f "$root/bun.lockb" ]         && locked="$locked bun"
    locked=$(printf '%s\n' $locked | awk 'NF && !seen[$0]++' | tr '\n' ' ')
    locked=${locked% }
    nlocked=$(printf '%s\n' "$locked" | wc -w | tr -d ' ')
    if [ "$nlocked" -gt 1 ]; then
        printf 'multi-lockfile|lockfiles|more than one Node lockfile is present: %s\n' "$(printf '%s' "$locked" | sed 's/ /, /g')"
    fi
    docmgr=""
    while IFS=$'\t' read -r ln tok ctx; do
        case $tok in
            "npm install"|"npm install "*|"npm i"|"npm ci") docmgr="$docmgr npm" ;;
            "yarn"|"yarn install")                        docmgr="$docmgr yarn" ;;
            "pnpm install")                               docmgr="$docmgr pnpm" ;;
            "bun install")                                docmgr="$docmgr bun" ;;
        esac
    done < <(doc_commands "$doc")
    docmgr=$(printf '%s\n' $docmgr | awk 'NF && !seen[$0]++' | tr '\n' ' ')
    docmgr=${docmgr% }
    if [ "$nlocked" -eq 1 ] && [ "$(printf '%s\n' "$docmgr" | wc -w | tr -d ' ')" -eq 1 ] &&
       [ "$(printf '%s' "$docmgr" | tr -d ' ')" != "$(printf '%s' "$locked" | tr -d ' ')" ]; then
        printf 'manager-mismatch|%s|%s is the locked package manager, but the documentation installs with %s\n' \
            "$base" "$(printf '%s' "$locked" | tr -d ' ')" "$(printf '%s' "$docmgr" | tr -d ' ')"
    fi

    # 3. A documented runtime requirement that contradicts a manifest pin.
    pin=""; pinlabel=""; pinksource=""
    if [ -f "$root/package.json" ]; then
        pin=$(pkg_node "$root")
        [ -n "$pin" ] && { pinlabel="Node.js"; pinksource="package.json engines"; }
    fi
    if [ -z "$pin" ] && [ -f "$root/.nvmrc" ]; then
        pin=$(tr -d '[:space:]' <"$root/.nvmrc" 2>/dev/null)
        [ -n "$pin" ] && { pinlabel="Node.js"; pinksource=".nvmrc"; }
    fi
    if [ -z "$pin" ] && [ -f "$root/pyproject.toml" ]; then
        pin=$(grep -E '^[[:space:]]*requires-python' "$root/pyproject.toml" 2>/dev/null | head -n1 |
            sed 's/^[^=]*=[[:space:]]*//' | tr -d '"' | tr -d "'" | tr -d '[:space:]')
        [ -n "$pin" ] && { pinlabel="Python"; pinksource="pyproject.toml requires-python"; }
    fi
    if [ -n "$pin" ]; then
        while IFS= read -r row; do
            ln=${row%%:*}; raw=${row#*:}
            claim_text=$(printf '%s' "$raw" | grep -oiE "$VERSION_CLAIM_RE" | head -n1)
            [ -n "$claim_text" ] || continue
            label=$(printf '%s' "$claim_text" | grep -oiE 'node(\.js)?|python' | head -n1 | tr 'A-Z' 'a-z')
            case $label in
                node|node.js) label="Node.js" ;;
                python)       label="Python" ;;
                *)            continue ;;
            esac
            [ "$label" = "$pinlabel" ] || continue
            claim=$(printf '%s' "$claim_text" | grep -oE '[0-9]{1,3}(\.[0-9]+){0,2}' | head -n1)
            [ -n "$claim" ] || continue
            version_drift "$label" "$claim" "$pin" || continue
            printf 'version-mismatch|%s|documentation requires %s %s, but %s pins %s\n' \
                "$base" "$label" "$claim" "$pinksource" "$pin"
        done < <(grep -niE "$VERSION_CLAIM_RE" "$doc" 2>/dev/null || true)
    fi
}

# --- GitHub protections (mirrors gh-guard) ------------------------------------

GUARD_BRANCH=explain; GUARD_DEP=explain; GUARD_SECRET=explain

check_guards() {  # $1 = slug (may be empty)
    GUARD_BRANCH=explain; GUARD_DEP=explain; GUARD_SECRET=explain
    [ -n "$1" ] || return 0
    command -v gh >/dev/null 2>&1 || return 0
    local slug=$1 names bf sf st
    if [ "$APPLY" -eq 0 ]; then
        # Dry run: read-only queries, nothing is changed.
        names=$(gh api "repos/$slug/rulesets" --jq '.[].name' 2>/dev/null) || return 0
        if printf '%s\n' "$names" | grep -qx 'protect-default-branch'; then GUARD_BRANCH=ok; else GUARD_BRANCH=pending; fi
        if gh api "repos/$slug/vulnerability-alerts" >/dev/null 2>&1; then GUARD_DEP=ok; else GUARD_DEP=pending; fi
        st=$(gh api "repos/$slug" --jq '.security_and_analysis.secret_scanning_push_protection.status' 2>/dev/null || true)
        if [ "$st" = "enabled" ]; then GUARD_SECRET=ok; else GUARD_SECRET=pending; fi
    else
        names=$(gh api "repos/$slug/rulesets" --jq '.[].name' 2>/dev/null) || names=""
        if printf '%s\n' "$names" | grep -qx 'protect-default-branch'; then
            GUARD_BRANCH=ok
        else
            bf=$(mktemp); printf '%s' "$BRANCH_JSON" >"$bf"
            if gh api -X POST "repos/$slug/rulesets" --input "$bf" >/dev/null 2>&1; then GUARD_BRANCH=ok; else GUARD_BRANCH=plan-limited; fi
            rm -f "$bf"
        fi
        if gh api -X PUT "repos/$slug/vulnerability-alerts" --silent >/dev/null 2>&1; then GUARD_DEP=ok; else GUARD_DEP=unavailable; fi
        sf=$(mktemp); printf '%s' "$SECRET_JSON" >"$sf"
        st=$(gh api -X PATCH "repos/$slug" --input "$sf" 2>/dev/null --jq '.security_and_analysis.secret_scanning_push_protection.status' || true)
        if [ "$st" = "enabled" ]; then GUARD_SECRET=ok; else GUARD_SECRET=manual; fi
        rm -f "$sf"
    fi
}

show_guard() {  # $1 label, $2 state, $3 ok-text
    [ "$JSON_OUT" -eq 1 ] && return 0
    local label=$1 state=$2 oktext=$3 msg="" color="$C_WARN" sym="!"
    case $state in
        ok)           msg=$oktext ;;
        pending)      msg="would enable (use --apply)" ;;
        plan-limited) msg="plan-limited (private needs GitHub Pro)" ;;
        unavailable)  msg="unavailable" ;;
        manual)       msg="needs one click (Settings > Advanced Security)" ;;
    esac
    if [ "$state" = "ok" ]; then color="$C_OK"; sym="+"; fi
    printf '%s[%s]%s %-19s: %s\n' "$color" "$sym" "$C_OFF" "$label" "$msg"
}

show_guards() {
    [ "$JSON_OUT" -eq 1 ] && return 0
    if [ "$GUARD_BRANCH" = "explain" ]; then
        warn "gh not usable here (missing, no GitHub remote, or repo unreachable) - enable manually in repo Settings:"
        printf '    Branches > Rules > Rulesets: block force-push and default-branch deletion\n'
        printf '    Advanced Security: Dependabot alerts + secret scanning push protection\n'
        return 0
    fi
    local oktext="already enabled"
    [ "$APPLY" -eq 1 ] && oktext="enabled"
    show_guard "branch rules"      "$GUARD_BRANCH" "$oktext"
    show_guard "dependabot alerts" "$GUARD_DEP"    "$oktext"
    show_guard "secret push block" "$GUARD_SECRET" "$oktext"
}

# --- launch checklist ---------------------------------------------------------

build_checklist() {
    # $1=is_repo(0/1) $2=readme $3=license $4=gitignore $5=metadata
    # $6=secrets_count $7=paths_count $8=env_note, then pending guard items.
    local is_repo=$1 readme=$2 license=$3 gitignore=$4 metadata=$5 secrets_n=$6 paths_n=$7 env_note=$8
    CHECKLIST=()
    [ "$is_repo" = "1" ]   || CHECKLIST+=("Run git init in this folder")
    [ -n "$readme" ]       || CHECKLIST+=("Write a README.md (what it is, how to run it)")
    [ -n "$license" ]      || CHECKLIST+=("Add a LICENSE (https://choosealicense.com)")
    [ -n "$gitignore" ]    || CHECKLIST+=("Create a .gitignore")
    [ -n "$metadata" ]     || CHECKLIST+=("Add project metadata (package.json, pyproject.toml, go.mod, ...)")
    [ "$secrets_n" -eq 0 ] || CHECKLIST+=("Remove or move the $secrets_n likely secret(s) out of tracked files; rotate any key that was ever pushed")
    [ -n "$env_note" ]     && CHECKLIST+=("Ignore .env before the first push")
    [ "$paths_n" -eq 0 ]   || CHECKLIST+=("Replace $paths_n personal/machine-specific path(s) with portable ones")
    shift 8 2>/dev/null || true  # drop the eight fixed args, keep pending items
    local g
    for g in "$@"; do CHECKLIST+=("$g"); done
    [ "${#CHECKLIST[@]}" -gt 0 ] || CHECKLIST+=("All clear - give the repo a final read-through, then publish when ready")
}

# --- machine-readable output --------------------------------------------------

F_CAT=(); F_SEV=(); F_MSG=(); F_SRC=(); F_KIND=()

finding_add() {  # category severity message source kind
    F_CAT+=("$1"); F_SEV+=("$2"); F_MSG+=("$3"); F_SRC+=("$4"); F_KIND+=("$5")
}

json_root() {  # $1 path as this shell sees it; prints a native path for JSON consumers
    # Git Bash and Cygwin report /c/..., or /tmp/... with no drive at all. A
    # consumer of the JSON needs the native form, which is also what the
    # PowerShell port prints for the same folder. The terminal output keeps the
    # shell's own path, because that is what the user typed against.
    if command -v cygpath >/dev/null 2>&1; then
        local native
        if native=$(cygpath -w "$1" 2>/dev/null) && [ -n "$native" ]; then
            printf '%s' "$native"
            return 0
        fi
    fi
    printf '%s' "$1"
}

emit_json() {  # $1 root, $2 is_repo, $3 exit code
    local root=$1 is_repo=$2 code=$3 i n
    F_CAT=(); F_SEV=(); F_MSG=(); F_SRC=(); F_KIND=()
    if [ "$is_repo" -eq 0 ]; then
        finding_add "repository" "error" "not a Git repository (.git not found)" "" ""
    fi
    [ -n "$F_README" ]    || finding_add "project-files" "warning" "README not found" "" ""
    [ -n "$F_LICENSE" ]   || finding_add "project-files" "warning" "LICENSE not found" "" ""
    [ -n "$F_GITIGNORE" ] || finding_add "project-files" "warning" ".gitignore not found" "" ""
    [ -n "$F_METADATA" ]  || finding_add "project-files" "warning" "no project metadata (package.json, pyproject.toml, go.mod, ...)" "" ""
    local h kind src msg
    for h in ${doc_issues[@]+"${doc_issues[@]}"}; do
        kind=${h%%|*}; src=${h#*|}; msg=${src#*|}; src=${src%%|*}
        finding_add "documentation" "warning" "$msg" "$src" "$kind"
    done
    for h in ${secret_hits[@]+"${secret_hits[@]}"}; do
        src=${h#* -> }
        [ "$src" = "$h" ] && src=""
        finding_add "secrets" "error" "possible secret: $h" "$src" ""
    done
    [ -n "$env_note" ] && finding_add "environment" "warning" "$env_note" ".env" ""
    for h in ${local_sensitive[@]+"${local_sensitive[@]}"}; do
        finding_add "secrets" "warning" "sensitive local file is untracked and not ignored: $h" "$h" ""
    done
    for h in ${path_hits[@]+"${path_hits[@]}"}; do
        src=${h#* -> }
        [ "$src" = "$h" ] && src=""
        finding_add "personal-paths" "warning" "personal path: $h" "$src" ""
    done

    printf '{\n'
    printf '  "tool": "github-project-launch-kit",\n'
    printf '  "version": "%s",\n' "$(json_escape "$VERSION")"
    printf '  "root": "%s",\n' "$(json_escape "$(json_root "$root")")"
    printf '  "mode": "%s",\n' "$([ "$APPLY" -eq 1 ] && printf apply || printf dry-run)"
    printf '  "strict": %s,\n' "$([ "$STRICT" -eq 1 ] && printf true || printf false)"
    printf '  "isGitRepo": %s,\n' "$([ "$is_repo" -eq 1 ] && printf true || printf false)"
    printf '  "guards": {"branch": "%s", "dependabot": "%s", "secretPush": "%s"},\n' \
        "$(json_escape "$GUARD_BRANCH")" "$(json_escape "$GUARD_DEP")" "$(json_escape "$GUARD_SECRET")"
    printf '  "findings": ['
    n=${#F_CAT[@]}
    for ((i = 0; i < n; i++)); do
        [ "$i" -eq 0 ] && printf '\n' || printf ',\n'
        printf '    {"category": "%s", "severity": "%s", "message": "%s", "source": "%s", "kind": "%s"}' \
            "$(json_escape "${F_CAT[$i]}")" "$(json_escape "${F_SEV[$i]}")" \
            "$(json_escape "${F_MSG[$i]}")" "$(json_escape "${F_SRC[$i]}")" "$(json_escape "${F_KIND[$i]}")"
    done
    [ "$n" -gt 0 ] && printf '\n'
    printf '  ],\n'
    printf '  "checklist": ['
    n=${#CHECKLIST[@]}
    for ((i = 0; i < n; i++)); do
        [ "$i" -eq 0 ] && printf '\n' || printf ',\n'
        printf '    "%s"' "$(json_escape "${CHECKLIST[$i]}")"
    done
    [ "$n" -gt 0 ] && printf '\n'
    printf '  ],\n'
    printf '  "exitCode": %s\n' "$code"
    printf '}\n'
}

# --- main ---------------------------------------------------------------------

main() {
    command -v git >/dev/null 2>&1 || { err "git not found - https://git-scm.com"; exit 1; }
    while [ $# -gt 0 ]; do
        case "$1" in
            --path)    [ -n "${2:-}" ] || usage; TARGET="$2"; shift 2 ;;
            --apply)   APPLY=1; shift ;;
            --dry-run) shift ;;  # dry-run is already the default; accepted for explicitness
            --strict)  STRICT=1; shift ;;
            --json)    JSON_OUT=1; shift ;;
            -h|--help) usage ;;
            *)         echo "unknown arg: $1" >&2; usage ;;
        esac
    done
    local root
    root=$(cd "$TARGET" 2>/dev/null && pwd) || { err "folder not found: $TARGET"; exit 1; }

    ui 'GitHub Project Launch Kit'
    ui "version: $VERSION"
    ui "folder : $root"
    if [ "$APPLY" -eq 1 ]; then ui 'mode   : apply'
    else ui 'mode   : dry run (nothing will be changed)'; fi

    # 1. Repository
    section "Repository"
    local is_repo=0
    if is_git_repo "$root"; then is_repo=1; ok "Git repository detected"
    else err "not a Git repository (.git not found)"; fi

    # 2. Project files
    section "Project files"
    find_project_files "$root"
    if [ -n "$F_README" ];    then ok "README: $F_README";          else warn "README not found"; fi
    if [ -n "$F_LICENSE" ];   then ok "LICENSE: $F_LICENSE";        else warn "LICENSE not found"; fi
    if [ -n "$F_GITIGNORE" ]; then ok ".gitignore present";         else warn ".gitignore not found"; fi
    if [ -n "$F_METADATA" ];  then ok "project metadata: $F_METADATA"; else warn "no project metadata (package.json, pyproject.toml, go.mod, ...)"; fi

    # 3. Documentation drift (missing documented files / manifest conflicts)
    section "Documentation"
    local -a doc_issues=()
    if [ -n "$F_README" ]; then
        while IFS= read -r h; do [ -n "$h" ] && doc_issues+=("$h"); done < <(doc_drift "$root" "$root/$F_README")
        if [ "${#doc_issues[@]}" -eq 0 ]; then
            ok "documentation matches the project"
        else
            local kind src msg
            for h in ${doc_issues[@]+"${doc_issues[@]}"}; do
                kind=${h%%|*}; src=${h#*|}; msg=${src#*|}; src=${src%%|*}
                warn "$msg [$src]"
            done
        fi
    else
        warn "no README to check for documented setup drift"
    fi

    # 4. Secrets & personal paths
    section "Secrets & personal paths"
    local -a secret_hits=() path_hits=() local_sensitive=()
    local h
    while IFS= read -r h; do [ -n "$h" ] && secret_hits+=("$h"); done < <(find_matches "$root" "secrets")
    while IFS= read -r h; do [ -n "$h" ] && path_hits+=("$h");   done < <(find_matches "$root" "paths")
    while IFS= read -r h; do [ -n "$h" ] && local_sensitive+=("$h"); done < <(find_local_sensitive "$root")
    local env_note; env_note=$(check_env_note "$root")

    if [ "${#secret_hits[@]}" -gt 0 ]; then
        for h in ${secret_hits[@]+"${secret_hits[@]}"}; do err "possible secret: $h"; done
    else
        ok "no obvious secrets in tracked files"
    fi
    [ -n "$env_note" ] && warn "$env_note"
    for h in ${local_sensitive[@]+"${local_sensitive[@]}"}; do warn "sensitive local file is untracked and not ignored: $h"; done
    if [ "${#path_hits[@]}" -gt 0 ]; then
        for h in ${path_hits[@]+"${path_hits[@]}"}; do warn "personal path: $h"; done
    else
        ok "no personal paths found"
    fi

    # 5. GitHub protections
    section "GitHub protections"
    local slug=""
    if [ "$is_repo" -eq 1 ]; then
        local url; url=$(git -C "$root" remote get-url origin 2>/dev/null || true)
        slug=$(convert_to_slug "$url")
    fi
    check_guards "$slug"
    show_guards

    # 5. Launch checklist
    section "Launch checklist"
    local -a pending=()
    [ "$GUARD_BRANCH" = "pending" ]      && pending+=("Enable branch rules (block force-push + default-branch deletion)")
    [ "$GUARD_BRANCH" = "plan-limited" ] && pending+=("Branch rules: private repo needs GitHub Pro, or add branch protection manually")
    [ "$GUARD_BRANCH" = "explain" ]      && pending+=("Enable branch protection + Dependabot + secret push protection in repo Settings (install the gh CLI to automate)")
    { [ "$GUARD_DEP" = "pending" ] || [ "$GUARD_DEP" = "unavailable" ]; } && pending+=("Turn on Dependabot alerts (Settings > Advanced Security)")
    { [ "$GUARD_SECRET" = "pending" ] || [ "$GUARD_SECRET" = "manual" ]; } && pending+=("Turn on secret scanning push protection (Settings > Advanced Security)")
    local -a doc_items=()
    for h in ${doc_issues[@]+"${doc_issues[@]}"}; do
        src=${h#*|}
        doc_items+=("Fix documentation drift: ${src#*|}")
    done
    for h in ${local_sensitive[@]+"${local_sensitive[@]}"}; do pending+=("Ignore or remove sensitive local file: $h"); done
    build_checklist "$is_repo" "$F_README" "$F_LICENSE" "$F_GITIGNORE" "$F_METADATA" \
        "${#secret_hits[@]}" "${#path_hits[@]}" "$env_note" \
        ${doc_items[@]+"${doc_items[@]}"} ${pending[@]+"${pending[@]}"}
    local item
    for item in ${CHECKLIST[@]+"${CHECKLIST[@]}"}; do ui "  - [ ] $item"; done
    if [ "$APPLY" -eq 1 ]; then
        if [ -e "$root/LAUNCH-CHECKLIST.md" ]; then
            warn "LAUNCH-CHECKLIST.md already exists - left untouched"
        else
            {
                printf '# Launch checklist\n\nGenerated by GitHub Project Launch Kit on %s.\n\n' "$(date +%F)"
                for item in ${CHECKLIST[@]+"${CHECKLIST[@]}"}; do printf -- '- [ ] %s\n' "$item"; done
            } >"$root/LAUNCH-CHECKLIST.md"
            ok "wrote LAUNCH-CHECKLIST.md"
        fi
    fi

    local local_warn=0
    [ -n "$F_README" ]    || local_warn=$((local_warn + 1))
    [ -n "$F_LICENSE" ]   || local_warn=$((local_warn + 1))
    [ -n "$F_GITIGNORE" ] || local_warn=$((local_warn + 1))
    [ -n "$F_METADATA" ]  || local_warn=$((local_warn + 1))
    [ -n "$env_note" ]    && local_warn=$((local_warn + 1))
    local_warn=$((local_warn + ${#doc_issues[@]} + ${#path_hits[@]} + ${#local_sensitive[@]}))
    local code=0
    if [ "$is_repo" -eq 0 ] || [ "${#secret_hits[@]}" -gt 0 ]; then code=1
    elif [ "$STRICT" -eq 1 ] && [ "$local_warn" -gt 0 ]; then code=2
    fi

    ui ''
    if [ "$APPLY" -eq 1 ]; then ok "Done. Nothing was deleted, force-pushed or published."
    else warn "dry run - nothing changed. Re-run with --apply to enable guards and write LAUNCH-CHECKLIST.md."; fi
    if [ "$STRICT" -eq 1 ]; then
        if [ "$code" -eq 2 ]; then warn "strict: $local_warn local finding(s) remain"
        elif [ "$code" -eq 0 ]; then ok "strict: no actionable local findings"
        fi
    fi

    [ "$JSON_OUT" -eq 1 ] && emit_json "$root" "$is_repo" "$code"
    exit "$code"
}

# --- entry point --------------------------------------------------------------
# Run only when invoked directly; skipped when sourced by the tests.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
