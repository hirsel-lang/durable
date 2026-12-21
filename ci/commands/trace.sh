#!/usr/bin/env bash
set -euo pipefail

work=$(realpath "$1")
test -s "$work/observed"
src="$work/src-trace"
mkdir -p "$src"
for package in coordination effect inbox; do
    mkdir -p "$src/$package"
    cp "$package"/*.hirsel "$package/hirsel.hdata" "$src/$package/"
done
printf 'pkg_v1.Workspace(members: ["effect", "inbox", "coordination"])\n' > "$src/hirsel.hdata"
cat ci/commands/trace.hirsel >> "$src/coordination/command-model.hirsel"
cd "$src"
"${HIRSEL:-hirsel}" lock . --offline
"${HIRSEL:-hirsel}" test coordination --frozen --backend direct --rerun --test-timeout 300 -j 2 \
    --exact hirsel.ai/coordination@1/laws/served_trace --rebind-dir "root=$work"
