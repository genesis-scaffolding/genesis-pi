#!/usr/bin/env bash
#
# The local QA gates against a built image.
#
#   scripts/smoke.sh [IMAGE]
#
# The gates are the ones from the QA plan that can run without the
# launcher and without the fleet:
#
#   C3  the toolchain is complete
#   C5  no secret in the image
#   C6  the image starts without network
#   C8  the profile relocation works
#   C9  the front door is the long-running process
#   C10 the contract is enforced
#
# The CI gates that need a registry (C1, C2, C7) and the acceptance
# steps that need the launcher and the cluster (L1-L9) are not here.
set -uo pipefail

IMAGE="${1:-genesis-pi:local}"
WORKDIR="$(mktemp -d)"
FAILED=0

pass() { printf 'PASS  %s\n' "$*"; }
fail() {
  printf 'FAIL  %s\n' "$*"
  FAILED=1
}
info() { printf '      %s\n' "$*"; }

cleanup() {
  docker rm -f pi-smoke >/dev/null 2>&1 || true
  rm -rf "$WORKDIR"
}
trap cleanup EXIT

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  printf 'the image %s does not exist; run `make build` first\n' "$IMAGE" >&2
  exit 2
fi

# --------------------------------------------------------------------------
# C3: the toolchain is complete
# --------------------------------------------------------------------------
printf '\n== C3  the toolchain is complete ==\n'
CLIS="pi pi-web gac genesis web gmail arxiv markitdown youtube-transcript personalize pisess subagent external my-extensions optin agent-workspace ntfy pi-provision python3 node git curl"
missing=""
for cli in $CLIS; do
  if ! docker run --rm --network none "$IMAGE" bash -c "command -v $cli" >/dev/null 2>&1; then
    missing="$missing $cli"
  fi
done
if [[ -n "$missing" ]]; then
  fail "C3 missing binaries:$missing"
else
  pass "C3 every expected binary is on PATH"
fi

# --------------------------------------------------------------------------
# C5: no secret in the image
# --------------------------------------------------------------------------
printf '\n== C5  no secret in the image ==\n'
secret_files="$(docker run --rm --network none --entrypoint bash "$IMAGE" -c '
  find / -xdev -type f \
    \( -name "auth.json" -o -name "*-tokens.json" -o -name "gmail-config.json" \
       -o -name "ntfy-config.yaml" -o -name "web-config.json" -o -name ".env" \) \
    -not -path "/proc/*" -not -path "/sys/*" 2>/dev/null | head -n 20
' 2>/dev/null)"
if [[ -n "$secret_files" ]]; then
  fail "C5 the image carries credential files:"
  info "$secret_files"
else
  pass "C5 no credential file in the image"
fi
if docker run --rm --network none --entrypoint env "$IMAGE" 2>/dev/null | grep -q "PI_WEB_PASSWORD"; then
  fail "C5 the image environment carries a front door password"
else
  pass "C5 the image environment carries no front door password"
fi
secret_text="$(docker run --rm --network none --entrypoint bash "$IMAGE" -c '
  grep -rIl --exclude-dir=node_modules --exclude-dir=.next \
    -e "PI_WEB_PASSWORD=" -e "GENESIS_API_KEY" -e "sk-ant-" \
    /opt/pi-agent/home /home /etc /root 2>/dev/null | head -n 20
' 2>/dev/null)"
if [[ -n "$secret_text" ]]; then
  fail "C5 the image contains credential-looking text:"
  info "$secret_text"
else
  pass "C5 no credential-looking text in the image"
fi
if docker history --no-trunc "$IMAGE" 2>/dev/null | grep -qiE "PI_WEB_PASSWORD=|sk-ant-|auth\.json"; then
  fail "C5 the build history mentions a secret"
else
  pass "C5 the build history mentions no secret"
fi

# --------------------------------------------------------------------------
# C6: the image starts without network
# --------------------------------------------------------------------------
printf '\n== C6  the image starts without network ==\n'
if docker run --rm --network none "$IMAGE" pi --version >/dev/null 2>&1; then
  pass "C6 pi runs with --network none"
else
  fail "C6 pi does not run with --network none"
fi
docker rm -f pi-smoke >/dev/null 2>&1 || true
docker run -d --name pi-smoke --network none "$IMAGE" >/dev/null 2>&1
sleep 8
if docker exec pi-smoke node -e "fetch('http://127.0.0.1:'+(process.env.PORT||30141)).then(r=>process.exit(r.status<500?0:1)).catch(()=>process.exit(1))" >/dev/null 2>&1; then
  pass "C6 the front door answers its probe with --network none"
else
  fail "C6 the front door does not answer its probe with --network none"
  docker logs pi-smoke 2>&1 | tail -n 20 | sed 's/^/      /'
fi

# --------------------------------------------------------------------------
# C9: the front door is the long-running process
# --------------------------------------------------------------------------
printf '\n== C9  the front door is the long-running process ==\n'
status="$(docker inspect -f '{{.State.Status}}' pi-smoke 2>/dev/null || echo unknown)"
if [[ "$status" == "running" ]]; then
  pass "C9 the container is still running"
else
  fail "C9 the container is $status"
fi
pid1="$(docker exec pi-smoke bash -lc 'cat /proc/1/cmdline | tr "\0" " "' 2>/dev/null || echo "")"
if [[ "$pid1" == *pi-web.js* ]]; then
  pass "C9 pid 1 is the front door: $pid1"
else
  fail "C9 pid 1 is not the front door: $pid1"
fi
stop_start="$(date +%s)"
docker stop -t 10 pi-smoke >/dev/null 2>&1
stop_end="$(date +%s)"
if [[ $((stop_end - stop_start)) -le 12 ]]; then
  pass "C9 the container stops on SIGTERM"
else
  fail "C9 the container took $((stop_end - stop_start))s to stop"
fi

# --------------------------------------------------------------------------
# C8: the profile relocation works
# --------------------------------------------------------------------------
printf '\n== C8  the profile relocation works ==\n'
docker rm -f pi-ro >/dev/null 2>&1 || true
if docker run --rm --read-only --tmpfs /tmp --network none \
  "$IMAGE" bash -lc 'echo "HOME=$HOME"; test -w "$HOME"; mkdir -p "$HOME/.pi/agent" && touch "$HOME/.pi/agent/probe"' >"$WORKDIR/ro.txt" 2>&1; then
  pass "C8 the profile root is writable under a read-only root filesystem"
  info "$(head -n 1 "$WORKDIR/ro.txt")"
else
  fail "C8 the profile root is not writable under a read-only root filesystem"
  info "$(tail -n 5 "$WORKDIR/ro.txt")"
fi

# --------------------------------------------------------------------------
# C10: the contract is enforced
# --------------------------------------------------------------------------
printf '\n== C10  the contract is enforced ==\n'
CONTRACT="$WORKDIR/launcher"
WORKSPACE="$WORKDIR/workspace"
mkdir -p "$CONTRACT" "$WORKSPACE/.pi"

cat >"$CONTRACT/manifest.json" <<'JSON'
{
  "schema": "genesis-pi/provision/1",
  "workspace": "/workspace",
  "endpoints": {"model_gateway": "http://bifrost.genesis.svc.cluster.local:8090/v1"},
  "frontdoor": {"port": 30141, "bind": "0.0.0.0"}
}
JSON
cat >"$WORKSPACE/.pi/gac-tokens.json" <<'JSON'
{"access_token": "not-a-real-token", "api_host": "http://gac-api.gac.svc.cluster.local:8766"}
JSON
cat >"$WORKSPACE/.pi/genesis-tokens.json" <<'JSON'
{"access_token": "not-a-real-token", "api_host": "http://genesis-api.genesis.svc.cluster.local:8765"}
JSON

docker rm -f pi-contract >/dev/null 2>&1 || true
docker run -d --name pi-contract --network none \
  -v "$CONTRACT:/home/pi/.pi/launcher:ro" \
  -v "$WORKSPACE:/workspace" \
  "$IMAGE" >/dev/null 2>&1
sleep 8
contract_status="$(docker inspect -f '{{.State.Status}}' pi-contract 2>/dev/null || echo unknown)"
if [[ "$contract_status" == "running" ]]; then
  pass "C10 a valid contract starts the front door"
else
  fail "C10 a valid contract does not start the front door ($contract_status)"
  docker logs pi-contract 2>&1 | tail -n 20 | sed 's/^/      /'
fi
docker rm -f pi-contract >/dev/null 2>&1 || true

# An invalid manifest: a loopback model gateway.
cat >"$CONTRACT/manifest.json" <<'JSON'
{
  "schema": "genesis-pi/provision/1",
  "workspace": "/workspace",
  "endpoints": {"model_gateway": "http://127.0.0.1:8090/v1"}
}
JSON
docker run --rm --network none \
  -v "$CONTRACT:/home/pi/.pi/launcher:ro" \
  -v "$WORKSPACE:/workspace" \
  "$IMAGE" >"$WORKDIR/invalid.txt" 2>&1
invalid_code=$?
if [[ $invalid_code -ne 0 ]]; then
  pass "C10 an invalid contract exits non-zero and never serves"
  grep -m1 "loopback" "$WORKDIR/invalid.txt" | sed 's/^/      /'
else
  fail "C10 an invalid contract was accepted"
fi

# No contract at all: development mode, unless it is required.
docker run --rm --network none "$IMAGE" bash -c 'true' >"$WORKDIR/none.txt" 2>&1
if grep -q "development mode" "$WORKDIR/none.txt"; then
  pass "C10 an absent contract starts in development mode"
else
  fail "C10 an absent contract did not report development mode"
fi
docker run --rm --network none -e PI_PROVISION_REQUIRED=1 "$IMAGE" >"$WORKDIR/required.txt" 2>&1
required_code=$?
if [[ $required_code -ne 0 ]]; then
  pass "C10 PI_PROVISION_REQUIRED=1 without a contract exits non-zero"
else
  fail "C10 PI_PROVISION_REQUIRED=1 without a contract was accepted"
fi

printf '\n'
if [[ $FAILED -eq 0 ]]; then
  printf 'all local gates passed for %s\n' "$IMAGE"
else
  printf 'some local gates failed for %s\n' "$IMAGE"
fi
exit $FAILED
