#!/usr/bin/env bash
set -euo pipefail

archive=$1
pack_report=$2
read -r id version root < "$pack_report"
test "$id" = hirsel.ai/auth@3
auth_version=$(sed -n 's/^    version: "\(.*\)",$/\1/p' auth/hirsel.hcfg)
test -n "$auth_version"
test "$version" = "$auth_version"
[[ $root =~ ^sha256:[0-9a-f]{64}$ ]]

fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
cp auth/tests/escape/main.hirsel "$fixture/"
cp "$archive" "$fixture/auth.hpkg"
sed "s/@AUTH_ROOT@/$root/" auth/tests/escape/hirsel.hcfg.in > "$fixture/hirsel.hcfg"
hirsel lock "$fixture"
status=0
hirsel check "$fixture" --frozen > "$fixture/check.log" 2>&1 || status=$?
cat "$fixture/check.log"
test "$status" -eq 1
grep -F 'OWN-19 field `proof` of a non-scoped type is scoped' "$fixture/check.log"
