#!/usr/bin/env bash
# Corpus harness for the documentation check.
#
# Re-runs the check over the pinned repos in repos.txt and compares the
# findings with expected.csv, which holds the adjudicated verdict for every
# finding produced when the rules were last reviewed. Run it after changing a
# rule: a new finding fails as "unadjudicated" (read it, then add a row), a
# known false positive fails as a regression, and a true positive that no
# longer fires fails as a lost detection, so precision cannot drift silently.
#
# Network is needed once; clones are cached and reused afterwards.
#
#   tests/corpus/run.sh              measure precision against expected.csv
#   tests/corpus/run.sh --list       print current findings, for adjudication
#   tests/corpus/run.sh --no-fetch   use the cache only (offline)
#   CORPUS_CACHE=/path/to/clones tests/corpus/run.sh
#   CORPUS_EXPECTED=/path/to/expected.csv tests/corpus/run.sh
#
# Exit codes: 0 all findings adjudicated and as expected, 1 corpus drifted,
# 2 usage error.

set -u

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
cache=${CORPUS_CACHE:-$here/.cache}
expected=${CORPUS_EXPECTED:-$here/expected.csv}
mode=evaluate
fetch=1

usage() {
    sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case $1 in
        --list)     mode=list ;;
        --no-fetch) fetch=0 ;;
        -h|--help)  usage; exit 0 ;;
        *)          echo "unknown arg: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

tool="$root/launch-kit.sh"
[ -f "$tool" ] || { echo "corpus: launch-kit.sh not found at $tool" >&2; exit 2; }
. "$tool"

clone_repo() {  # $1 owner/name, $2 commit, $3 dir; 0 when the commit is present
    local repo=$1 sha=$2 dir=$3
    mkdir -p "$dir" || return 1
    git -C "$dir" init -q >/dev/null 2>&1 || return 1
    if git -C "$dir" remote get-url origin >/dev/null 2>&1; then
        git -C "$dir" remote set-url origin "https://github.com/$repo.git"
    else
        git -C "$dir" remote add origin "https://github.com/$repo.git" || return 1
    fi
    git -C "$dir" fetch -q --depth 1 origin "$sha" >/dev/null 2>&1 || return 1
    git -C "$dir" checkout -q FETCH_HEAD >/dev/null 2>&1 || return 1
    [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null)" = "$sha" ]
}

# --- adjudicated rows --------------------------------------------------------

e_repo=(); e_verdict=(); e_kind=(); e_source=(); e_contains=(); e_used=()
while IFS=, read -r r v k s c _note; do
    r=${r%$'\r'}
    case ${r:-} in ''|'#'*) continue ;; esac
    e_repo+=("$r"); e_verdict+=("$v"); e_kind+=("$k")
    e_source+=("$s"); e_contains+=("${c%$'\r'}"); e_used+=(0)
done <"$expected"

# --- run ---------------------------------------------------------------------

fetched=0; cached=0; failed=()
scanned=0; found=0; tp=0; known_fp=0; unadjudicated=0
observed_kinds=""  # space-separated, for check.sh to compare with kinds.txt
new_lines=(); regression_lines=()

while read -r repo sha; do
    repo=${repo%$'\r'}
    case ${repo:-} in ''|'#'*) continue ;; esac
    dir="$cache/$repo"

    if [ ! -d "$dir/.git" ]; then
        if [ "$fetch" -ne 1 ]; then
            echo "corpus: not cached, run without --no-fetch: $repo" >&2
            failed+=("$repo (not cached)")
            continue
        fi
        if clone_repo "$repo" "$sha" "$dir"; then
            fetched=$((fetched + 1))
        else
            failed+=("$repo (clone failed)")
            continue
        fi
    else
        cached=$((cached + 1))
        head=$(git -C "$dir" rev-parse HEAD 2>/dev/null)
        [ "$head" = "$sha" ] || echo "corpus: note: $repo is at $head, expected $sha" >&2
    fi

    find_project_files "$dir"
    [ -n "$F_README" ] || continue
    scanned=$((scanned + 1))

    hits=$(doc_drift "$dir" "$dir/$F_README")
    [ -n "$hits" ] || continue

    while IFS= read -r hit; do
        [ -n "$hit" ] || continue
        found=$((found + 1))
        if [ "$mode" = list ]; then
            printf '%s :: %s\n' "$repo" "$hit"
            continue
        fi
        kind=${hit%%|*}
        observed_kinds="$observed_kinds $kind"  # one entry per finding, so check.sh can count them
        rest=${hit#*|}
        source=${rest%%|*}
        message=${rest#*|}

        match=-1; verdict=""
        i=0
        while [ "$i" -lt "${#e_repo[@]}" ]; do
            if [ "${e_repo[$i]}" = "$repo" ] && [ "${e_kind[$i]}" = "$kind" ] &&
               [ "${e_used[$i]}" -eq 0 ]; then
                case $message in
                    *"${e_contains[$i]}"*)
                        if [ "${e_verdict[$i]}" = "true-positive" ]; then
                            [ "${e_source[$i]}" = "$source" ] || { i=$((i + 1)); continue; }
                        fi
                        match=$i; verdict=${e_verdict[$i]}; break
                        ;;
                esac
            fi
            i=$((i + 1))
        done

        case $verdict in
            true-positive)
                e_used[$match]=1
                tp=$((tp + 1)) ;;
            false-positive)
                known_fp=$((known_fp + 1))
                regression_lines+=("$repo :: $hit") ;;
            *)
                unadjudicated=$((unadjudicated + 1))
                new_lines+=("$repo :: $hit") ;;
        esac
    done <<<"$hits"
done <"$here/repos.txt"

[ "$mode" = list ] && exit 0

# --- report ------------------------------------------------------------------

missed=0
missing_lines=()
i=0
while [ "$i" -lt "${#e_repo[@]}" ]; do
    if [ "${e_verdict[$i]}" = "true-positive" ] && [ "${e_used[$i]}" -eq 0 ]; then
        missed=$((missed + 1))
        missing_lines+=("${e_repo[$i]} :: ${e_kind[$i]}|${e_source[$i]}|${e_contains[$i]}")
    fi
    i=$((i + 1))
done

echo "corpus: $scanned repos scanned ($fetched fetched, $cached cached)"
echo "findings: $found"
printf 'kinds: %s\n' "$(printf '%s' "$observed_kinds" | sed 's/^ //')"
printf '  true positives       : %s\n' "$tp"
printf '  known false positives: %s\n' "$known_fp"
printf '  unadjudicated        : %s\n' "$unadjudicated"
printf '  lost detections      : %s\n' "$missed"
if [ "$found" -gt 0 ]; then
    printf 'precision: %s%% (%s/%s)\n' "$((tp * 100 / found))" "$tp" "$found"
else
    printf 'precision: n/a (no findings)\n'
fi

if [ "${#new_lines[@]}" -gt 0 ]; then
    echo
    echo "Unadjudicated findings (read the clone, then add a row to expected.csv):"
    printf '  %s\n' "${new_lines[@]}"
fi
if [ "${#regression_lines[@]}" -gt 0 ]; then
    echo
    echo "Known false positives are back:"
    printf '  %s\n' "${regression_lines[@]}"
fi
if [ "${#missing_lines[@]}" -gt 0 ]; then
    echo
    echo "Adjudicated true positives no longer reported:"
    printf '  %s\n' "${missing_lines[@]}"
fi
if [ "${#failed[@]}" -gt 0 ]; then
    echo
    echo "Repos not scanned:"
    printf '  %s\n' "${failed[@]}"
fi

if [ "$unadjudicated" -gt 0 ] || [ "$known_fp" -gt 0 ] || [ "$missed" -gt 0 ] ||
   [ "${#failed[@]}" -gt 0 ]; then
    exit 1
fi
echo "corpus ok"
