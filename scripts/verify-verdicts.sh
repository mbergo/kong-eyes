#!/usr/bin/env bash
# Run guardrail-observer-verdicts on a real Kong and check what it records.
#
#   scripts/verify-verdicts.sh            build, run, check, clean up
#   scripts/verify-verdicts.sh --keep     leave the containers running for a look (names start with ke-verdicts-)
#
# Self-contained: its own Docker network, no published ports, nothing shared with the Compose stack.
# Kong runs DB-less with tests/integration/verdicts/kong.yml: the synthetic fixture guardrails, the mock
# model, and file-log in place of the evaluator. tests/integration/verdicts/check.py sends the prompts and
# compares the verdict worked out from the probe trail with what each fixture says about itself.
set -euo pipefail
cd "$(dirname "$0")/.."
KEEP=0; [[ "${1:-}" == "--keep" ]] && KEEP=1
BASE="${KONG_BASE_IMAGE:-$(sed -n 's/^KONG_BASE_IMAGE=//p' .env.example)}"
PY="$(sed -n 's/^FROM //p' mock-llm/Dockerfile | head -1)"
P=ke-verdicts; NET=$P-net; OUT="$(mktemp -d)"; chmod 777 "$OUT"
cleanup() {
  [[ $KEEP -eq 1 ]] && { echo "kept: $P-kong, $P-mock-llm on network $NET; events in $OUT/events.log"; return; }
  docker rm -f $P-kong $P-mock-llm >/dev/null 2>&1 || true
  docker network rm $NET >/dev/null 2>&1 || true
  rm -rf "$OUT"
}
trap cleanup EXIT
docker rm -f $P-kong $P-mock-llm >/dev/null 2>&1 || true; docker network rm $NET >/dev/null 2>&1 || true

echo "== build"
docker build -q --build-arg KONG_BASE_IMAGE="$BASE" -t $P/kong:test kong >/dev/null
docker build -q -t $P/mock-llm:test mock-llm >/dev/null

echo "== start"
docker network create $NET >/dev/null
docker run -d --name $P-mock-llm --network $NET --network-alias mock-llm $P/mock-llm:test >/dev/null
docker run -d --name $P-kong --network $NET --network-alias kong \
  -e KONG_DATABASE=off -e KONG_DECLARATIVE_CONFIG=/cfg/kong.yml \
  -e KONG_PLUGINS=bundled,guardrail-observer,guardrail-observer-tail,guardrail-observer-verdicts,gro-probe-773,gro-probe-765,gro-probe-750,fixture-input-guard,fixture-output-guard \
  -e KONG_PROXY_LISTEN=0.0.0.0:8000 -e KONG_ADMIN_LISTEN=off -e KONG_NGINX_HTTP_CLIENT_BODY_BUFFER_SIZE=1m \
  -v "$PWD/tests/integration/verdicts/kong.yml:/cfg/kong.yml:ro" -v "$OUT:/out" $P/kong:test >/dev/null

echo "== check"
RC=0
docker run --rm --network $NET -v "$PWD/tests/integration/verdicts/check.py:/check.py:ro" -v "$OUT:/out:ro" \
  --entrypoint python "$PY" /check.py || RC=$?
if [[ $RC -ne 0 ]]; then echo "== kong log (tail)"; docker logs $P-kong 2>&1 | grep -vE ' (GET|POST) /' | tail -30; fi
exit $RC
