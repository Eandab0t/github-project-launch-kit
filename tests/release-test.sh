#!/usr/bin/env bash
# Release artifact test. Extracts the built archives and runs the documented
# examples from the extracted copies, the way a new user would.
# No test framework, no dependencies: bash 4.1+, git, tar, awk and unzip
# (the release already needs a zip tool). JSON is checked by
# tests/json-check.awk, so no jq, python or node is required.
#
# Run: bash release.sh && bash tests/release-test.sh
# Env: KEEP=1  keep the temporary work directory for inspection

set -u

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)

p=0
f=0
skipped=""
okmsg()   { p=$((p + 1)); printf 'ok   - %s\n' "$1"; }
failmsg() { f=$((f + 1)); printf 'FAIL - %s\n' "$1"; }
skipmsg() { skipped="$skipped${skipped:+, }$1"; printf 'skip - %s\n' "$1"; }

assert_eq() {
    if [ "$2" = "$3" ]; then okmsg "$1"; else failmsg "$1 (got: $2, want: $3)"; fi
}
assert_contains() {
    if grep -Fq -- "$3" "$2"; then okmsg "$1"; else failmsg "$1 (\"$3\" missing from ${2##*/})"; fi
}
assert_absent() {
    if grep -Fq -- "$3" "$2"; then failmsg "$1 (\"$3\" present in ${2##*/})"; else okmsg "$1"; fi
}
safe_name() { printf '%s' "$1" | tr -c '[:alnum:]._-' '_'; }

work=$(mktemp -d "${TMPDIR:-/tmp}/launch-kit-release.XXXXXX") || {
    printf 'release-test: could not create a work directory\n' >&2
    exit 1
}
if [ "${KEEP:-0}" = "1" ]; then
    printf 'work directory kept: %s\n' "$work"
else
    trap 'rm -rf "$work"' EXIT
fi
mkdir -p "$work/out" "$work/fields" "$work/copies" "$work/apply" \
    "$work/fixtures" "$work/tar" "$work/zip"

# --- the archives under test ---------------------------------------------------
version=$(sed -n 's/^VERSION="\(.*\)"/\1/p' "$root/launch-kit.sh")
if [ -z "$version" ]; then
    printf 'release-test: VERSION is missing from launch-kit.sh\n' >&2
    exit 1
fi
name="github-project-launch-kit-$version"

archive_tar="$root/dist/$name.tar.gz"
archive_zip="$root/dist/$name.zip"
if [ ! -f "$archive_tar" ]; then
    printf 'release-test: %s is missing; build it first with: bash release.sh\n' \
        "$archive_tar" >&2
    exit 1
fi
artifacts="tar"
have_zip=0
if [ -f "$archive_zip" ]; then have_zip=1; fi
unzip_ok=0
if command -v unzip >/dev/null 2>&1; then unzip_ok=1; fi
if [ "$have_zip" = 1 ] && [ "$unzip_ok" = 1 ]; then artifacts="tar zip"; fi

printf 'release artifacts: %s (%s)\n' "$name" "$artifacts"

# --- checksums published next to the archives ---------------------------------
# Checked before anything is extracted: an archive that does not match its
# published .sha256 is not the release, so the gate stops there.
hash_cmd=""
if command -v sha256sum >/dev/null 2>&1; then
    hash_cmd=sha256sum
elif command -v shasum >/dev/null 2>&1; then
    hash_cmd=shasum
fi

check_sidecar() {  # archive sidecar
    local archive=$1 sidecar=$2 expected actual
    if [ -z "$hash_cmd" ]; then
        skipmsg "checksum of ${archive##*/} not verified (no sha256sum or shasum available)"
        return
    fi
    if [ ! -f "$sidecar" ]; then
        failmsg "missing checksum sidecar ${sidecar##*/} (release.sh writes one next to each archive)"
        return
    fi
    expected=$(awk 'NR == 1 { print $1 }' "$sidecar" 2>/dev/null)
    if [ -z "$expected" ]; then
        failmsg "${sidecar##*/} has no digest on its first line"
        return
    fi
    if [ "$hash_cmd" = sha256sum ]; then
        actual=$(sha256sum "$archive" | awk '{ print $1 }')
    else
        actual=$(shasum -a 256 "$archive" | awk '{ print $1 }')
    fi
    if [ "$expected" = "$actual" ]; then
        okmsg "${archive##*/} matches ${sidecar##*/}"
    else
        failmsg "${archive##*/} does not match ${sidecar##*/} (expected $expected, got $actual)"
    fi
}

check_sidecar "$archive_tar" "$archive_tar.sha256"
if [ "$have_zip" = 1 ]; then check_sidecar "$archive_zip" "$archive_zip.sha256"; fi
if [ "$f" -gt 0 ]; then
    printf '\n%s release check(s) failed; stopped before extracting a mismatched archive\n' "$f"
    exit 1
fi

cp "$archive_tar" "$work/$name.tar.gz"
( cd "$work/tar" && tar -xzf "../$name.tar.gz" ) || {
    printf 'release-test: could not extract %s\n' "${archive_tar##*/}" >&2
    exit 1
}
if [ "$have_zip" = 1 ]; then
    cp "$archive_zip" "$work/$name.zip"
    if [ "$unzip_ok" = 1 ]; then
        ( cd "$work/zip" && unzip -q "../$name.zip" ) || {
            printf 'release-test: could not extract %s\n' "${archive_zip##*/}" >&2
            exit 1
        }
    else
        skipmsg "zip archive not verified (no unzip available)"
    fi
else
    skipmsg "zip archive not verified (dist has no zip; release.sh had no zip tool)"
fi

artifact() { printf '%s/%s/%s' "$work" "$1" "$name"; }

if ! command -v git >/dev/null 2>&1; then
    printf 'release-test: git is required to build the fixtures (documented requirement)\n' >&2
    exit 1
fi

# --- PowerShell port, when this machine has one --------------------------------
PS_EXE=""
for candidate in pwsh powershell.exe; do
    if command -v "$candidate" >/dev/null 2>&1; then PS_EXE=$candidate; break; fi
done
ps_exec_args=(-NoProfile)
case $(printf '%s' "$PS_EXE" | tr 'A-Z' 'a-z') in
    *powershell.exe|*powershell) ps_exec_args+=(-ExecutionPolicy Bypass) ;;
esac
if [ -z "$PS_EXE" ]; then
    skipmsg "PowerShell port not exercised (no pwsh or powershell on this machine)"
fi

win_path() {
    if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi
}

# --- helpers ------------------------------------------------------------------
# Each port is run from the extracted folder, the way the README shows it.
# Sets RUN_OUT (captured output) and RUN_CODE (the process exit code).
bash_in() {  # dir label [args...]
    local dir=$1 label=$2
    shift 2
    RUN_OUT="$work/out/$(safe_name "$label").out"
    ( cd "$dir" && bash "$bash_script" "$@" ) >"$RUN_OUT" 2>&1
    RUN_CODE=$?
}
# The documented "chmod +x" + "./launch-kit.sh" invocation, from its folder.
bash_here() {  # dir label [args...]
    local dir=$1 label=$2
    shift 2
    RUN_OUT="$work/out/$(safe_name "$label").out"
    ( cd "$dir" && ./launch-kit.sh "$@" ) >"$RUN_OUT" 2>&1
    RUN_CODE=$?
}
ps_in() {  # dir label [args...]
    local dir=$1 label=$2
    shift 2
    RUN_OUT="$work/out/$(safe_name "$label").out"
    ( cd "$dir" && "$PS_EXE" "${ps_exec_args[@]}" -File "$(win_path "$ps_script")" "$@" ) \
        >"$RUN_OUT" 2>&1
    RUN_CODE=$?
}

# Content state of a folder, so "read-only" can be checked without sha256 tools.
tree_hash() {
    ( cd "$1" && find . -type f -print | LC_ALL=C sort | while IFS= read -r item; do
        printf '%s ' "$item"
        cksum <"$item"
    done ) | cksum | awk '{ print $1 }'
}

# One --json document must parse and match the documented structure.
check_json() {  # label file expected-exit expected-strict
    local fields="$work/fields/$(safe_name "$1").txt"
    if awk -v mode=schema -v want_exit="$3" -v want_strict="$4" \
        -v want_version="$version" -f "$here/json-check.awk" "$2" >"$fields" 2>&1; then
        okmsg "$1 matches the documented JSON structure"
    else
        failmsg "$1 JSON: $(head -n 1 "$fields")"
    fi
}

# --- fixtures (every path contains a space on purpose) -----------------------
fx_clean="$work/fixtures/Clean Project"
fx_actionable="$work/fixtures/Actionable Project"
fx_secret="$work/fixtures/Secret Project"
fx_nongit="$work/fixtures/NonGit Project"
fx_lf="$work/fixtures/Line Endings LF"
fx_crlf="$work/fixtures/Line Endings CRLF"

fixture() {
    case $1 in
        clean) printf '%s' "$fx_clean" ;;
        actionable) printf '%s' "$fx_actionable" ;;
        secret) printf '%s' "$fx_secret" ;;
        nongit) printf '%s' "$fx_nongit" ;;
        lf) printf '%s' "$fx_lf" ;;
        crlf) printf '%s' "$fx_crlf" ;;
    esac
}

mkdir -p "$fx_clean/docs" "$fx_clean/scripts"
printf '# Clean Project\n\nSee [the guide](docs/guide.md).\n\n```sh\n./scripts/run.sh\n```\n' >"$fx_clean/README.md"
printf 'MIT-style test license\n' >"$fx_clean/LICENSE"
printf 'node_modules/\n' >"$fx_clean/.gitignore"
printf '{\n  "name": "clean-project",\n  "scripts": {\n    "test": "node test.js"\n  },\n  "engines": {\n    "node": ">=18"\n  }\n}\n' >"$fx_clean/package.json"
printf '# Guide\n' >"$fx_clean/docs/guide.md"
printf '#!/bin/sh\necho ok\n' >"$fx_clean/scripts/run.sh"
git -C "$fx_clean" init -q >/dev/null 2>&1
git -C "$fx_clean" add -A >/dev/null 2>&1
git -C "$fx_clean" update-index --chmod=+x scripts/run.sh >/dev/null 2>&1

mkdir -p "$fx_actionable/scripts"
printf '# Actionable Project\n\nSee [the missing guide](docs/missing.md).\n\n```sh\n./scripts/deploy.sh\n```\n' >"$fx_actionable/README.md"
printf '{\n  "name": "actionable-project",\n  "scripts": {\n    "build": "true"\n  }\n}\n' >"$fx_actionable/package.json"
printf '#!/bin/sh\necho deploy\n' >"$fx_actionable/scripts/deploy.sh"
git -C "$fx_actionable" init -q >/dev/null 2>&1
git -C "$fx_actionable" add -A >/dev/null 2>&1

mkdir -p "$fx_secret"
printf '# Secret Project\n\nSee [the guide](docs/guide.md).\n' >"$fx_secret/README.md"
printf 'MIT-style test license\n' >"$fx_secret/LICENSE"
printf 'node_modules/\n' >"$fx_secret/.gitignore"
printf '{\n  "name": "secret-project"\n}\n' >"$fx_secret/package.json"
# Composed the way tests/run-tests.sh does, so the kit's own repo stays clean
# when it is scanned with itself (the literal never appears in this file).
aws_test_key="AKIA""1234567890ABCDEF"
printf 'aws_access_key_id = %s\n' "$aws_test_key" >"$fx_secret/leak.txt"
git -C "$fx_secret" init -q >/dev/null 2>&1
git -C "$fx_secret" add -A >/dev/null 2>&1

mkdir -p "$fx_nongit"
printf '# NonGit Project\n' >"$fx_nongit/README.md"
printf 'MIT-style test license\n' >"$fx_nongit/LICENSE"
printf 'node_modules/\n' >"$fx_nongit/.gitignore"
printf '{\n  "name": "nongit-project"\n}\n' >"$fx_nongit/package.json"

for eol in LF CRLF; do
    dir="$work/fixtures/Line Endings $eol"
    mkdir -p "$dir/docs" "$dir/scripts"
    if [ "$eol" = LF ]; then nl='\n'; else nl='\r\n'; fi
    printf "# Line Endings${nl}See \`docs/missing.md\`.${nl}${nl}\`\`\`sh${nl}./scripts/run.sh${nl}\`\`\`${nl}" >"$dir/README.md"
    printf "{\"name\":\"line-endings\"}${nl}" >"$dir/package.json"
    printf "#!/bin/sh${nl}echo run${nl}" >"$dir/scripts/run.sh"
    git -C "$dir" init -q >/dev/null 2>&1
    git -C "$dir" add -A >/dev/null 2>&1
done
if [ ! -d "$fx_clean/.git" ]; then
    printf 'release-test: could not create the git fixtures\n' >&2
    exit 1
fi

# --- archive contents ---------------------------------------------------------
for kind in $artifacts; do
    art=$(artifact "$kind")
    for required in README.md LICENSE launch-kit.sh launch-kit.ps1; do
        if [ -f "$art/$required" ]; then
            okmsg "$kind archive contains $required"
        else
            failmsg "$kind archive is missing $required"
        fi
    done
done
if [ "$artifacts" = "tar zip" ]; then
    if diff -r "$(artifact tar)" "$(artifact zip)" >/dev/null 2>&1; then
        okmsg "tar.gz and zip extract to identical files"
    else
        failmsg "tar.gz and zip extract to identical files"
    fi
fi

# --- the documented examples, from each extracted folder ---------------------
for kind in $artifacts; do
    art=$(artifact "$kind")
    chmod +x "$art/launch-kit.sh"
    bash_script="$art/launch-kit.sh"
    ps_script="$art/launch-kit.ps1"

    for port in bash ps; do
        if [ "$port" = ps ] && [ -z "$PS_EXE" ]; then continue; fi
        tag="$kind $port"

        # "dry-run checks on the current folder" — no flags, not a repository.
        before=$(tree_hash "$fx_nongit")
        if [ "$port" = bash ]; then
            bash_in "$fx_nongit" "$kind-bash-default"
        else
            ps_in "$fx_nongit" "$kind-ps-default"
        fi
        assert_eq "$tag current folder exit" "$RUN_CODE" 1
        assert_contains "$tag header" "$RUN_OUT" "GitHub Project Launch Kit"
        assert_contains "$tag version" "$RUN_OUT" "version: $version"
        assert_contains "$tag dry-run mode" "$RUN_OUT" "mode   : dry run (nothing will be changed)"
        assert_contains "$tag non-repo finding" "$RUN_OUT" "not a Git repository (.git not found)"
        assert_contains "$tag checklist section" "$RUN_OUT" "== Launch checklist =="
        assert_eq "$tag current folder read-only" "$(tree_hash "$fx_nongit")" "$before"

        # "--path <folder>" / "-Path <folder>" on a clean repository.
        if [ "$port" = bash ]; then
            bash_here "$art" "$kind-bash-path" --path "$fx_clean"
        else
            ps_in "$art" "$kind-ps-path" -Path "$(win_path "$fx_clean")"
        fi
        assert_eq "$tag --path exit" "$RUN_CODE" 0
        assert_contains "$tag repo" "$RUN_OUT" "[+] Git repository detected"
        assert_contains "$tag readme" "$RUN_OUT" "[+] README: README.md"
        assert_contains "$tag license" "$RUN_OUT" "[+] LICENSE: LICENSE"
        assert_contains "$tag secrets section" "$RUN_OUT" "== Secrets & personal paths =="
        assert_contains "$tag guards section" "$RUN_OUT" "== GitHub protections =="
    done

    # "--apply" / "-Apply" writes LAUNCH-CHECKLIST.md. Checked on the tar.gz
    # only; the zip must extract byte-identical files (asserted above).
    [ "$kind" = tar ] || continue
    for port in bash ps; do
        if [ "$port" = ps ] && [ -z "$PS_EXE" ]; then continue; fi
        before=$(tree_hash "$fx_nongit")
        cp -a "$fx_nongit" "$work/copies/$kind-$port-apply"
        if [ "$port" = bash ]; then
            bash_in "$work/copies/$kind-$port-apply" "$kind-bash-apply" --apply
        else
            ps_in "$work/copies/$kind-$port-apply" "$kind-ps-apply" -Apply
        fi
        assert_eq "$kind $port --apply exit" "$RUN_CODE" 1
        assert_contains "$kind $port --apply mode" "$RUN_OUT" "mode   : apply"
        assert_contains "$kind $port --apply wrote" "$RUN_OUT" "wrote LAUNCH-CHECKLIST.md"
        if [ -f "$work/copies/$kind-$port-apply/LAUNCH-CHECKLIST.md" ]; then
            okmsg "$kind $port --apply wrote the checklist file"
        else
            failmsg "$kind $port --apply wrote the checklist file"
        fi
        assert_eq "$kind $port --apply left the source folder alone" \
            "$(tree_hash "$fx_nongit")" "$before"
    done
done

# --- strict gate: exit 0 / 2 / 1 through every fixture, both ports ------------
# The full matrix runs against the tar.gz; the zip has the same bytes.
strict_matrix="clean:0 actionable:2 secret:1 nongit:1 lf:2 crlf:2"

for port in bash ps; do
    if [ "$port" = ps ] && [ -z "$PS_EXE" ]; then continue; fi
    for entry in $strict_matrix; do
        label=${entry%%:*}
        want=${entry##*:}
        fx=$(fixture "$label")
        before=$(tree_hash "$fx")
        if [ "$port" = bash ]; then
            bash_here "$(artifact tar)" "tar-bash-strict-$label" \
                --json --strict --path "$fx"
        else
            ps_in "$(artifact tar)" "tar-ps-strict-$label" \
                -Json -Strict -Path "$(win_path "$fx")"
        fi
        assert_eq "tar $port strict $label exit" "$RUN_CODE" "$want"
        check_json "tar $port strict $label" "$RUN_OUT" "$want" true
        assert_eq "tar $port strict $label read-only" "$(tree_hash "$fx")" "$before"
    done
done

# The zip has to reach the same strict gate, not just print the same files.
if [ "$artifacts" = "tar zip" ]; then
    for port in bash ps; do
        if [ "$port" = ps ] && [ -z "$PS_EXE" ]; then continue; fi
        before=$(tree_hash "$fx_actionable")
        if [ "$port" = bash ]; then
            bash_here "$(artifact zip)" "zip-bash-strict-actionable" \
                --json --strict --path "$fx_actionable"
        else
            ps_in "$(artifact zip)" "zip-ps-strict-actionable" \
                -Json -Strict -Path "$(win_path "$fx_actionable")"
        fi
        assert_eq "zip $port strict actionable exit" "$RUN_CODE" 2
        check_json "zip $port strict actionable" "$RUN_OUT" 2 true
        assert_eq "zip $port strict actionable read-only" \
            "$(tree_hash "$fx_actionable")" "$before"
    done
fi

if printf '%s' "$fx_clean" | grep -Fq ' '; then
    okmsg "fixtures are exercised through paths containing spaces"
else
    failmsg "fixtures are exercised through paths containing spaces"
fi

# --- JSON survives a real pipe ------------------------------------------------
set -o pipefail
( cd "$(artifact tar)" && ./launch-kit.sh --json --path "$fx_clean" ) |
    awk -v mode=schema -v want_exit=0 -v want_strict=false \
        -v want_version="$version" -f "$here/json-check.awk" - \
        >"$work/out/pipe-json.txt" 2>&1
pipe_code=$?
set +o pipefail
assert_eq "bash --json output survives a pipe into the JSON checker" "$pipe_code" 0

# --- LF and CRLF report the same findings ------------------------------------
for port in bash ps; do
    if [ "$port" = ps ] && [ -z "$PS_EXE" ]; then continue; fi
    lf_json="$work/out/$(safe_name "tar-$port-strict-lf").out"
    crlf_json="$work/out/$(safe_name "tar-$port-strict-crlf").out"
    lf_fields="$work/fields/$(safe_name "tar-$port-lf").txt"
    crlf_fields="$work/fields/$(safe_name "tar-$port-crlf").txt"
    awk -v mode=fields -f "$here/json-check.awk" "$lf_json" >"$lf_fields" 2>&1
    awk -v mode=fields -f "$here/json-check.awk" "$crlf_json" >"$crlf_fields" 2>&1
    lf_findings=$(awk -F'\t' \
        '$1 ~ /^findings\[[0-9]+\]\.(category|severity|message|kind)$/ { print $1 "=" $2 }' \
        "$lf_fields" | LC_ALL=C sort)
    crlf_findings=$(awk -F'\t' \
        '$1 ~ /^findings\[[0-9]+\]\.(category|severity|message|kind)$/ { print $1 "=" $2 }' \
        "$crlf_fields" | LC_ALL=C sort)
    assert_eq "tar $port LF and CRLF report the same findings" "$crlf_findings" "$lf_findings"
    assert_eq "tar $port LF and CRLF exit the same" \
        "$(awk -F'\t' '$1 == "exitCode" { print $2 }' "$crlf_fields")" \
        "$(awk -F'\t' '$1 == "exitCode" { print $2 }' "$lf_fields")"
done

# --- --apply on a clean project writes the checklist and nothing else ---------
for port in bash ps; do
    if [ "$port" = ps ] && [ -z "$PS_EXE" ]; then continue; fi
    copy="$work/apply/tar-$port"
    cp -a "$fx_clean" "$copy"
    before=$(tree_hash "$fx_clean")
    if [ "$port" = bash ]; then
        bash_in "$copy" "tar-bash-apply-clean" --apply
    else
        ps_in "$copy" "tar-ps-apply-clean" -Apply
    fi
    assert_eq "tar $port apply on a clean project exits 0" "$RUN_CODE" 0
    if [ -f "$copy/LAUNCH-CHECKLIST.md" ]; then
        okmsg "tar $port apply wrote the checklist"
        assert_contains "tar $port checklist heading" \
            "$copy/LAUNCH-CHECKLIST.md" "# Launch checklist"
        assert_contains "tar $port checklist items" "$copy/LAUNCH-CHECKLIST.md" "- [ ]"
    else
        failmsg "tar $port apply wrote the checklist"
    fi
    rm -f "$copy/LAUNCH-CHECKLIST.md"
    assert_eq "tar $port apply changed nothing else" "$(tree_hash "$copy")" "$before"
done

# --- secret values never reach the JSON output --------------------------------
assert_absent "secret value absent from the Bash JSON" \
    "$work/out/$(safe_name "tar-bash-strict-secret").out" "$aws_test_key"
if [ -n "$PS_EXE" ]; then
    assert_absent "secret value absent from the PowerShell JSON" \
        "$work/out/$(safe_name "tar-ps-strict-secret").out" "$aws_test_key"
fi

printf '\n'
if [ "$f" -gt 0 ]; then
    printf '%s release check(s) failed\n' "$f"
    exit 1
fi
if [ -n "$skipped" ]; then
    printf 'all %s release checks passed (%s)\n' "$p" "$skipped"
else
    printf 'all %s release checks passed\n' "$p"
fi
