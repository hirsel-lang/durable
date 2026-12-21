#!/usr/bin/env bash
# Check an unchanged delivery client and its Store in both directions.
set -euo pipefail

if [[ $# != 2 ]]; then
    echo "usage: $0 PREVIOUS_COMMIT CANDIDATE_COMMIT" >&2
    exit 2
fi
cd "$(dirname "$0")/.."
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
hirsel=${HIRSEL:-hirsel}

prepare() {
    local dir=$fixture/$1 revision
    revision=$(git rev-parse --verify --end-of-options "$2^{commit}")
    echo "$1 $revision"
    mkdir -p "$dir/client"
    git archive "$revision" effect inbox coordination hirsel.lock | tar -x -C "$dir"
    cp ci/delivery-reopen/main.hirsel "$dir/client/"
    cp ci/delivery-reopen/hirsel.hdata.in "$dir/client/hirsel.hdata"
    echo 'pkg_v1.Workspace(members: ["effect", "inbox", "coordination", "client"])' > "$dir/hirsel.hdata"
    (cd "$dir" && "$hirsel" lock . && "$hirsel" check client --frozen)
}

run_phase() {
    local output
    output=$(cd "$fixture/$1" && "$hirsel" run client --frozen --dir "$fixture/store" \
        --grant Random --grant Tasks --grant Stdout -- "$2")
    echo "$output"
    grep -Fxq "delivery $2 passed" <<< "$output"
}

prepare previous "$1"
prepare candidate "$2"
mkdir "$fixture/store"
run_phase previous seed
run_phase candidate open
run_phase candidate upgrade
run_phase previous rollback
