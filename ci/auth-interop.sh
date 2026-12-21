#!/usr/bin/env bash
# From the workspace containing the staged consumer, drives packed auth
# against dex in Chromium. Starts two dex
# instances (the second issues ID tokens that expired an hour ago) and one
# interop app for each, then runs auth/tests/interop/interop.spec.mjs.
#
# Environment:
#   AUTH_INTEROP_WORK    scratch directory (default: a fresh mktemp -d, removed on exit)
#   AUTH_INTEROP_CHROME  a local Chrome executable; unset uses Playwright's pinned Chromium
#   AUTH_INTEROP_CASES   expected passing case count (default 6)
#   AUTH_INTEROP_FAILURE_LOGS  retain only app stdout here on failure
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
interop=$repo/auth/tests/interop
dex_image=ghcr.io/dexidp/dex@sha256:65b72ca0f4b0bf6d4ada84ec21da8851782563404ac7b8f926923d27ceced9ab # v2.46.1
cases=${AUTH_INTEROP_CASES:-6}
if [[ -n ${AUTH_INTEROP_WORK:-} ]]; then
  work=$AUTH_INTEROP_WORK
  mkdir -p "$work"
  keep=1
else
  work=$(mktemp -d)
  keep=0
fi
tag=auth-interop-$$
apps=()

cleanup() {
  local status=$?
  for pid in "${apps[@]}"; do
    if [[ $(ps -o comm= -p "$pid") == hirsel ]]; then
      kill -TERM -- "-$pid" 2>/dev/null || true
    fi
  done
  docker rm -f "$tag-live" "$tag-expired" >/dev/null 2>&1 || true
  if (( status != 0 )) && [[ -n ${AUTH_INTEROP_FAILURE_LOGS:-} ]]; then
    mkdir -p "$AUTH_INTEROP_FAILURE_LOGS"
    for instance in live expired; do
      if [[ -f $work/app-$instance/app.log ]]; then
        cp -- "$work/app-$instance/app.log" "$AUTH_INTEROP_FAILURE_LOGS/$instance.log"
      fi
    done
  fi
  if [[ $keep == 0 ]]; then
    rm -rf -- "$work"
  fi
}
trap cleanup EXIT

# One throwaway CA for both dex leaves; the app pins it as its only TLS root.
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 \
  -subj "/CN=auth-interop dex CA" -keyout "$work/ca.key" -out "$work/ca.pem" 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj "/CN=localhost" \
  -keyout "$work/dex.key" -out "$work/dex.csr" 2>/dev/null
openssl x509 -req -in "$work/dex.csr" -CA "$work/ca.pem" -CAkey "$work/ca.key" -days 1 \
  -set_serial 2 -extfile <(printf 'subjectAltName=DNS:localhost\nextendedKeyUsage=serverAuth\n') \
  -out "$work/dex.crt" 2>/dev/null

# Playwright and bcryptjs at the versions package-lock.json pins.
mkdir -p "$work/pw"
cp "$interop/package.json" "$interop/package-lock.json" "$interop/playwright.config.mjs" \
  "$interop/interop.spec.mjs" "$work/pw/"
(cd "$work/pw" && npm ci --ignore-scripts --no-audit --no-fund >/dev/null)
if [[ -z ${AUTH_INTEROP_CHROME:-} ]]; then
  (cd "$work/pw" && npx playwright install --with-deps chromium)
fi

# A fresh password for dex's one static user, never written outside the work dir.
password=$(openssl rand -hex 16)
hash=$(cd "$work/pw" && INTEROP_PASSWORD=$password node -e \
  'console.log(require("bcryptjs").hashSync(process.env.INTEROP_PASSWORD, 10))')

start_dex() { # name dex_port app_port id_token_expiry cookie
  local dir=$work/dex-$1
  mkdir -p "$dir"
  cp "$work/dex.crt" "$dir/tls.crt"
  cp "$work/dex.key" "$dir/tls.key"
  sed -e "s|@DEX_PORT@|$2|g" -e "s|@APP_PORT@|$3|g" -e "s|@ID_TOKEN_EXPIRY@|$4|" \
    -e "s|@COOKIE@|$5|" -e "s|@PASSWORD_HASH@|$hash|" "$interop/dex.yaml.in" > "$dir/config.yaml"
  chmod -R a+rwX "$dir"
  docker run -d --name "$tag-$1" --network host -e DEX_SESSIONS_ENABLED=true \
    -v "$dir:/data" "$dex_image" dex serve /data/config.yaml >/dev/null
}
start_dex live 5556 5600 10m dex_session
start_dex expired 5557 5601 -1h dex_expired_session

# Direct binds the two app instances to the same executable. Each --dir .
# grant resolves in its own launch directory. The launcher supplies the
# resolver channel. Only the four public fixture settings are arguments.
roots=$(sha256sum "$work/ca.pem" | awk '{ print $1 }')
hirsel build consumer --frozen --dir . --grant Clock --grant Random --grant Tasks --grant Stdout \
  --grant Args \
  --grant "Net=Listen 127.0.0.1/32 1-65535;Connect 127.0.0.1/32 1-65535;Resolve localhost;Tls localhost 1-65535 Roots=sha256:$roots" \
  --set build.root_limit=536870912 -o interop
app=$PWD/interop

for dex in live expired; do
  timeout 60 grep -m1 -q "listening on" <(docker logs -f "$tag-$dex" 2>&1) ||
    { docker logs "$tag-$dex"; exit 1; }
done

wait_for() { # file pattern seconds pid
  timeout "$3" grep -m1 -q -- "$2" <(tail --pid="$4" -n +1 -F "$1" 2>/dev/null)
}

start_app() { # name dex_port app_port
  local dir=$work/app-$1
  mkdir -p "$dir"
  cp "$work/ca.pem" "$dir/dex-ca.pem"
  (
    cd "$dir"
    setsid hirsel launcher run "$app" -- "https://localhost:$2/dex" "https://localhost:$3" \
      "$3" interop-app > app.log 2> app.err &
    echo $! > app.pid
  )
  local pid
  pid=$(cat "$dir/app.pid")
  apps+=("$pid")
  wait_for "$dir/app.log" "auth-interop listening on $3" 600 "$pid" || { cat "$dir/app.log"; exit 1; }
}
start_app live 5556 5600
start_app expired 5557 5601

spki() { # file format
  openssl x509 -in "$1" -inform "$2" -pubkey -noout | openssl pkey -pubin -outform der |
    openssl dgst -sha256 -binary | base64
}
spki_list=$(spki "$work/app-live/app-cert.der" DER),$(spki "$work/app-expired/app-cert.der" DER),$(spki "$work/dex.crt" PEM)

# The spec's own requests (route.fetch) run in Node, which trusts the app CAs.
cat "$work/app-live/app-ca.pem" "$work/app-expired/app-ca.pem" > "$work/app-cas.pem"

report=$work/report.json
status=0
(cd "$work/pw" && NODE_EXTRA_CA_CERTS=$work/app-cas.pem INTEROP_SPKI=$spki_list INTEROP_REPORT=$report INTEROP_CHROME=${AUTH_INTEROP_CHROME:-} \
  INTEROP_APP=https://localhost:5600 INTEROP_EXPIRED_APP=https://localhost:5601 \
  INTEROP_DEX_DB=$work/dex-live/dex.db INTEROP_EXPIRED_DEX_DB=$work/dex-expired/dex.db \
  INTEROP_PASSWORD=$password npx playwright test) || status=$?

# Every case ran once and passed: nothing skipped, retried or flaky.
node -e '
  const s = require(process.argv[1]).stats;
  const want = Number(process.argv[2]);
  console.log(`auth-interop: ${s.expected} passed, ${s.unexpected} failed, ${s.flaky} flaky, ${s.skipped} skipped`);
  process.exit(s.expected === want && s.unexpected === 0 && s.flaky === 0 && s.skipped === 0 ? 0 : 1);
' "$report" "$cases"
exit "$status"
