#!/bin/sh
# Verifies `bloodytoml` and `bloodytoml_testkit` like an external user:
# clean isolated workspaces, zero test-helper leakage, Git tag install, and negative compile tests.
# Run with `mise run integration` or `mise run verify-consumers`.
set -eu
cd "$(dirname "$0")/../../.."
root=$PWD
blood=$(command -v blood)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

consumers="offline testkit"
misuse="doc_mutated_under_node forged_node node_outlives_bytes node_outlives_doc"
from_git="bloodytoml"

die() { echo "verify-consumers: $*" >&2; exit 1; }

same_names() { # what, wanted names, found names
    wanted=$(printf '%s\n' $2 | sort)
    found=$(printf '%s\n' $3 | sort)
    [ "$wanted" = "$found" ] || die "$1 differ. Wanted: $(echo $wanted). Found: $(echo $found)."
}

# Copy a product package without its tests or test_deps.
product() { # package folder, workspace
    mkdir -p "$2/pkg"
    cp -R "$root/pkg/$1" "$2/pkg/$1"
    find "$2/pkg/$1" -name '*_tests.blood' -delete
    sed '/test_deps:/,/^    \]/d' "$root/pkg/$1/package.blood" >"$2/pkg/$1/package.blood"
    if grep -rqE 'bloodytoml_(testkit|rules|suite|bench)' "$2/pkg/$1"; then
        die "pkg/$1 references a test helper"
    fi
}

workspace() { # folder, members...
    dir=$1; shift
    list=$(printf '"%s", ' "$@")
    printf 'Workspace {\n    members: [%s]\n}\n' "${list%, }" >"$dir/workspace.blood"
}

consumer_offline() {
    ws=$tmp/offline
    product bloodytoml "$ws"
    mkdir -p "$ws/pkg/bdev/consumer"
    cp -R "$root/pkg/bdev/consumer/offline" "$ws/pkg/bdev/consumer/offline"
    workspace "$ws" pkg/bloodytoml pkg/bdev/consumer/offline
    cd "$ws"
    "$blood" check --all-errors --db "$tmp/db-offline"
    "$blood" test pkg/bdev/consumer/offline --db "$tmp/db-offline" | tee "$ws/result"
    grep -qE 'executed=[1-9]' "$ws/result" || die "offline ran no test"
}

consumer_testkit() {
    ws=$tmp/testkit
    product bloodytoml "$ws"
    cp -R "$root/pkg/bloodytoml-testkit" "$ws/pkg/bloodytoml-testkit"
    find "$ws/pkg/bloodytoml-testkit" -name '*_tests.blood' -delete
    mkdir -p "$ws/pkg/bdev/consumer"
    cp -R "$root/pkg/bdev/consumer/testkit" "$ws/pkg/bdev/consumer/testkit"
    workspace "$ws" pkg/bloodytoml pkg/bloodytoml-testkit pkg/bdev/consumer/testkit
    cd "$ws"
    "$blood" check --all-errors --db "$tmp/db-testkit"
    "$blood" test pkg/bdev/consumer/testkit --db "$tmp/db-testkit" | tee "$ws/result"
    grep -qE 'executed=[1-9]' "$ws/result" || die "testkit ran no test"
    deps=$("$blood" map --deps --limit 1000 --db "$tmp/db-testkit" pkg/bdev/consumer/testkit)
    if printf '%s\n' "$deps" | grep -q 'pkg/bloodytoml-testkit'; then
        die "production dependency closure leaked pkg/bloodytoml-testkit: $deps"
    fi
}

# Install `bloodytoml` from a local Git tag into a fresh app and run it.
installed() { # library, expected lockfile packages
    ws=$tmp/from-git-$1
    mkdir -p "$ws/repo/pkg"
    cp -R "$root/pkg/bloodytoml" "$ws/repo/pkg/bloodytoml"
    workspace "$ws/repo" 'pkg/*'
    cd "$ws/repo"
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
    git init -q
    git add -A
    git -c user.name=consumer -c user.email=consumer@example.invalid commit -qm 'Release tag for consumer test'
    git tag v0.0.1

    export BLOOD_PKG_ALLOW_LOCAL=1 BLOOD_PKG_CACHE="$ws/cache"
    cd "$ws"
    "$blood" new my-app >"$ws/new"
    cd my-app
    "$blood" pkg add "file://$ws/repo" --tag v0.0.1 --name "$1" --path "pkg/$1"
    same_names "packages that $1 brings along" "$2" "$(sed -n 's/^ *name: "\(.*\)"$/\1/p' package.lock)"
    cp "$root/pkg/bdev/consumer/from-git/$1.blood" main.blood
    want=$(sed -n '1s,^//~ prints ,,p' main.blood)
    got=$("$blood" run --db "$tmp/db-from-git-$1")
    [ -n "$want" ] && [ "$got" = "$want" ] || die "$1 from Git printed '$got' instead of '$want'"
    echo "printed as expected: $got"
}

# Each misuse program must be refused at the marked line with the marked code, and
# its `//~ fixed` twin must compile cleanly.
refused() {
    ws=$tmp/misuse
    product bloodytoml "$ws"
    mkdir -p "$ws/pkg/misuse"
    workspace "$ws" pkg/bloodytoml pkg/misuse
    printf 'Package {\n    name: "misuse"\n    caps: []\n    deps: [\n        Dep { name: "bloodytoml", source: .Path { path: "../bloodytoml" } }\n    ]\n}\n' \
        >"$ws/pkg/misuse/package.blood"
    cd "$ws"
    for name in $misuse; do
        file=$root/pkg/bdev/consumer/misuse/$name.blood
        mark=$(sed '/^\/\/~ fixed$/q' "$file" | grep -nE '//~ [a-z_]+$' | grep -v '//~ fixed$')
        line=${mark%%:*}
        code=${mark##* }
        sed '/^\/\/~ fixed$/,$d' "$file" >pkg/misuse/main.blood
        if out=$("$blood" check --all-errors --db "$tmp/db-misuse" 2>&1); then die "$name compiles"; fi
        printf '%s\n' "$out" | grep -qE "rejected $code: .*main\.blood:$line:" || die "$name fails for another reason: $out"
        printf '%s\n' "$out" | grep -q 'error: 1 definition' || die "$name has more than one error: $out"
        sed '1,/^\/\/~ fixed$/d' "$file" >pkg/misuse/main.blood
        "$blood" check --all-errors --db "$tmp/db-misuse" >"$ws/result" 2>&1 || die "$name: the fixed twin fails: $(cat "$ws/result")"
        echo "refused as expected: $name ($code)"
    done
}

same_names consumers "$consumers from-git misuse" "$(cd pkg/bdev/consumer && ls -d */ | tr -d /)"
same_names 'misuse programs' "$misuse" "$(cd pkg/bdev/consumer/misuse && ls *.blood | sed 's/\.blood$//')"
same_names 'programs from Git' "$from_git" "$(cd pkg/bdev/consumer/from-git && ls *.blood | sed 's/\.blood$//')"

(consumer_offline) >"$tmp/offline.log" 2>&1 & echo "$! offline" >>"$tmp/jobs"
(consumer_testkit) >"$tmp/testkit.log" 2>&1 & echo "$! testkit" >>"$tmp/jobs"
(refused) >"$tmp/misuse.log" 2>&1 & echo "$! misuse" >>"$tmp/jobs"
(installed bloodytoml bloodytoml) >"$tmp/from-git-bloodytoml.log" 2>&1 & echo "$! from-git-bloodytoml" >>"$tmp/jobs"

failed=0
while read -r pid name; do
    if wait "$pid"; then echo "ok   $name"; else failed=1; echo "FAIL $name"; fi
    sed 's/^/     /' "$tmp/$name.log"
done <"$tmp/jobs"
exit $failed
