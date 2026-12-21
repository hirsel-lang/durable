#!/usr/bin/env bash
set -euo pipefail

work=$(realpath "$1")
role=$2
case "$role" in
    producer) exclude='^$' ;;
    receiver) exclude='Net\((Resolve|Tls|Connect)' ;;
    *) exit 2 ;;
esac
mkdir -p "$work/$role"
if [[ ! -f $work/ca.pem ]]; then
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 \
        -subj '/CN=Loopback CA' -keyout "$work/ca.key" -out "$work/ca.pem"
    openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
        -subj '/CN=localhost' -keyout "$work/server.key" -out "$work/server.csr"
    openssl x509 -req -in "$work/server.csr" -CA "$work/ca.pem" -CAkey "$work/ca.key" -days 1 \
        -extfile <(printf 'subjectAltName=DNS:localhost\nextendedKeyUsage=serverAuth\n') -out "$work/server.pem"
fi
roots=$(sha256sum "$work/ca.pem" | cut -d' ' -f1)
mkdir -p "$work/src-$role/$role"
for package in coordination effect inbox; do
    mkdir -p "$work/src-$role/$package"
    cp "$package"/*.hirsel "$package/hirsel.hdata" "$work/src-$role/$package/"
done
cp ci/commands/shared.hirsel "$work/src-$role/$role/"
cp "ci/commands/$role.hirsel" "$work/src-$role/$role/main.hirsel"
sed -E "/$exclude/d; s/@ROLE@/$role/g; s/@ROOTS@/$roots/g" ci/commands/hirsel.hdata.in > "$work/src-$role/$role/hirsel.hdata"
printf 'pkg_v1.Workspace(members: ["effect", "inbox", "coordination", "%s"])\n' "$role" > "$work/src-$role/hirsel.hdata"
cd "$work/src-$role"
"${HIRSEL:-hirsel}" lock . --offline
"${HIRSEL:-hirsel}" build "$role" --no-debug-bundle --frozen --backend direct --set build.root_limit=1342177280 -o "$work/$role/app"
