#!/usr/bin/env bash
#
# The local QA gates against a built image.
#
#   scripts/smoke.sh [IMAGE]
#
# The gates are the ones from the QA plan that run against docker
# alone:
#
#   G2  the pins are honoured
#   G3  the toolchain is complete
#   G4  the front door comes up and answers
#   G5  no secret in the image
#   G6  the image starts with no network
#   G8  the brig guest requirements
#   G9  the size budget
#   G10 the unprovisioned start
#   G11 the toolchain refresh
#
# G1 (the build and the push) and G7 (the signature) need the
# registry: they are CI gates. The brig boot is a local acceptance
# step, on the box that runs brig.
set -uo pipefail

IMAGE="${1:-genesis-pi:local}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WORKDIR="$(mktemp -d)"
FAILED=0

pass() { printf 'PASS  %s\n' "$*"; }
fail() {
  printf 'FAIL  %s\n' "$*"
  FAILED=1
}
info() { printf '      %s\n' "$*"; }

cleanup() {
  docker rm -f pi-smoke pi-unprovisioned pi-unprovisioned-again pi-foreign pi-refresh >/dev/null 2>&1 || true
  docker volume rm -f pi-g10-home pi-g10-foreign-home pi-g11-home >/dev/null 2>&1 || true
  rm -rf "$WORKDIR"
}
trap cleanup EXIT

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  printf 'the image %s does not exist; run `make build` first\n' "$IMAGE" >&2
  exit 2
fi

# The pins, from the repository.
if [[ -f "$REPO_ROOT/versions.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  . "$REPO_ROOT/versions.env"
  set +a
fi
PORT="${FRONTDOOR_PORT:-30141}"

# The front door's answer. A status below 500 is the readiness signal.
front_door_status() {
  docker exec "$1" curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/" 2>/dev/null || echo "000"
}

# A command inside the image, bypassing the entrypoint. The entrypoint
# serves the front door whatever it is given, so a check that wants a
# different command has to replace it.
in_image() {
  local program="$1"
  shift
  docker run --rm --network none --entrypoint "$program" "$IMAGE" "$@"
}

wait_for_front_door() {
  local container="$1"
  local timeout="${2:-90}"
  local waited=0
  local status=""
  while [ "$waited" -lt "$timeout" ]; do
    if ! docker inspect "$container" >/dev/null 2>&1; then
      return 1
    fi
    status="$(front_door_status "$container")"
    case "$status" in
    '' | *[!0-9]*)
      ;;
    *)
      if [ "$status" -ge 100 ] && [ "$status" -lt 500 ]; then
        return 0
      fi
      ;;
    esac
    sleep 2
    waited=$((waited + 2))
  done
  return 1
}

container_is_running() {
  [[ "$(docker inspect -f '{{.State.Status}}' "$1" 2>/dev/null || echo unknown)" == "running" ]]
}

# --------------------------------------------------------------------------
# G2: the pins are honoured
# --------------------------------------------------------------------------
printf '\n== G2  the pins are honoured ==\n'
pi_version="$(in_image pi --version 2>/dev/null | tr -d '[:space:]')"
pi_web_version="$(in_image cat /opt/pi-web/VERSION 2>/dev/null | tr -d '[:space:]')"
python_version="$(in_image python3 --version 2>/dev/null | awk '{print $2}')"
bundled_pi="$(in_image node -p \
  "require('/opt/pi-web/node_modules/@earendil-works/pi-coding-agent/package.json').version" 2>/dev/null | tr -d '[:space:]')"
toolchain_ref="$(in_image cat /opt/pi-agent/GENESIS_AGENT_TOOLS_REF 2>/dev/null | tr -d '[:space:]')"

info "pinned pi:      ${PI_VERSION:-?} / image ${pi_version:-?}"
info "pinned pi-web:  ${PI_WEB_VERSION:-?} / image ${pi_web_version:-?}"
info "pinned python:  ${PYTHON_VERSION:-?} / image ${python_version:-?}"
info "pinned toolchain: ${GENESIS_AGENT_TOOLS_REF:-?} / image ${toolchain_ref:-?}"
info "the front door bundles pi ${bundled_pi:-?}"

if [[ -n "${PI_VERSION:-}" && "$pi_version" == "$PI_VERSION" ]]; then
  pass "G2 pi is the pinned version"
else
  fail "G2 pi is ${pi_version:-?}, the pin is ${PI_VERSION:-?}"
fi
if [[ -n "${PI_WEB_VERSION:-}" && "$pi_web_version" == "$PI_WEB_VERSION" ]]; then
  pass "G2 pi-web is the pinned version"
else
  fail "G2 pi-web is ${pi_web_version:-?}, the pin is ${PI_WEB_VERSION:-?}"
fi
if [[ -n "${PYTHON_VERSION:-}" && "$python_version" == "$PYTHON_VERSION".* ]]; then
  pass "G2 python matches the pin"
else
  fail "G2 python is ${python_version:-?}, the pin is ${PYTHON_VERSION:-?}"
fi
if [[ -n "${GENESIS_AGENT_TOOLS_REF:-}" && "$toolchain_ref" == "$GENESIS_AGENT_TOOLS_REF" ]]; then
  pass "G2 the toolchain is the pinned commit"
else
  fail "G2 the toolchain is ${toolchain_ref:-?}, the pin is ${GENESIS_AGENT_TOOLS_REF:-?}"
fi
# The coherence check: the front door bundles the pi SDK at an exact
# version. A mismatch is a broken image, not a bump.
if [[ -n "${PI_VERSION:-}" && "$bundled_pi" == "$PI_VERSION" ]]; then
  pass "G2 the front door bundles the pinned pi"
else
  fail "G2 the front door bundles pi ${bundled_pi:-?}, the image pins ${PI_VERSION:-?}"
fi

# --------------------------------------------------------------------------
# G3: the toolchain is complete
# --------------------------------------------------------------------------
printf '\n== G3  the toolchain is complete ==\n'
CLIS="pi pi-web gac genesis web gmail arxiv markitdown youtube-transcript personalize pisess subagent external my-extensions optin agent-workspace pi-yolo ntfy python3 node git curl"
missing=""
for cli in $CLIS; do
  if ! in_image bash -c "command -v $cli" >/dev/null 2>&1; then
    missing="$missing $cli"
  fi
done
if [[ -n "$missing" ]]; then
  fail "G3 missing binaries:$missing"
else
  pass "G3 every expected binary is on PATH"
fi

staged="$(in_image bash -c '
  printf "%s %s\n" \
    "$(find /opt/pi-agent/home/.pi/agent/extensions -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)" \
    "$(find /opt/pi-agent/home/.agents/skills -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)"
' 2>/dev/null || echo "0 0")"
staged_extensions="$(printf '%s' "$staged" | awk '{print $1}')"
staged_skills="$(printf '%s' "$staged" | awk '{print $2}')"
info "the staged profile holds $staged_extensions extensions and $staged_skills skills"
if [ "${staged_extensions:-0}" -ge 5 ]; then
  pass "G3 the staged profile holds the extensions"
else
  fail "G3 the staged profile holds ${staged_extensions:-0} extensions, at least 5 are expected"
fi
if [ "${staged_skills:-0}" -ge 18 ]; then
  pass "G3 the staged profile holds the skills"
else
  fail "G3 the staged profile holds ${staged_skills:-0} skills, at least 18 are expected"
fi

# --------------------------------------------------------------------------
# G4: the front door comes up and answers
# --------------------------------------------------------------------------
printf '\n== G4  the front door comes up and answers ==\n'
docker rm -f pi-smoke >/dev/null 2>&1 || true
docker run -d --name pi-smoke "$IMAGE" >/dev/null 2>&1
if wait_for_front_door pi-smoke 90; then
  pass "G4 the front door answers GET / with $(front_door_status pi-smoke)"
else
  fail "G4 the front door did not answer within 90s"
  docker logs pi-smoke 2>&1 | tail -n 30 | sed 's/^/      /'
fi
if container_is_running pi-smoke; then
  pass "G4 the container is still running"
else
  fail "G4 the container is $(docker inspect -f '{{.State.Status}}' pi-smoke 2>/dev/null || echo unknown)"
fi
pid1="$(docker exec pi-smoke bash -lc 'cat /proc/1/cmdline | tr "\0" " "' 2>/dev/null || echo "")"
if [[ "$pid1" == *pi-web.js* ]]; then
  pass "G4 pid 1 is the front door: $pid1"
else
  fail "G4 pid 1 is not the front door: $pid1"
fi

# --------------------------------------------------------------------------
# G5: no secret in the image
# --------------------------------------------------------------------------
printf '\n== G5  no secret in the image ==\n'
if bash "$SCRIPT_DIR/scan-secrets.sh" "$IMAGE"; then
  pass "G5 the image carries no secret"
else
  fail "G5 the image carries a secret"
fi

# --------------------------------------------------------------------------
# G6: the image starts with no network
# --------------------------------------------------------------------------
printf '\n== G6  the image starts with no network ==\n'
docker rm -f pi-nonetwork >/dev/null 2>&1 || true
docker run -d --name pi-nonetwork --network none "$IMAGE" >/dev/null 2>&1
if wait_for_front_door pi-nonetwork 90; then
  pass "G6 the front door answers with --network none"
else
  fail "G6 the front door does not answer with --network none"
  docker logs pi-nonetwork 2>&1 | tail -n 30 | sed 's/^/      /'
fi
docker rm -f pi-nonetwork >/dev/null 2>&1 || true

# --------------------------------------------------------------------------
# G8: the brig guest requirements
# --------------------------------------------------------------------------
printf '\n== G8  the brig guest requirements ==\n'
if bash "$SCRIPT_DIR/check-guest-image.sh" "$IMAGE"; then
  pass "G8 the image satisfies the brig guest requirements"
else
  fail "G8 the image does not satisfy the brig guest requirements"
fi

# --------------------------------------------------------------------------
# G9: the size budget
# --------------------------------------------------------------------------
printf '\n== G9  the size budget ==\n'
uncompressed="$(docker image inspect -f '{{.Size}}' "$IMAGE" 2>/dev/null || echo 0)"
info "uncompressed: $uncompressed bytes"
if [ "${uncompressed:-0}" -le 2500000000 ]; then
  pass "G9 the uncompressed image is within the 2.5 GB budget"
else
  fail "G9 the uncompressed image is $uncompressed bytes, the budget is 2.5 GB"
fi
compressed="$(docker save "$IMAGE" 2>/dev/null | gzip -c | wc -c | tr -d ' ')"
info "compressed: $compressed bytes (docker save | gzip)"
if [ "${compressed:-0}" -le 600000000 ]; then
  pass "G9 the compressed image is within the 600 MB budget"
else
  fail "G9 the compressed image is $compressed bytes, the budget is 600 MB"
fi

# --------------------------------------------------------------------------
# G10: the unprovisioned start
# --------------------------------------------------------------------------
printf '\n== G10  the unprovisioned start ==\n'
docker rm -f pi-unprovisioned pi-unprovisioned-again pi-foreign >/dev/null 2>&1 || true
docker volume rm -f pi-g10-home pi-g10-foreign-home >/dev/null 2>&1 || true
docker volume create pi-g10-home >/dev/null 2>&1

# Nothing is provisioned: no models.json, no settings file, no
# credential file, anywhere.
docker run -d --name pi-unprovisioned --network none \
  -v pi-g10-home:/home/pi "$IMAGE" >/dev/null 2>&1
if wait_for_front_door pi-unprovisioned 90; then
  pass "G10 the front door answers with nothing provisioned"
else
  fail "G10 the front door does not answer with nothing provisioned"
  docker logs pi-unprovisioned 2>&1 | tail -n 30 | sed 's/^/      /'
fi
if container_is_running pi-unprovisioned; then
  pass "G10 the container stays up with nothing provisioned"
else
  fail "G10 the container is $(docker inspect -f '{{.State.Status}}' pi-unprovisioned 2>/dev/null || echo unknown)"
fi

report="$(docker logs pi-unprovisioned 2>&1)"
if printf '%s\n' "$report" | grep -q "models: none at"; then
  pass "G10 the report names the missing model configuration"
else
  fail "G10 the report does not name the missing model configuration"
  printf '%s\n' "$report" | tail -n 20 | sed 's/^/      /'
fi
if printf '%s\n' "$report" | grep -q "auth: no PI_WEB_PASSWORD"; then
  pass "G10 the report names the missing front door password"
else
  fail "G10 the report does not name the missing front door password"
fi

# The profile is materialised, and nothing is provisioned.
materialised="$(docker exec pi-unprovisioned bash -c '
  printf "%s %s %s\n" \
    "$(find "$HOME/.pi/agent/extensions" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)" \
    "$(find "$HOME/.agents/skills" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)" \
    "$(test -f "$HOME/.pi/agent/settings.json" && echo yes || echo no)"
' 2>/dev/null || echo "0 0 no")"
info "the materialised profile holds $(printf '%s' "$materialised" | awk '{print $1}') extensions and $(printf '%s' "$materialised" | awk '{print $2}') skills"
if [ "$(printf '%s' "$materialised" | awk '{print $1}')" = "$staged_extensions" ] &&
  [ "$(printf '%s' "$materialised" | awk '{print $2}')" = "$staged_skills" ]; then
  pass "G10 the profile is materialised"
else
  fail "G10 the profile is not materialised ($materialised, the staged profile holds $staged_extensions/$staged_skills)"
fi
if docker exec pi-unprovisioned bash -c 'test ! -f "$HOME/.pi/agent/models.json"' >/dev/null 2>&1; then
  pass "G10 no model configuration was invented"
else
  fail "G10 a model configuration was materialised"
fi

# The user's own work: an extension and a CLI in the guest home.
docker exec pi-unprovisioned bash -c '
  mkdir -p "$HOME/.pi/agent/extensions/mine" "$HOME/.local/bin"
  echo "export const mine = true" > "$HOME/.pi/agent/extensions/mine/index.ts"
  printf "#!/bin/sh\necho mine\n" > "$HOME/.local/bin/mine"
  chmod +x "$HOME/.local/bin/mine"
' >/dev/null 2>&1

# A second instance against the same profile: one front door, not two.
docker run --rm --network none -v pi-g10-home:/home/pi "$IMAGE" >"$WORKDIR/second.txt" 2>&1
second_code=$?
if [ "$second_code" -eq 0 ] && grep -q "already serves this profile" "$WORKDIR/second.txt"; then
  pass "G10 a second instance does not start a second front door"
else
  fail "G10 a second instance exited $second_code without the single-instance message"
  tail -n 5 "$WORKDIR/second.txt" | sed 's/^/      /'
fi

# A foreign argument (brig's keep-alive): the image serves anyway.
docker volume create pi-g10-foreign-home >/dev/null 2>&1
docker run -d --name pi-foreign --network none \
  -v pi-g10-foreign-home:/home/pi "$IMAGE" sleep infinity >/dev/null 2>&1
if wait_for_front_door pi-foreign 90; then
  pass "G10 the image serves even when brig's keep-alive is passed as an argument"
else
  fail "G10 the image does not serve when a foreign argument is passed"
  docker logs pi-foreign 2>&1 | tail -n 20 | sed 's/^/      /'
fi
docker rm -f pi-foreign >/dev/null 2>&1 || true

# A second start against the same profile: the user's own files are
# untouched, the managed files are still there.
docker rm -f pi-unprovisioned >/dev/null 2>&1 || true
docker run -d --name pi-unprovisioned-again --network none \
  -v pi-g10-home:/home/pi "$IMAGE" >/dev/null 2>&1
if wait_for_front_door pi-unprovisioned-again 90; then
  pass "G10 the front door answers on the second start"
else
  fail "G10 the front door does not answer on the second start"
fi
if docker exec pi-unprovisioned-again bash -c 'test -f "$HOME/.pi/agent/extensions/mine/index.ts"' >/dev/null 2>&1; then
  pass "G10 the user's own extension survived the second start"
else
  fail "G10 the user's own extension did not survive the second start"
fi
if docker exec pi-unprovisioned-again bash -c 'test -x "$HOME/.local/bin/mine"' >/dev/null 2>&1; then
  pass "G10 the user's own CLI survived the second start"
else
  fail "G10 the user's own CLI did not survive the second start"
fi
if docker exec pi-unprovisioned-again bash -c 'command -v mine' >/dev/null 2>&1; then
  pass "G10 the user's own CLI is on the PATH"
else
  fail "G10 the user's own CLI is not on the PATH"
fi

# --------------------------------------------------------------------------
# G11: the toolchain refresh
# --------------------------------------------------------------------------
# The image's toolchain pin moved: the managed files are refreshed and
# the files the user created are not.
printf '\n== G11  the toolchain refresh ==\n'
docker rm -f pi-refresh >/dev/null 2>&1 || true
docker volume rm -f pi-g11-home >/dev/null 2>&1 || true
docker volume create pi-g11-home >/dev/null 2>&1

docker run -d --name pi-refresh --network none \
  -v pi-g11-home:/home/pi "$IMAGE" >/dev/null 2>&1
if wait_for_front_door pi-refresh 90; then
  pass "G11 the first start materialises the profile"
else
  fail "G11 the first start does not come up"
  docker logs pi-refresh 2>&1 | tail -n 20 | sed 's/^/      /'
fi

# A stale stamp and a tampered managed file: as if the image's toolchain
# pin had moved under the sandbox's feet. The user's own extension is
# not a managed file and has to survive.
docker exec pi-refresh bash -c '
  printf "tampered by the gate\n" > "$HOME/.pi/agent/PROFILE.md"
  printf "0000000\n" > "$HOME/.pi/agent/.genesis-pi-toolchain-ref"
  mkdir -p "$HOME/.pi/agent/extensions/mine"
  printf "export const mine = true\n" > "$HOME/.pi/agent/extensions/mine/index.ts"
' >/dev/null 2>&1

docker rm -f pi-refresh >/dev/null 2>&1 || true
docker run -d --name pi-refresh --network none \
  -v pi-g11-home:/home/pi "$IMAGE" >/dev/null 2>&1
if wait_for_front_door pi-refresh 90; then
  pass "G11 the second start comes up"
else
  fail "G11 the second start does not come up"
  docker logs pi-refresh 2>&1 | tail -n 20 | sed 's/^/      /'
fi

refresh_log="$(docker logs pi-refresh 2>&1)"
if printf '%s\n' "$refresh_log" | grep -q "the image's toolchain changed (0000000 -> "; then
  pass "G11 the report names the toolchain change"
else
  fail "G11 the report does not name the toolchain change"
  printf '%s\n' "$refresh_log" | grep '\[genesis-pi\]' | head -n 10 | sed 's/^/      /'
fi

if docker exec pi-refresh bash -c 'grep -q "tampered by the gate" "$HOME/.pi/agent/PROFILE.md"' >/dev/null 2>&1; then
  fail "G11 the tampered managed file was not refreshed"
else
  pass "G11 the tampered managed file was refreshed"
fi

stamp="$(docker exec pi-refresh bash -c 'cat "$HOME/.pi/agent/.genesis-pi-toolchain-ref"' 2>/dev/null | tr -d '[:space:]')"
if [[ -n "${GENESIS_AGENT_TOOLS_REF:-}" && "$stamp" == "$GENESIS_AGENT_TOOLS_REF" ]]; then
  pass "G11 the version stamp names the image's toolchain pin"
else
  fail "G11 the version stamp is ${stamp:-?}, the pin is ${GENESIS_AGENT_TOOLS_REF:-?}"
fi

if docker exec pi-refresh bash -c 'test -f "$HOME/.pi/agent/extensions/mine/index.ts"' >/dev/null 2>&1; then
  pass "G11 the user's own extension survived the refresh"
else
  fail "G11 the user's own extension did not survive the refresh"
fi

printf '\n'
if [[ $FAILED -eq 0 ]]; then
  printf 'all local gates passed for %s\n' "$IMAGE"
else
  printf 'some local gates failed for %s\n' "$IMAGE"
fi
exit $FAILED
