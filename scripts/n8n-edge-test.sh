#!/usr/bin/env bash
# Checks the n8n public edge from outside (tracker 09.019): only allowlisted
# webhook paths may reach n8n; everything else must be 404, plain HTTP refused.
#
#   scripts/n8n-edge-test.sh <webhook-host> [allowed-path ...]
#
# Allowed paths (the part after /webhook/) are probed with an empty POST and
# should NOT return 404 (n8n answers, usually 401/403 with header auth).
set -uo pipefail

host=${1:?usage: $0 <webhook-host> [allowed-path ...]}
shift
fail=0

check() { # expected method path
  local code
  code=$(curl -s -o /dev/null -m 15 -X "$2" -w '%{http_code}' "https://${host}$3")
  if [[ "$code" == "$1" ]]; then echo "ok   $2 $3 -> $code"; else echo "FAIL $2 $3 -> $code (expected $1)"; fail=1; fi
}

for p in / /webhook/test /webhook-test/test /webhook-waiting/test /form/test /rest/settings /rest/login /signin /healthz /mcp-server/http /api/v1/workflows; do
  check 404 GET "$p"
done
check 404 POST /webhook/test

code=$(curl -s -o /dev/null -m 15 -w '%{http_code}' "http://${host}/")
if [[ "$code" == "403" ]]; then echo "ok   GET http:// -> 403"; else echo "FAIL GET http:// -> $code (expected 403)"; fail=1; fi

for p in "$@"; do
  code=$(curl -s -o /dev/null -m 15 -X POST -w '%{http_code}' "https://${host}/webhook/${p}")
  if [[ "$code" != "404" ]]; then echo "ok   POST /webhook/${p} reaches n8n -> $code"; else echo "FAIL POST /webhook/${p} -> 404 (allowlisted path blocked)"; fail=1; fi
done

exit $fail
