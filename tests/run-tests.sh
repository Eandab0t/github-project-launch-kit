#!/usr/bin/env bash
# Focused tests for the launch-kit checks. No test framework, no dependencies.
# Run: bash tests/run-tests.sh

set -u

# Source the script: defines the check functions, skips the main run.
. "$(dirname "$0")/../launch-kit.sh"

p=0; f=0
okmsg()   { p=$((p+1)); printf 'ok   - %s\n' "$1"; }
failmsg() { f=$((f+1)); printf 'FAIL - %s\n' "$1"; }
assert_eq()       { if [ "$2" = "$3" ]; then okmsg "$1"; else failmsg "$1 (got: $2)"; fi; }
assert_match()    { if printf '%s' "$2" | grep -q "$3"; then okmsg "$1"; else failmsg "$1"; fi; }
assert_no_match() { if printf '%s' "$2" | grep -q "$3"; then failmsg "$1"; else okmsg "$1"; fi; }
assert_true()     { local n=$1; shift; if "$@" >/dev/null 2>&1; then okmsg "$n"; else failmsg "$n"; fi; }
assert_false()    { local n=$1; shift; if "$@" >/dev/null 2>&1; then failmsg "$n"; else okmsg "$n"; fi; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/launch-kit-tests.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/plain" "$tmp/repo/.git" "$tmp/empty" "$tmp/full" "$tmp/sec" "$tmp/pp" "$tmp/envd"

# --- 1. git repository detection ------------------------------------------------
assert_false "plain folder is not a git repo" is_git_repo "$tmp/plain"
assert_true  "folder with .git is a git repo" is_git_repo "$tmp/repo"

# --- 2. project file detection --------------------------------------------------
find_project_files "$tmp/empty"
assert_eq "empty folder: README missing"     "" "$F_README"
assert_eq "empty folder: LICENSE missing"    "" "$F_LICENSE"
assert_eq "empty folder: .gitignore missing" "" "$F_GITIGNORE"
assert_eq "empty folder: no metadata"        "" "$F_METADATA"

printf 'hi\n'            >"$tmp/full/README.md"
printf 'MIT\n'           >"$tmp/full/LICENSE"
printf 'node_modules\n'  >"$tmp/full/.gitignore"
printf '{}\n'            >"$tmp/full/package.json"
find_project_files "$tmp/full"
assert_eq "README found"                      "README.md"    "$F_README"
assert_eq "LICENSE found"                     "LICENSE"      "$F_LICENSE"
assert_eq ".gitignore found"                  ".gitignore"   "$F_GITIGNORE"
assert_eq "package.json detected as metadata" "package.json" "$F_METADATA"

# --- 3. .env exposure note ------------------------------------------------------
printf 'SECRET=1\n' >"$tmp/envd/.env"
find_project_files "$tmp/envd"
assert_match ".env without .gitignore flagged" "$(check_env_note "$tmp/envd")" "no .gitignore"
printf '.env\n' >"$tmp/envd/.gitignore"
find_project_files "$tmp/envd"
assert_eq ".env covered by .gitignore passes" "" "$(check_env_note "$tmp/envd")"

# --- 4. secret detection --------------------------------------------------------
# Fake credentials, assembled at run time so this file never contains a
# pattern-matching literal (keeps secret scanners quiet about the tests).
aws_key="AKIA""ABCDEFGHIJKLMNOP"
aws_secret="wJalrXUtnFEMI/""K7MDENG/bPxRfiCY"
private_key="-----BEGIN ""RSA PRIVATE KEY-----"
gh_token="ghp_""abcdefghijklmnopqrstuvwxyz123456"
printf 'aws key %s here\n'                       "$aws_key"    >"$tmp/sec/config.txt"
cred_line="aws_secret_access_""key = $aws_secret"
printf '%s\n'                                    "$cred_line"  >"$tmp/sec/aws-secret.txt"
printf -- '%s\nabc\n'                            "$private_key" >"$tmp/sec/id_rsa"
printf 'my token is %s\n'                        "$gh_token"   >"$tmp/sec/notes.md"
printf 'just regular text, nothing to see\n'     >"$tmp/sec/clean.txt"
printf 'API_KEY = "YOUR_EXAMPLE_KEY_HERE"\n'     >"$tmp/sec/placeholder.txt"
stripe_key="sk_""live_""51H8xQ2eZvKYlo2C"
npm_token="npm_""abcdefghijklmnopqrstuvwxyz0123456789"
printf 'charge with %s\n' "$stripe_key"                    >"$tmp/sec/stripe.txt"
printf '//registry.npmjs.org/:_authToken=%s\n' "$npm_token" >"$tmp/sec/npmrc.txt"
printf 'run npm_install_please now\n'                      >"$tmp/sec/npm-word.txt"
printf 'api_key=$MY_API_TOKEN\n'                           >"$tmp/sec/ref.txt"
hits=$(find_matches "$tmp/sec" "secrets")
assert_match    "AWS access key detected"        "$hits" "AWS access key"
assert_match    "credential assignment detected" "$hits" "credential assignment -> aws-secret.txt"
assert_match    "private key detected"           "$hits" "private key block"
assert_match    "GitHub token detected"          "$hits" "GitHub token"
assert_no_match "clean file not flagged"         "$hits" "clean.txt"
assert_no_match "placeholder value not flagged"  "$hits" "placeholder.txt"
assert_match    "Stripe live key detected"        "$hits" "Stripe live key -> stripe.txt"
assert_match    "npm token detected"              "$hits" "npm token -> npmrc.txt"
assert_no_match "npm-like word not flagged"       "$hits" "npm-word.txt"
assert_no_match "variable value not flagged"     "$hits" "ref.txt"

# --- 5. personal path detection -------------------------------------------------
win_user="C:""\Users\ean\Documents\report.docx"
unix_home="/ho""me/alice/build.log"
printf 'see %s\n'             "$win_user"  >"$tmp/pp/a.txt"
printf 'logs at %s\n'         "$unix_home" >"$tmp/pp/b.txt"
printf 'portable relative path ./data\n'   >"$tmp/pp/c.txt"
phits=$(find_matches "$tmp/pp" "paths")
assert_match    "Windows user path detected" "$phits" "Windows user path -> a.txt"
assert_match    "Unix home path detected"    "$phits" "Unix home path -> b.txt"
assert_no_match "relative path not flagged"  "$phits" "c.txt"

# --- 6. GitHub slug parsing -----------------------------------------------------
assert_eq "https URL parsed"   "ean/api" "$(convert_to_slug "https://github.com/ean/api.git")"
assert_eq "ssh URL parsed"     "ean/api" "$(convert_to_slug "git@github.com:ean/api.git")"
assert_eq "trailing slash ok"  "ean/api" "$(convert_to_slug "https://github.com/ean/api/")"
assert_eq "non-github ignored" ""        "$(convert_to_slug "https://gitlab.com/ean/api.git")"
assert_eq "empty URL ignored"  ""        "$(convert_to_slug "")"

# --- 7. launch checklist --------------------------------------------------------
build_checklist 0 "" "" "" "" 1 0 ""
assert_eq    "checklist: bare folder gets 6 items" "6" "${#CHECKLIST[@]}"
assert_match "checklist: git init suggested"  "$(printf '%s\n' "${CHECKLIST[@]}")" "git init"
assert_match "checklist: license suggested"   "$(printf '%s\n' "${CHECKLIST[@]}")" "LICENSE"
assert_match "checklist: secret item present" "$(printf '%s\n' "${CHECKLIST[@]}")" "secret"
build_checklist 1 README.md LICENSE .gitignore package.json 0 0 ""
assert_eq    "checklist: complete repo gets a single all-clear line" "1" "${#CHECKLIST[@]}"

# --- 8. integration: the real script, dry run -----------------------------------
if command -v git >/dev/null 2>&1; then
    bash "$(dirname "$0")/../launch-kit.sh" --path "$tmp/full" >/dev/null 2>&1
    assert_eq "dry-run on non-repo folder exits 1" "1" "$?"
    bash "$(dirname "$0")/../launch-kit.sh" --path "$tmp/repo" >/dev/null 2>&1
    assert_eq "dry-run on repo fixture exits 0" "0" "$?"
    assert_eq "dry-run wrote no checklist file" "" "$(ls "$tmp/repo/LAUNCH-CHECKLIST.md" 2>/dev/null)"
fi

# --- 9. documentation: missing documented resources -----------------------------
mkdir -p "$tmp/doc/scripts" "$tmp/doc/docs"
cat >"$tmp/doc/README.md" <<'MD'
# Demo

Run `scripts/setup.sh` first.

The API answers `application/json`; config lives in `.env.example`.

Build output goes to `dist/app.js`.

Download the model:

    wget https://example.com/yolo.cfg

Read `docs/guide.md` later.
MD
printf 'PORT=1\n' >"$tmp/doc/.env.example"
doc=$(doc_drift "$tmp/doc" "$tmp/doc/README.md")
assert_match    "doc: missing documented file found"      "$doc" "scripts/setup.sh"
assert_match    "doc: missing doc-relative file found"   "$doc" "docs/guide.md"
assert_no_match "doc: existing dotfile not flagged"      "$doc" ".env.example"
assert_no_match "doc: build output not flagged"          "$doc" "dist/app.js"
assert_no_match "doc: MIME type not flagged"             "$doc" "application/json"
assert_no_match "doc: downloaded file not flagged"       "$doc" "yolo.cfg"

printf 'echo hi\n' >"$tmp/doc/scripts/setup.sh"
printf '# Guide\n' >"$tmp/doc/docs/guide.md"
assert_eq "doc: clean once the documented files exist" "" "$(doc_drift "$tmp/doc" "$tmp/doc/README.md")"

# --- 10. documentation: manifest drift ------------------------------------------
mkdir -p "$tmp/drift"
cat >"$tmp/drift/README.md" <<'MD'
# Drift

Install with `npm install`.

```bash
npm run build:cli
npm run build
yarn global add left-pad
```

This requires Node.js 14 to run.
MD
cat >"$tmp/drift/package.json" <<'JSON'
{
  "name": "drift",
  "engines": { "node": ">=18" },
  "scripts": {
    "build": "tsc",
    "test": "node t.js"
  }
}
JSON
printf '' >"$tmp/drift/yarn.lock"
drift=$(doc_drift "$tmp/drift" "$tmp/drift/README.md")
assert_match    "doc: documented script missing from package.json" "$drift" "npm run build:cli"
assert_no_match "doc: defined script not flagged"                  "$drift" "npm run build$"
assert_no_match "doc: yarn global add not treated as a script"     "$drift" "documented command.*global"
assert_match    "doc: lockfile vs documented manager"              "$drift" "yarn is the locked package manager"
assert_match    "doc: documented runtime contradicts engines"      "$drift" "requires Node.js 14"

# --- 11. documentation: consistent project is clean ------------------------------
mkdir -p "$tmp/clean-doc"
printf '# Clean\n\nRun `npm run build` with Node.js 18.\n' >"$tmp/clean-doc/README.md"
printf '{\n  "engines": { "node": ">=18" },\n  "scripts": { "build": "tsc" }\n}\n' >"$tmp/clean-doc/package.json"
printf '' >"$tmp/clean-doc/package-lock.json"
assert_eq "doc: consistent project has no drift" "" "$(doc_drift "$tmp/clean-doc" "$tmp/clean-doc/README.md")"

printf '\n'
# --- 12. documentation: referenced file exists but is not tracked ----------------
if command -v git >/dev/null 2>&1; then
    gt="$tmp/doc-untracked"
    mkdir -p "$gt/scripts"
    printf '# D\n\nRun `scripts/setup.sh` first.\n' >"$gt/README.md"
    printf 'echo hi\n' >"$gt/scripts/setup.sh"
    git -C "$gt" init -q >/dev/null 2>&1
    git -C "$gt" add README.md >/dev/null 2>&1
    assert_match    "doc: existing but untracked file flagged" "$(doc_drift "$gt" "$gt/README.md")" "not tracked by git: scripts/setup.sh"
    git -C "$gt" add scripts/setup.sh >/dev/null 2>&1
    assert_no_match "doc: tracked file not flagged"            "$(doc_drift "$gt" "$gt/README.md")" "not tracked"
fi
np="$tmp/doc-nogit"
mkdir -p "$np/scripts"
printf '# D\n\nRun `scripts/setup.sh` first.\n' >"$np/README.md"
printf 'x\n' >"$np/scripts/setup.sh"
assert_no_match "doc: untracked check off outside git" "$(doc_drift "$np" "$np/README.md")" "not tracked"

# --- 13. documentation: narrowed-rule coverage -----------------------------------
mkdir -p "$tmp/rules"
cat >"$tmp/rules/README.md" <<'MD'
# Rules

A bare mention of `settings.local.json` is fine.
A map or bundle `assets/app.js.map` and `assets/lib.min.js` is not source.
Link text like `config/example.json` in [a link](https://example.com) is not a promise.
Delete `old/legacy.json` when you are done.
The config extension is `.orbit.yml`.
MD
rules=$(doc_drift "$tmp/rules" "$tmp/rules/README.md")
assert_no_match "doc: bare filename not flagged"      "$rules" "settings.local.json"
assert_no_match "doc: source map ignored"             "$rules" "app.js.map"
assert_no_match "doc: minified bundle ignored"        "$rules" "lib.min.js"
assert_no_match "doc: markdown link text ignored"     "$rules" "config/example.json"
assert_no_match "doc: delete verb not flagged"        "$rules" "legacy.json"
assert_no_match "doc: extension mention not flagged"  "$rules" "orbit.yml"

mkdir -p "$tmp/rules/trim/scripts"
printf '# T\n\nRun `./scripts/setup.sh.` first.\n' >"$tmp/rules/trim/README.md"
assert_match "doc: leading ./ and trailing dot trimmed" \
    "$(doc_drift "$tmp/rules/trim" "$tmp/rules/trim/README.md")" "scripts/setup.sh"

mkdir -p "$tmp/rules/multi"
printf '# M\n\n`npm install`\n' >"$tmp/rules/multi/README.md"
printf '' >"$tmp/rules/multi/yarn.lock"
printf '' >"$tmp/rules/multi/pnpm-lock.yaml"
assert_match "doc: more than one Node lockfile flagged" \
    "$(doc_drift "$tmp/rules/multi" "$tmp/rules/multi/README.md")" "more than one Node lockfile"

mkdir -p "$tmp/rules/nvmrc"
printf '# N\n\nRequires Node.js 18.\n' >"$tmp/rules/nvmrc/README.md"
printf '16\n' >"$tmp/rules/nvmrc/.nvmrc"
assert_match "doc: nvmrc pin vs documented runtime" \
    "$(doc_drift "$tmp/rules/nvmrc" "$tmp/rules/nvmrc/README.md")" "nvmrc pins"

mkdir -p "$tmp/rules/py"
printf '# P\n\nThis project requires Python 3.8.\n' >"$tmp/rules/py/README.md"
printf '[project]\nrequires-python = ">=3.11"\n' >"$tmp/rules/py/pyproject.toml"
assert_match "doc: pyproject pin vs documented runtime" \
    "$(doc_drift "$tmp/rules/py" "$tmp/rules/py/README.md")" "requires-python pins"

mkdir -p "$tmp/rules/oneline"
printf '# O\n\n`npm run build:cli`\n' >"$tmp/rules/oneline/README.md"
printf '{\n  "scripts": { "build": "tsc" }\n}\n' >"$tmp/rules/oneline/package.json"
assert_match "doc: one-line scripts object read" \
    "$(doc_drift "$tmp/rules/oneline" "$tmp/rules/oneline/README.md")" "build:cli"

mkdir -p "$tmp/rules/phrase"
printf '# R\n\nThe minimum Node.js version is 14.\n' >"$tmp/rules/phrase/README.md"
printf '{\n  "engines": { "node": ">=18" }\n}\n' >"$tmp/rules/phrase/package.json"
assert_match "doc: minimum-version phrasing matched" \
    "$(doc_drift "$tmp/rules/phrase" "$tmp/rules/phrase/README.md")" "requires Node.js 14"

mkdir -p "$tmp/rules/must"
printf '# S\n\nYou must use Node 12 here.\n' >"$tmp/rules/must/README.md"
printf '{\n  "engines": { "node": ">=18" }\n}\n' >"$tmp/rules/must/package.json"
assert_match "doc: must-use phrasing matched" \
    "$(doc_drift "$tmp/rules/must" "$tmp/rules/must/README.md")" "requires Node.js 12"

# --- 14. documentation: bash/PowerShell parity fixtures ---------------------------
# Both ports run this same fixture set against one golden file, so a rule that
# drifts in one language only fails here. Regenerate after an intended rule
# change with: UPDATE_PARITY=1 bash tests/run-tests.sh
parity_dir="$(cd "$(dirname "$0")/fixtures/doc-parity" && pwd)"
parity_work="$tmp/parity"
rm -rf "$parity_work"; mkdir -p "$parity_work"
parity_actual=""
for parity_src in "$parity_dir"/*/; do
    [ -d "$parity_src" ] || continue
    parity_src=${parity_src%/}
    parity_name=${parity_src##*/}
    [ -f "$parity_src/README.md" ] || continue
    cp -R "$parity_src" "$parity_work/$parity_name"
    parity_case="$parity_work/$parity_name"
    parity_hits=$(doc_drift "$parity_case" "$parity_case/README.md")
    [ -n "$parity_hits" ] || continue
    while IFS= read -r parity_line; do
        parity_actual+="$parity_name :: $parity_line"$'\n'
    done <<< "$parity_hits"
done
parity_actual=$(printf '%s' "$parity_actual" | tr -d '\r' | sed '/^$/d' | LC_ALL=C sort)
if [ "${UPDATE_PARITY:-0}" = "1" ]; then
    printf '%s\n' "$parity_actual" >"$parity_dir/expected.txt"
fi
parity_expected=$(grep -v '^#' "$parity_dir/expected.txt" 2>/dev/null | tr -d '\r' | sed '/^$/d' | LC_ALL=C sort)
parity_count=$(printf '%s
' "$parity_expected" | sed '/^$/d' | wc -l | tr -d ' ')
assert_true "parity: golden fixture file has findings" test "$parity_count" -ge 6
assert_eq "parity: bash findings match the shared golden fixture file" "$parity_expected" "$parity_actual"

# --- 15. strict mode and JSON ----------------------------------------------------
strict_clean="$tmp/strict-clean"
mkdir -p "$strict_clean"
printf '# Clean\n\nNo setup drift here.\n' >"$strict_clean/README.md"
printf 'MIT\n' >"$strict_clean/LICENSE"
printf 'node_modules\n' >"$strict_clean/.gitignore"
printf '{}\n' >"$strict_clean/package.json"
git -C "$strict_clean" init -q >/dev/null 2>&1
git -C "$strict_clean" add README.md LICENSE .gitignore package.json >/dev/null 2>&1
bash "$PWD/launch-kit.sh" --strict --path "$strict_clean" >/dev/null 2>&1
assert_eq "strict: clean local checks exit 0" "0" "$?"

strict_bad="$tmp/strict-bad"
mkdir -p "$strict_bad"
printf '# Bad\n' >"$strict_bad/README.md"
git -C "$strict_bad" init -q >/dev/null 2>&1
git -C "$strict_bad" add README.md >/dev/null 2>&1
bash "$PWD/launch-kit.sh" --strict --path "$strict_bad" >/dev/null 2>&1
assert_eq "strict: actionable local findings exit 2" "2" "$?"
bash "$PWD/launch-kit.sh" --strict --path "$tmp/plain" >/dev/null 2>&1
assert_eq "strict: non-repo keeps exit 1" "1" "$?"

json_out=$(bash "$PWD/launch-kit.sh" --json --path "$strict_bad")
assert_match "json: tool and version" "$json_out" '"tool": "github-project-launch-kit"'
assert_match "json: project finding" "$json_out" '"category": "project-files"'
assert_match "json: exit code field" "$json_out" '"exitCode": 0'
# A JSON consumer needs a real path, not the /c/... form Git Bash hands the shell.
json_root_line=$(printf '%s\n' "$json_out" | grep '"root"')
if command -v cygpath >/dev/null 2>&1; then
    assert_match    "json: root is a native Windows path" "$json_root_line" '"root": "[A-Za-z]:'
    assert_no_match "json: root is not an MSYS path"      "$json_root_line" '"root": "/'
else
    assert_match "json: root is absolute" "$json_root_line" '"root": "/'
fi

# Cross-port: the same fixture must yield the same native root in both ports.
ps_exe=""
for c in pwsh powershell.exe; do
    if command -v "$c" >/dev/null 2>&1; then ps_exe=$c; break; fi
done
if [ -n "$ps_exe" ] && command -v cygpath >/dev/null 2>&1; then
    ps_args=(-NoProfile)
    case $ps_exe in *powershell*) ps_args+=(-ExecutionPolicy Bypass) ;; esac
    json_ps=$("$ps_exe" "${ps_args[@]}" -File "$PWD/launch-kit.ps1" -Json -Path "$(cygpath -w "$strict_bad")" 2>/dev/null)
    assert_eq "json parity: root matches the PowerShell port" \
        "$(printf '%s\n' "$json_out" | sed -n 's/^  "root": "\(.*\)",$/\1/p')" \
        "$(printf '%s\n' "$json_ps" | sed -n 's/^ *"root": *"\(.*\)",$/\1/p')"
elif [ -n "$ps_exe" ]; then
    printf 'skip - json parity: root across ports (no cygpath to hand PowerShell a Windows path)\n'
else
    printf 'skip - json parity: root across ports (no PowerShell on this machine)\n'
fi
json_nonrepo=$(bash "$PWD/launch-kit.sh" --json --path "$tmp/plain")
assert_match "json: repository error" "$json_nonrepo" '"category": "repository"'
assert_match "json: security exit code" "$json_nonrepo" '"exitCode": 1'
json_secret=$(bash "$PWD/launch-kit.sh" --json --path "$tmp/sec")
assert_match "json: secret finding is redacted name/path" "$json_secret" '"category": "secrets"'
assert_no_match "json: secret value never printed" "$json_secret" "$aws_key"
# The CI self-scan gate must fail on any error-severity finding, not just the
# categories that exist today, and must not pass on a report it cannot read.
selfscan_script="$(cd "$(dirname "$0")" && pwd)/self-scan.sh"
printf '{\n  "tool": "github-project-launch-kit",\n  "findings": [\n    {"category": "personal-paths", "severity": "warning", "message": "advisory"}\n  ]\n}\n' >"$tmp/warn.json"
assert_true "self-scan gate: advisory warnings pass" bash "$selfscan_script" "$tmp/warn.json"
printf '{\n  "tool": "github-project-launch-kit",\n  "findings": [\n    {"category": "a-detector-added-later", "severity": "error", "message": "boom"}\n  ]\n}\n' >"$tmp/err.json"
assert_false "self-scan gate: unknown-category error fails" bash "$selfscan_script" "$tmp/err.json"
: >"$tmp/empty.json"
assert_false "self-scan gate: unreadable report fails" bash "$selfscan_script" "$tmp/empty.json"

# The corpus contract has an offline half: pins, adjudicated rows, and every
# rule id accounted for, so a rule change cannot add findings silently. The
# clone cache adds the scan itself; these offline cases point CORPUS_CACHE at a
# directory that does not exist so they never wait for it.
corpus_check="$(cd "$(dirname "$0")" && pwd)/corpus/check.sh"
corpus_offline_cache="$tmp/no-such-corpus-cache"
assert_true "corpus: pins, rows and rule ids check out" \
    env CORPUS_CACHE="$corpus_offline_cache" bash "$corpus_check"
cp "$PWD/launch-kit.sh" "$tmp/kit-newkind.sh"
printf '%s\n' "" "printf 'brand-new-kind|README.md:1|a rule the corpus never saw\n'" >>"$tmp/kit-newkind.sh"
assert_false "corpus: an unaccounted rule id fails" \
    env CORPUS_CACHE="$corpus_offline_cache" KIT_SH="$tmp/kit-newkind.sh" bash "$corpus_check"
grep -v '^[[:space:]]*#' "$PWD/tests/corpus/repos.txt" | sed '/^$/d' | head -n 26 >"$tmp/repos-26.txt"
assert_false "corpus: a shortened pin list fails" \
    env CORPUS_CACHE="$corpus_offline_cache" CORPUS_REPOS="$tmp/repos-26.txt" bash "$corpus_check"
grep -v ',manager-mismatch,' "$PWD/tests/corpus/expected.csv" >"$tmp/expected-no-mm.csv"
assert_false "corpus: a dropped adjudicated rule id fails" \
    env CORPUS_CACHE="$corpus_offline_cache" CORPUS_EXPECTED="$tmp/expected-no-mm.csv" bash "$corpus_check"

# With the clones present, the scan joins that contract. No cache (a fresh
# clone, a CI runner) skips with a printed reason and never fetches.
corpus_skip_out=$(CORPUS_CACHE="$corpus_offline_cache" bash "$corpus_check" 2>&1)
corpus_skip_rc=$?
assert_eq    "corpus: no clone cache skips with exit 0" "0" "$corpus_skip_rc"
assert_match "corpus: the skip names the missing cache" "$corpus_skip_out" "SKIP cached scan"

corpus_cache="${CORPUS_CACHE:-$PWD/tests/corpus/.cache}"
corpus_cached=0
while read -r c_repo c_sha; do
    [ -n "${c_repo:-}" ] || continue
    [ -d "$corpus_cache/$c_repo/.git" ] && corpus_cached=$((corpus_cached + 1))
done < <(grep -v '^[[:space:]]*#' "$PWD/tests/corpus/repos.txt" | sed '/^$/d')
if [ "$corpus_cached" -eq 27 ]; then
    CORPUS_CACHE="$corpus_cache" bash "$PWD/tests/corpus/run.sh" --no-fetch >"$tmp/corpus-scan.txt" 2>&1
    assert_true "corpus: the cached scan matches expected.csv and kinds.txt" \
        env CORPUS_SCAN="$tmp/corpus-scan.txt" bash "$corpus_check"
    sed 's/yarn is the locked package manager/yarn lockfile exists/' \
        "$PWD/tests/corpus/expected.csv" >"$tmp/csv-drift.csv"
    # This one drives the real path: the scan is re-run against the drifted CSV,
    # so the report itself carries the discrepancy.
    assert_false "corpus: a finding expected.csv no longer holds fails" \
        env CORPUS_CACHE="$corpus_cache" CORPUS_EXPECTED="$tmp/csv-drift.csv" bash "$corpus_check"
    sed 's/^missing-resource *adjudicated/missing-resource not-on-corpus/' \
        "$PWD/tests/corpus/kinds.txt" >"$tmp/kinds-drift.txt"
    assert_false "corpus: a scanned kind declared not-on-corpus fails" \
        env CORPUS_SCAN="$tmp/corpus-scan.txt" CORPUS_KINDS="$tmp/kinds-drift.txt" bash "$corpus_check"
else
    printf 'skip - corpus: cached scan assertions (%s of 27 repos cached)\n' "$corpus_cached"
fi

json_strict=$(bash "$PWD/launch-kit.sh" --json --strict --path "$strict_bad")
assert_match "json: strict flag reported" "$json_strict" '"strict": true'
assert_match "json: strict exit code reported" "$json_strict" '"exitCode": 2'

# --- 16. case mismatches, executable bits, untracked sensitive files -------------
case_repo="$tmp/case"
mkdir -p "$case_repo/docs" "$case_repo/scripts"
printf '# C\n\nSee `Docs/Guide.md`.\n\n    ./scripts/run.sh\n\nRun `scripts/run.sh` first.\n' >"$case_repo/README.md"
printf 'g\n' >"$case_repo/docs/guide.md"
printf 'echo hi\n' >"$case_repo/scripts/run.sh"
git -C "$case_repo" init -q >/dev/null 2>&1
git -C "$case_repo" add README.md docs/guide.md scripts/run.sh >/dev/null 2>&1
case_out=$(doc_drift "$case_repo" "$case_repo/README.md")
assert_match "doc: capitalization mismatch reported" "$case_out" "case-mismatch"
assert_no_match "doc: case mismatch is not also missing" "$case_out" "missing-resource"
assert_match "doc: directly invoked non-executable script reported" "$case_out" "executable-bit"
assert_no_match "doc: prose mention does not trigger executable-bit" "$case_out" "Run.*executable-bit"
git -C "$case_repo" update-index --chmod=+x scripts/run.sh >/dev/null 2>&1
assert_no_match "doc: executable script accepted" "$(doc_drift "$case_repo" "$case_repo/README.md")" "executable-bit"
git -C "$case_repo" update-index --chmod=-x scripts/run.sh >/dev/null 2>&1
printf '# C\n\nSee `docs/guide.md`.\n\n    bash scripts/run.sh\n' >"$case_repo/README.md"
git -C "$case_repo" add README.md >/dev/null 2>&1
interp_out=$(doc_drift "$case_repo" "$case_repo/README.md")
assert_no_match "doc: exact case accepted" "$interp_out" "case-mismatch"
assert_no_match "doc: interpreter invocation accepted" "$interp_out" "executable-bit"

# Advisory credential names are warnings the kit gives, not files it promises:
# the self-scan reported .docker/config.json out of its own README. A genuinely
# missing documented file -- and a missing file *type* such as a .pem -- must
# still be reported, so the fix is in how references are recognised.
advice_repo="$tmp/advice"
mkdir -p "$advice_repo/docs" "$advice_repo/certs"
printf '# A\n\nNever commit `.docker/config.json`, `.npmrc` or `.netrc`.\n\nSee `docs/guide.md`, `docs/missing.md` and `certs/site.pem`.\n' >"$advice_repo/README.md"
printf 'g\n' >"$advice_repo/docs/guide.md"
advice_out=$(doc_drift "$advice_repo" "$advice_repo/README.md")
assert_no_match "doc: advisory credential name is not a missing file" \
    "$advice_out" "does not exist: .docker/config.json"
assert_match "doc: missing documented file still reported" \
    "$advice_out" "does not exist: docs/missing.md"
assert_match "doc: missing documented .pem still reported" \
    "$advice_out" "does not exist: certs/site.pem"

sensitive_repo="$tmp/sensitive"
mkdir -p "$sensitive_repo"
printf '# S\n' >"$sensitive_repo/README.md"
printf 'X=1\n' >"$sensitive_repo/.env.local"
printf 'X=1\n' >"$sensitive_repo/.env.example"
git -C "$sensitive_repo" init -q >/dev/null 2>&1
git -C "$sensitive_repo" add README.md .env.example >/dev/null 2>&1
sens_out=$(find_local_sensitive "$sensitive_repo")
assert_match "secrets: untracked .env.local warned" "$sens_out" ".env.local"
assert_no_match "secrets: example env not warned" "$sens_out" ".env.example"
printf '.env*\n' >"$sensitive_repo/.gitignore"
git -C "$sensitive_repo" add .gitignore >/dev/null 2>&1
assert_eq "secrets: ignored local file not warned" "" "$(find_local_sensitive "$sensitive_repo")"

# Credential stores, which are what actually leaks a working token.
cred_repo="$tmp/credrepo"
mkdir -p "$cred_repo/.aws" "$cred_repo/.docker" "$cred_repo/nested/.aws"
printf '# C\n' >"$cred_repo/README.md"
printf 'https://user:pass@github.com\n' >"$cred_repo/.git-credentials"
printf 'machine api.github.com login me password x\n' >"$cred_repo/.netrc"
printf '[default]\naws_access_key_id = X\n' >"$cred_repo/.aws/credentials"
printf '[default]\nregion = eu\n' >"$cred_repo/.aws/config"
printf '{"auths":{}}\n' >"$cred_repo/.docker/config.json"
printf 'nested\n' >"$cred_repo/nested/.aws/credentials"
printf 'x\n' >"$cred_repo/bundle.p12"
printf 'x\n' >"$cred_repo/bundle.pfx"
printf '{}\n' >"$cred_repo/config.json"
printf 'X=1\n' >"$cred_repo/.env.example"
git -C "$cred_repo" init -q >/dev/null 2>&1
git -C "$cred_repo" add README.md .aws/config config.json .env.example >/dev/null 2>&1
cred_out=$(find_local_sensitive "$cred_repo")
assert_match    "secrets: .git-credentials flagged"         "$cred_out" "^\.git-credentials$"
assert_match    "secrets: .netrc flagged"                   "$cred_out" "^\.netrc$"
assert_match    "secrets: .aws/credentials flagged"         "$cred_out" "^\.aws/credentials$"
assert_match    "secrets: nested .aws/credentials flagged"  "$cred_out" "^nested/\.aws/credentials$"
assert_match    "secrets: .docker/config.json flagged"      "$cred_out" "^\.docker/config\.json$"
assert_match    "secrets: p12 bundle flagged"               "$cred_out" "bundle\.p12"
assert_match    "secrets: pfx bundle flagged"                "$cred_out" "bundle\.pfx"
assert_no_match "secrets: .aws/config not flagged"          "$cred_out" "^\.aws/config$"
assert_no_match "secrets: root config.json not flagged"     "$cred_out" "^config\.json$"
assert_no_match "secrets: example env not flagged"          "$cred_out" "env.example"

# --- 17. GitHub guards through a fake gh -----------------------------------------
# The only code that can change a user's repo settings. A stand-in gh on PATH
# records every call and any --input body, then answers from GH_FAKE_* knobs, so
# nothing here reaches GitHub and the payloads can be compared byte for byte.
# The canonical payloads below are gh-guard's: change them only when gh-guard
# changes, not when this tool does.
gh_guard_branch='{"name":"protect-default-branch","target":"branch","enforcement":"active","conditions":{"ref_name":{"include":["~DEFAULT_BRANCH"],"exclude":[]}},"bypass_actors":[],"rules":[{"type":"deletion"},{"type":"non_fast_forward"}]}'
gh_guard_secret='{"security_and_analysis":{"secret_scanning_push_protection":{"status":"enabled"}}}'

fakebin="$tmp/fakebin"
mkdir -p "$fakebin" "$tmp/emptybin"
cat >"$fakebin/gh" <<'FAKE_GH'
#!/usr/bin/env bash
# Test stand-in for the gh CLI: records argv plus any --input body, then answers
# from GH_FAKE_* knobs. Never contacts GitHub.
set -u
printf '%s\n' "$*" >>"$GH_FAKE_LOG"
prev=""
for a in "$@"; do
    if [ "$prev" = "--input" ] && [ -f "$a" ]; then
        printf 'BODY %s\n' "$(cat "$a")" >>"$GH_FAKE_LOG"
    fi
    prev=$a
done
url=""; method=""; prev=""
for a in "$@"; do
    [ "$prev" = "-X" ] && method=$a
    case $a in repos/*) url=$a ;; esac
    prev=$a
done
case $url in
    */rulesets)
        [ "$method" = POST ] && { [ "${GH_FAKE_POST:-ok}" = ok ] && exit 0; exit 1; }
        [ "${GH_FAKE_RULESETS_ERR:-0}" = 1 ] && exit 1
        printf '%s\n' "${GH_FAKE_RULESETS:-}"
        exit 0 ;;
    */vulnerability-alerts)
        [ "$method" = PUT ] && { [ "${GH_FAKE_DEP_PUT:-ok}" = ok ] && exit 0; exit 1; }
        [ "${GH_FAKE_DEP:-0}" = 1 ] && exit 0
        exit 1 ;;
    repos/*)
        if [ "$method" = PATCH ]; then
            [ "${GH_FAKE_PATCH:-enabled}" = enabled ] && { printf 'enabled\n'; exit 0; }
            printf 'disabled\n'
            exit 0
        fi
        printf '%s\n' "${GH_FAKE_STATUS:-disabled}"
        exit 0 ;;
esac
exit 0
FAKE_GH
chmod +x "$fakebin/gh"

# Only the fake gh is on PATH for these tests, so a real CLI can never fire.
guard_bin="$fakebin:/usr/bin:/bin"
guard_log="$tmp/guard-calls"
gh_fake_reset() {
    export GH_FAKE_RULESETS="" GH_FAKE_RULESETS_ERR=0 GH_FAKE_DEP=0 \
           GH_FAKE_POST=ok GH_FAKE_DEP_PUT=ok GH_FAKE_PATCH=enabled GH_FAKE_STATUS=disabled
}
guard_run() {  # $1=slug $2=apply(0/1); leaves the states in GUARD_*
    : >"$guard_log"
    local save_path=$PATH save_apply=$APPLY
    PATH=$guard_bin; APPLY=$2
    export GH_FAKE_LOG="$guard_log"
    check_guards "$1"
    PATH=$save_path; APPLY=$save_apply
}
guard_calls()  { awk '!/^BODY/ { n++ } END { print n + 0 }' "$guard_log"; }
guard_bodies() { awk '/^BODY/  { n++ } END { print n + 0 }' "$guard_log"; }
guard_body()   { awk -v n="$1" '/^BODY / { i++; if (i == n) { sub(/^BODY /, ""); print } }' "$guard_log"; }

guard_save_path=$PATH; guard_save_apply=$APPLY

# Dry run: read-only queries only, even when everything is already enabled.
gh_fake_reset
export GH_FAKE_RULESETS="protect-default-branch" GH_FAKE_DEP=1 GH_FAKE_STATUS=enabled
guard_run "owner/repo" 0
assert_eq "guards(dry): enabled ruleset reported"       "ok" "$GUARD_BRANCH"
assert_eq "guards(dry): enabled dependabot reported"    "ok" "$GUARD_DEP"
assert_eq "guards(dry): enabled secret push reported"   "ok" "$GUARD_SECRET"
assert_eq "guards(dry): three calls and no payloads"    "3 0" "$(guard_calls) $(guard_bodies)"
assert_no_match "guards(dry): no mutating call"        "$(cat "$guard_log")" " -X "

gh_fake_reset
guard_run "owner/repo" 0
assert_eq "guards(dry): missing ruleset is pending"     "pending" "$GUARD_BRANCH"
assert_eq "guards(dry): off dependabot is pending"      "pending" "$GUARD_DEP"
assert_eq "guards(dry): off secret push is pending"     "pending" "$GUARD_SECRET"

gh_fake_reset
export GH_FAKE_RULESETS_ERR=1
guard_run "owner/repo" 0
assert_eq "guards(dry): unreachable repo falls back to explain"  "explain" "$GUARD_BRANCH"
assert_eq "guards(dry): one query when the repo is unreachable" "1" "$(guard_calls)"

# Apply: the exact payloads gh-guard sends, and only three calls.
gh_fake_reset
guard_run "owner/repo" 1
assert_eq "guards(apply): ruleset enabled"              "ok" "$GUARD_BRANCH"
assert_eq "guards(apply): dependabot enabled"           "ok" "$GUARD_DEP"
assert_eq "guards(apply): secret push enabled"          "ok" "$GUARD_SECRET"
assert_eq "guards(apply): payload equals the gh-guard ruleset" \
    "$gh_guard_branch" "$(guard_body 1)"
assert_eq "guards(apply): payload equals the gh-guard secret body" \
    "$gh_guard_secret" "$(guard_body 2)"
assert_eq "guards(apply): ruleset constant is the canonical one" "$gh_guard_branch" "$BRANCH_JSON"
assert_eq "guards(apply): secret constant is the canonical one"  "$gh_guard_secret" "$SECRET_JSON"
assert_match "guards(apply): posts to the rulesets endpoint" "$(cat "$guard_log")" "POST repos/owner/repo/rulesets"
assert_match "guards(apply): puts vulnerability alerts"     "$(cat "$guard_log")" "PUT repos/owner/repo/vulnerability-alerts"
assert_match "guards(apply): patches the repo for secret push" "$(cat "$guard_log")" "PATCH repos/owner/repo --input"

# Apply on a hardened repo: the existing ruleset is reused, never re-posted.
gh_fake_reset
export GH_FAKE_RULESETS="protect-default-branch" GH_FAKE_DEP=1 GH_FAKE_STATUS=enabled
guard_run "owner/repo" 1
assert_eq "guards(apply): existing ruleset is kept"     "ok" "$GUARD_BRANCH"
assert_no_match "guards(apply): existing ruleset not re-posted" "$(cat "$guard_log")" "POST"
assert_eq "guards(apply): one query, one put, one patch"    "3 1" "$(guard_calls) $(guard_bodies)"
assert_eq "guards(apply): only the secret payload is sent" "$gh_guard_secret" "$(guard_body 1)"

# Apply where GitHub refuses: the states must say so instead of claiming success.
gh_fake_reset
export GH_FAKE_POST=fail GH_FAKE_DEP_PUT=fail GH_FAKE_PATCH=disabled
guard_run "owner/repo" 1
assert_eq "guards(apply): refused ruleset is plan-limited" "plan-limited" "$GUARD_BRANCH"
assert_eq "guards(apply): refused dependabot is unavailable" "unavailable" "$GUARD_DEP"
assert_eq "guards(apply): refused secret push is manual"    "manual" "$GUARD_SECRET"

# No slug, and no gh at all: nothing is queried or changed.
gh_fake_reset
guard_run "" 1
assert_eq "guards: no GitHub remote stays explain"      "explain" "$GUARD_BRANCH"
assert_eq "guards: no calls without a remote"           "0" "$(guard_calls)"
: >"$guard_log"
APPLY=1 PATH="$tmp/emptybin" check_guards "owner/repo"
assert_eq "guards: missing gh stays explain"            "explain" "$GUARD_BRANCH"
assert_eq "guards: missing gh makes no call"            "0" "$(guard_calls)"

PATH=$guard_save_path; APPLY=$guard_save_apply
unset GH_FAKE_LOG GH_FAKE_RULESETS GH_FAKE_RULESETS_ERR GH_FAKE_DEP GH_FAKE_POST GH_FAKE_DEP_PUT GH_FAKE_PATCH GH_FAKE_STATUS

# --- 18. the shipped script stays within bash 3.2 ---------------------------------
# The README promises stock macOS (bash 3.2), where a bash-4-only construct is a
# hard crash. This greps the script itself so a later edit cannot slip one in.
kit_src=$PWD/launch-kit.sh
bash4_hits=$(grep -nE 'declare -A|local -A|declare -n |local -n |mapfile|readarray|\[\[ -v |&>>|\|&|coproc|\$\{[^}]*,,|\$\{[^}]*\^\^' "$kit_src" || true)
assert_eq "portability: no bash 4 declarations or expansions" "" "$bash4_hits"

# bash 3.2 also treats an empty array as unset under `set -u` (4.4 stopped doing that),
# so an expansion has to be ${a[@]+"${a[@]}"}. The bash-4 grep above cannot see this, and
# a quoting-sensitive grep misses `"${a[*]}"`, an unquoted ${a[@]} and a sliced
# `"${a[@]:1}"` too. Strip the two allowed shapes -- the count ${#a[@]} and the guard
# itself -- and report whatever array expansion is left, whatever its spelling.
unguarded_arrays=$(awk '
    {
        line = $0
        gsub(/[$][{]#[A-Za-z_][A-Za-z0-9_]*[[][*@][]][}]/, "", line)
        gsub(/[$][{][A-Za-z_][A-Za-z0-9_]*[[][*@][]][+]["][$][{][A-Za-z_][A-Za-z0-9_]*[[][*@][]][}]["][}]/, "", line)
        if (line ~ /[$][{][A-Za-z_][A-Za-z0-9_]*[[][*@][]]/) printf "%d: %s\n", NR, $0
    }
' "$kit_src")
awk_status=$?
assert_eq "portability: the array guard itself runs" "0" "$awk_status"
assert_eq "portability: every array expansion is guarded for set -u" "" "$unguarded_arrays"

# --- 19. the --apply promises -----------------------------------------------------
# Run end to end, but on repos without an origin remote, so no gh call can happen.
apply_repo="$tmp/applyrepo"
mkdir -p "$apply_repo"
printf '# A\n' >"$apply_repo/README.md"
git -C "$apply_repo" init -q >/dev/null 2>&1
git -C "$apply_repo" add README.md >/dev/null 2>&1
apply_out=$(bash "$PWD/launch-kit.sh" --apply --path "$apply_repo" 2>&1)
assert_eq    "apply: exit 0 on a repo with warnings" "0" "$?"
assert_match "apply: reports the checklist it wrote" "$apply_out" "wrote LAUNCH-CHECKLIST.md"
assert_true  "apply: wrote LAUNCH-CHECKLIST.md" [ -f "$apply_repo/LAUNCH-CHECKLIST.md" ]
assert_match "apply: checklist has the header" "$(cat "$apply_repo/LAUNCH-CHECKLIST.md")" "# Launch checklist"

# Never over an existing checklist, even one the user wrote by hand.
printf 'hand written\n' >"$apply_repo/LAUNCH-CHECKLIST.md"
apply_again=$(bash "$PWD/launch-kit.sh" --apply --path "$apply_repo" 2>&1)
assert_eq    "apply: second run exits 0" "0" "$?"
assert_match "apply: says the existing checklist was left alone" "$apply_again" "already exists - left untouched"
assert_eq    "apply: existing checklist is untouched" "hand written" "$(cat "$apply_repo/LAUNCH-CHECKLIST.md")"

# --apply --json: still writes the file, prints only the JSON object.
apply_json_repo="$tmp/applyjson"
mkdir -p "$apply_json_repo"
printf '# J\n' >"$apply_json_repo/README.md"
git -C "$apply_json_repo" init -q >/dev/null 2>&1
git -C "$apply_json_repo" add README.md >/dev/null 2>&1
apply_json=$(bash "$PWD/launch-kit.sh" --apply --json --path "$apply_json_repo" 2>&1)
assert_eq       "apply+json: exit 0" "0" "$?"
assert_eq       "apply+json: output is only the JSON object" "{" "$(printf '%s\n' "$apply_json" | head -1)"
assert_match    "apply+json: reports apply mode" "$apply_json" '"mode": "apply"'
assert_match    "apply+json: carries the checklist" "$apply_json" '"checklist": \['
assert_true     "apply+json: still wrote the checklist file" [ -f "$apply_json_repo/LAUNCH-CHECKLIST.md" ]
assert_no_match "apply+json: no text report leaked in" "$apply_json" "wrote LAUNCH-CHECKLIST"

# --strict --apply: the strict exit code and the write happen together.
apply_strict_repo="$tmp/applystrict"
mkdir -p "$apply_strict_repo"
printf '# S\n' >"$apply_strict_repo/README.md"
git -C "$apply_strict_repo" init -q >/dev/null 2>&1
git -C "$apply_strict_repo" add README.md >/dev/null 2>&1
bash "$PWD/launch-kit.sh" --strict --apply --path "$apply_strict_repo" >/dev/null 2>&1
assert_eq   "strict+apply: exit 2 with local findings" "2" "$?"
assert_true "strict+apply: wrote the checklist anyway" [ -f "$apply_strict_repo/LAUNCH-CHECKLIST.md" ]
apply_strict_json=$(bash "$PWD/launch-kit.sh" --strict --apply --json --path "$apply_strict_repo" 2>&1)
strict_apply_code=$?
assert_eq    "strict+apply+json: exit status is 2" "2" "$strict_apply_code"
assert_match "strict+apply+json: exitCode 2 reported" "$apply_strict_json" '"exitCode": 2'
assert_match "strict+apply+json: strict flag reported" "$apply_strict_json" '"strict": true'

if [ "$f" -gt 0 ]; then printf '%s test(s) failed\n' "$f"; exit 1; fi
printf 'all %s tests passed\n' "$p"
