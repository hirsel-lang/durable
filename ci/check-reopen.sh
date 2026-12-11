#!/usr/bin/env bash
# Reopens a Store written by an earlier hirsel.ai/auth@3 release and reads it
# with the packed auth@3 archive. The six table names and their codecs must not change.
set -euo pipefail

old_archive=$1
old_pack=$2
new_archive=$3
new_pack=$4
read -r _ _ old_root < "$old_pack"
read -r new_id new_version new_root < "$new_pack"
test "$new_id" = hirsel.ai/auth@3
auth_version=$(sed -n 's/^    version: "\(.*\)",$/\1/p' auth/hirsel.hcfg)
test -n "$auth_version"
test "$new_version" = "$auth_version"
[[ $old_root =~ ^sha256:[0-9a-f]{64}$ ]]
[[ $new_root =~ ^sha256:[0-9a-f]{64}$ ]]

fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
cp auth/tests/reopen/main.hirsel "$fixture/"

render() {
    sed "s|@AUTH_ROOT@|$2|" "$1" > "$fixture/hirsel.hcfg"
}

cp "$old_archive" "$fixture/auth.hpkg"
render auth/tests/reopen/hirsel-old.hcfg.in "$old_root"
(cd "$fixture" && hirsel lock . && hirsel run . --frozen --dir . --grant Random --grant Tasks \
    --grant Stdout -- seed) > "$fixture/seeded"
mapfile -t seeded < "$fixture/seeded"
test "${#seeded[@]}" -eq 3

cp "$new_archive" "$fixture/auth.hpkg"
render auth/tests/reopen/hirsel.hcfg.in "$new_root"
(cd "$fixture" && hirsel lock . && hirsel run . --frozen --dir . --grant Random --grant Tasks \
    --grant Stdout -- reopen "${seeded[0]}" "${seeded[1]}" "${seeded[2]}") \
    > "$fixture/reopened"
grep -Fx 'reopened existing Auth data' "$fixture/reopened"
