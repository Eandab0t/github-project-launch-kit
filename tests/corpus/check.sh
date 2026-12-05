#!/usr/bin/env bash
# Offline half of the corpus contract for the documentation check.
#
# run.sh needs the pinned clones (network once) and answers "did the findings
# change?". This answers the part that needs neither network nor clones, so it
# can run in every suite:
#
#   - repos.txt still pins 27 commits, each "<owner/name> <40-hex sha>", once;
#   - every expected.csv row names a pinned repo, a verdict and a rule id;
#   - every rule id either port can emit is accounted for in kinds.txt, and
#     kinds.txt holds nothing the ports no longer emit.
#
# A rule change that adds a finding therefore has to say what the corpus does
# with the new kind instead of leaving it silently unadjudicated.
#
# Exit codes: 0 contract holds, 1 contract broken.
# Overrides (the suites use them to prove the failing direction):
#   CORPUS_EXPECTED, CORPUS_REPOS, CORPUS_KINDS, KIT_SH, KIT_PS1

set -u

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
expected=${CORPUS_EXPECTED:-$here/expected.csv}
repos_file=${CORPUS_REPOS:-$here/repos.txt}
kinds_file=${CORPUS_KINDS:-$here/kinds.txt}
sh_src=${KIT_SH:-$root/launch-kit.sh}
ps_src=${KIT_PS1:-$root/launch-kit.ps1}
pinned_want=27

f=0
complain() { printf 'corpus check: %s\n' "$*" >&2; f=$((f + 1)); }

for path in "$expected" "$repos_file" "$kinds_file" "$sh_src" "$ps_src"; do
    [ -f "$path" ] || complain "missing $path"
done
[ "$f" -eq 0 ] || exit 1

data_lines() { grep -v '^[[:space:]]*#' "$1" | sed '/^[[:space:]]*$/d'; }

# --- pins --------------------------------------------------------------------

pins=$(data_lines "$repos_file")
pinned=$(printf '%s\n' "$pins" | wc -l | tr -d ' ')
[ "$pinned" -eq "$pinned_want" ] ||
    complain "repos.txt pins $pinned commit(s); README documents $pinned_want (update both together)"

malformed=$(printf '%s\n' "$pins" | grep -vE '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+ [0-9a-f]{40}$')
if [ -n "$malformed" ]; then
    complain "repos.txt lines that are not '<owner/name> <40-hex sha>':"
    printf '%s\n' "$malformed" | sed 's/^/  /' >&2
fi
repeated=$(printf '%s\n' "$pins" | awk '{print $1}' | sort | uniq -d)
if [ -n "$repeated" ]; then
    complain "repos.txt pins the same repo twice: $repeated"
fi

# --- expected.csv rows -------------------------------------------------------

rows=$(data_lines "$expected")
row_count=$(printf '%s\n' "$rows" | wc -l | tr -d ' ')
[ "$row_count" -gt 0 ] || complain "expected.csv has no adjudicated rows"

csv_kinds=""
while IFS=, read -r repo verdict kind source contains _rest; do
    repo=${repo%$'\r'}; contains=${contains%$'\r'}
    case ${repo:-} in ''|'#'*) continue ;; esac
    [ -n "$verdict" ] && [ -n "$kind" ] && [ -n "$source" ] && [ -n "$contains" ] ||
        { complain "expected.csv row is missing a field: $repo,$verdict,$kind,$source,$contains"; continue; }
    case $verdict in
        true-positive|false-positive) ;;
        *) complain "expected.csv row has verdict '$verdict': $repo,$kind";;
    esac
    printf '%s\n' "$pins" | awk '{print $1}' | grep -qxF "$repo" ||
        complain "expected.csv names $repo, which repos.txt does not pin"
    csv_kinds="$csv_kinds$kind
"
done <<EOF
$rows
EOF
csv_kinds=$(printf '%s' "$csv_kinds" | sed '/^$/d' | sort -u)

# --- rule ids ----------------------------------------------------------------

sh_kinds=$(grep -oE "printf '[a-z][a-z-]*\|" "$sh_src" | sed "s/printf '//; s/|$//" | sort -u)
ps_kinds=$(grep -oE "Kind[[:space:]]+=[[:space:]]+'[a-z][a-z-]*'" "$ps_src" |
    sed "s/.*'\([a-z-]*\)'$/\1/" | sort -u)
[ -n "$sh_kinds" ] || complain "no rule ids could be read from $sh_src (extraction went stale)"
[ -n "$ps_kinds" ] || complain "no rule ids could be read from $ps_src (extraction went stale)"
[ "$sh_kinds" = "$ps_kinds" ] ||
    complain "the ports emit different rule ids: bash=[$(printf '%s' "$sh_kinds" | tr '\n' ' ')] ps=[$(printf '%s' "$ps_kinds" | tr '\n' ' ')]"

declared=$(grep -v '^[[:space:]]*#' "$kinds_file" | sed '/^[[:space:]]*$/d' | awk '{print $1}' | sort -u)
adjudicated=""
not_on_corpus=""
while read -r kind status _why; do
    [ -n "${kind:-}" ] || continue
    case $status in
        adjudicated) adjudicated="$adjudicated$kind
";;
        not-on-corpus) not_on_corpus="$not_on_corpus$kind
";;
        *) complain "kinds.txt: $kind has status '$status' (expected adjudicated or not-on-corpus)";;
    esac
done < <(grep -v '^[[:space:]]*#' "$kinds_file" | sed '/^[[:space:]]*$/d')
adjudicated=$(printf '%s' "$adjudicated" | sed '/^$/d' | sort -u)
not_on_corpus=$(printf '%s' "$not_on_corpus" | sed '/^$/d' | sort -u)

for kind in $sh_kinds; do
    printf '%s\n' "$declared" | grep -qxF "$kind" ||
        complain "rule id '$kind' is emitted but not accounted for in kinds.txt"
done
for kind in $declared; do
    printf '%s\n' "$sh_kinds" | grep -qxF "$kind" ||
        complain "kinds.txt declares '$kind', which neither port emits any more"
done
for kind in $adjudicated; do
    printf '%s\n' "$csv_kinds" | grep -qxF "$kind" ||
        complain "kinds.txt calls '$kind' adjudicated, but expected.csv has no such row"
done
for kind in $csv_kinds; do
    printf '%s\n' "$adjudicated" | grep -qxF "$kind" ||
        complain "expected.csv has '$kind' rows, but kinds.txt does not call it adjudicated"
done
for kind in $not_on_corpus; do
    printf '%s\n' "$csv_kinds" | grep -qxF "$kind" &&
        complain "'$kind' is both not-on-corpus and adjudicated in expected.csv"
done

# --- the cached scan ---------------------------------------------------------
# With the clone cache present, the offline harness run joins the contract: a
# rule change that starts or stops producing findings has to show up here. A
# fresh clone or a CI runner has no cache, so nothing is fetched: the check says
# so unmistakably and passes, and the offline rules above still ran and can
# still fail.

cache=${CORPUS_CACHE:-$here/.cache}
cached=0
while read -r c_repo c_sha; do
    [ -n "${c_repo:-}" ] || continue
    [ -d "$cache/$c_repo/.git" ] && cached=$((cached + 1))
done < <(printf '%s\n' "$pins")

summary() {
    printf 'corpus check: %s pinned commits, %s adjudicated rows, %s rule ids accounted for\n' \
        "$pinned" "$row_count" "$(printf '%s\n' "$declared" | wc -l | tr -d ' ')"
}

fail_out() {
    printf '\ncorpus check: %s problem(s)\n' "$f" >&2
    exit 1
}

if [ -n "${CORPUS_SCAN:-}" ]; then
    if [ ! -f "$CORPUS_SCAN" ]; then
        complain "CORPUS_SCAN names $CORPUS_SCAN, which does not exist"
        fail_out
    fi
    scan=$(cat "$CORPUS_SCAN")
elif [ "$cached" -eq 0 ]; then
    [ "$f" -eq 0 ] || fail_out
    summary
    printf 'corpus check: SKIP cached scan -- no clones in %s, so nothing was fetched and no scan ran; run tests/corpus/run.sh once (online) to enable it\n' "$cache"
    exit 0
elif [ "$cached" -lt "$pinned" ]; then
    [ "$f" -eq 0 ] || fail_out
    summary
    printf 'corpus check: SKIP cached scan -- only %s of %s pinned repos are in %s, so nothing was fetched and no scan ran; run tests/corpus/run.sh without --no-fetch to finish it\n' "$cached" "$pinned" "$cache"
    exit 0
else
    scan=$(CORPUS_CACHE="$cache" bash "$here/run.sh" --no-fetch 2>&1)
fi

if ! printf '%s\n' "$scan" | grep -q '^kinds:'; then
    complain "the cached scan printed no 'kinds:' summary (report format changed?)"
    printf '%s\n' "$scan" | sed 's/^/  scan: /' >&2
    fail_out
fi
kinds_line=$(printf '%s\n' "$scan" | sed -n 's/^kinds:[[:space:]]*//p' | head -n 1)
observed_kinds=$(printf '%s\n' "$kinds_line" | tr ' ' '\n' | sed '/^$/d' | sort -u)

for kind in $observed_kinds; do
    hits=$(printf '%s\n' "$kinds_line" | tr ' ' '\n' | grep -cxF "$kind")
    if printf '%s\n' "$not_on_corpus" | grep -qxF "$kind"; then
        complain "'$kind' is declared not-on-corpus in kinds.txt, but the cached scan reports $hits finding(s) of it"
    elif ! printf '%s\n' "$adjudicated" | grep -qxF "$kind"; then
        complain "'$kind' is reported by the cached scan but is neither adjudicated in expected.csv nor explained in kinds.txt"
    fi
done
for kind in $adjudicated; do
    printf '%s\n' "$observed_kinds" | grep -qxF "$kind" ||
        complain "'$kind' is adjudicated in expected.csv, but the cached scan reports no finding of that kind (a rule change stopped it, or the rows are stale)"
done

section() {  # $1 header text; prints the indented lines under it
    printf '%s\n' "$scan" | grep -A 50 -F "$1" | sed '1d' | sed '/^[^ ]/d' | sed '/^$/d' | sed 's/^/  /'
}
count_of() { printf '%s\n' "$scan" | sed -n "s/^  *$1 *: *\\([0-9]\\{1,\\}\\).*/\\1/p" | head -n 1; }

unadj=$(count_of 'unadjudicated')
reg=$(count_of 'known false positives')
lost=$(count_of 'lost detections')
if [ "${unadj:-0}" -gt 0 ]; then
    complain "the cached scan reports $unadj finding(s) that expected.csv does not account for:"
    section 'Unadjudicated findings' >&2
fi
if [ "${reg:-0}" -gt 0 ]; then
    complain "the cached scan reports $reg known false positive(s) as findings again:"
    section 'Known false positives are back' >&2
fi
if [ "${lost:-0}" -gt 0 ]; then
    complain "the cached scan no longer reports $lost adjudicated true positive(s):"
    section 'Adjudicated true positives no longer reported' >&2
fi
if printf '%s\n' "$scan" | grep -q '^Repos not scanned:'; then
    complain "the cached scan could not scan every pinned repo:"
    section 'Repos not scanned' >&2
fi

[ "$f" -eq 0 ] || fail_out
summary
printf 'corpus check: cached scan ran (%s) and matched expected.csv and kinds.txt: %s finding(s) of kind(s) %s\n' \
    "$(printf '%s\n' "$scan" | sed -n 's/^corpus: //p' | head -n 1)" \
    "$(printf '%s\n' "$scan" | sed -n 's/^findings: //p' | head -n 1)" \
    "$(printf '%s\n' "$kinds_line" | tr ' ' '\n' | sed '/^$/d' | sort | uniq -c | awk '{printf "%s%s=%s", (n++ ? " " : ""), $2, $1}')"
exit 0
