#!/bin/sh
# Holds every rule against many random texts in release mode. One run uses about two cores, so there
# is one job unless `JOBS` says more.
# Usage: pkg/bdev/rules/fuzz.sh [texts per rule] [first seed]
set -eu
cd "$(dirname "$0")/../../.."
texts=${1:-20000}
first=${2:-0}
jobs=${JOBS:-1}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
die() { echo "fuzz: $*" >&2; exit 1; }

run() { blood "$@"; }

# One seed draws this many texts.
each=$(sed -n 's/^const EACH: u64 = \([0-9]*\)$/\1/p' pkg/bdev/rules/rules_tests.blood)
[ -n "$each" ] || die "rules_tests.blood does not say how many texts one seed draws"
seeds=$(((texts + each - 1) / each))

# Runs that share a store wait for each other. So one builds everything, and each job gets a copy.
# This one also shows which rules draw from a seed.
run test --engine native --release --skip-tag vm --seeds "$first:1" pkg/bdev/rules --db "$tmp/db" >"$tmp/build" 2>&1 ||
    { cat "$tmp/build" >&2; exit 1; }
sed -n 's/^bloodytoml_rules\.\(.*\) (depth .*$/\1/p' "$tmp/build" | grep -E '^(R[0-9]|both readers) ' | sort >"$tmp/rules"
count=$(wc -l <"$tmp/rules" | tr -d ' ')
[ "$count" -ge 1 ] || die "found no rules"
copy() { cp -c -R "$1" "$2" 2>/dev/null || { rm -rf "$2"; cp -R "$1" "$2"; }; }

job() { # number
    awk -v jobs="$jobs" -v job="$1" 'NR % jobs == job' "$tmp/rules" | {
        bad=0
        while IFS= read -r rule; do
            run test --engine native --release --exact -k "bloodytoml_rules.$rule" --seeds "$first:$seeds" pkg/bdev/rules \
                --db "$tmp/db-$1" </dev/null >"$tmp/out-$1" 2>&1 && grep -q 'executed=1 ' "$tmp/out-$1" ||
                { bad=1; echo "FAIL $rule"; cat "$tmp/out-$1"; }
        done
        exit "$bad"
    }
}

pids=
n=0
while [ "$n" -lt "$jobs" ]; do
    copy "$tmp/db" "$tmp/db-$n"
    job "$n" >"$tmp/log-$n" &
    pids="$pids $!"
    n=$((n + 1))
done
failed=0
for pid in $pids; do wait "$pid" || failed=1; done
if [ "$failed" = 1 ]; then cat "$tmp"/log-* >&2; exit 1; fi
echo "ok: $count rules held for $((seeds * each)) texts each, seeds $first to $((first + seeds - 1))"
