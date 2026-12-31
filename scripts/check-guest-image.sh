#!/usr/bin/env bash
#
# The G8 gate: the brig guest requirements.
#
#   scripts/check-guest-image.sh [IMAGE]
#
# This is the static half of brig's own script/check-guest-image.sh:
# the binaries brig runs inside the guest, the guest account, its uid
# and the writable roots. It runs against a local image with docker
# alone, so it is a CI gate as well as a local step.
#
# brig boots the container as the last element of the profile's
# guestHome. The image's user and that account have to be the same
# one, or every file brig hands the guest belongs to somebody else.
#
# Exit codes: 0 when the image satisfies brig, 1 when it does not.
set -uo pipefail

IMAGE="${1:-genesis-pi:local}"
FAILED=0

pass() { printf 'PASS  %s\n' "$*"; }
fail() {
  printf 'FAIL  %s\n' "$*"
  FAILED=1
}
info() { printf '      %s\n' "$*"; }

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  printf 'the image %s does not exist locally\n' "$IMAGE" >&2
  exit 2
fi

# The image's declared runtime user. The image runs as root: hull on
# Linux skips its gateway admission only for uid 0, and a rootless
# install maps guest uid 0 to the invoking host user, who owns the
# guest home. An empty User means root too.
image_user="$(docker image inspect -f '{{.Config.User}}' "$IMAGE" 2>/dev/null || echo "")"
if [[ -z "$image_user" || "$image_user" == "0" || "$image_user" == "0:0" || "$image_user" == "root" || "$image_user" == "root:root" ]]; then
  pass "the image runs as root"
else
  fail "the image runs as '${image_user:-<none>}', not root"
fi

# /bin/true at that literal path: brig runs it as the readiness probe.
if docker run --rm --network none --entrypoint bash "$IMAGE" -c 'test -x /bin/true' >/dev/null 2>&1; then
  pass "/bin/true exists at that literal path"
else
  fail "/bin/true does not exist at that literal path"
fi

# The binaries brig runs in the guest.
GUEST_BINARIES="bash sh cat true sleep stat mount mkdir dirname chown chmod rm"
missing=""
for binary in $GUEST_BINARIES; do
  if ! docker run --rm --network none --entrypoint bash "$IMAGE" -c "command -v $binary" >/dev/null 2>&1; then
    missing="$missing $binary"
  fi
done
if [[ -n "$missing" ]]; then
  fail "the guest binaries are missing:$missing"
else
  pass "the guest binaries are on PATH: $GUEST_BINARIES"
fi

# The binaries the agent and the front door need.
TOOL_BINARIES="git curl jq rg node python3 pi"
missing=""
for binary in $TOOL_BINARIES; do
  if ! docker run --rm --network none --entrypoint bash "$IMAGE" -c "command -v $binary" >/dev/null 2>&1; then
    missing="$missing $binary"
  fi
done
if [[ -n "$missing" ]]; then
  fail "the agent binaries are missing:$missing"
else
  pass "the agent binaries are on PATH: $TOOL_BINARIES"
fi

# The guest account and its uid.
account="$(docker run --rm --network none --entrypoint bash "$IMAGE" -c 'id -un' 2>/dev/null || echo "")"
uid="$(docker run --rm --network none --entrypoint bash "$IMAGE" -c 'id -u' 2>/dev/null || echo "")"
if [[ "$account" == "root" ]]; then
  pass "the guest account is root"
else
  fail "the guest account is '${account:-<none>}', not root"
fi
if [[ "$uid" == "0" ]]; then
  pass "the guest account's uid is 0"
else
  fail "the guest account's uid is '${uid:-<none>}', not 0"
fi

# The writable roots: the guest home and the workspace mount point.
writable="$(docker run --rm --network none --entrypoint bash "$IMAGE" -c '
  if [ -w "$HOME" ]; then echo "home-writable $HOME"; else echo "home-not-writable $HOME"; fi
  if [ -w /work ]; then echo "work-writable /work"; else echo "work-not-writable /work"; fi
' 2>/dev/null || true)"
if printf '%s\n' "$writable" | grep -q "^work-writable "; then
  pass "/work is writable by the guest account"
else
  fail "/work is not writable by the guest account"
  info "$writable"
fi
if printf '%s\n' "$writable" | grep -q "^home-writable "; then
  pass "the guest home is writable by the guest account"
else
  fail "the guest home is not writable by the guest account"
  info "$writable"
fi

# The read-only prefixes.
readable="$(docker run --rm --network none --entrypoint bash "$IMAGE" -c '
  for dir in /opt/pi-agent /opt/pi-web /usr/local/bin; do
    if [ -r "$dir" ] && [ -x "$dir" ]; then printf "readable %s\n" "$dir"; else printf "not-readable %s\n" "$dir"; fi
  done
' 2>/dev/null || true)"
not_readable="$(printf '%s\n' "$readable" | grep "^not-readable" || true)"
if [[ -z "$not_readable" ]]; then
  pass "the install trees are readable by the guest account"
else
  fail "the install trees are not readable by the guest account"
  info "$not_readable"
fi

# The entrypoint: the one command brig runs in the guest.
if docker run --rm --network none --entrypoint bash "$IMAGE" -c 'test -x /usr/local/bin/genesis-pi' >/dev/null 2>&1; then
  pass "/usr/local/bin/genesis-pi exists and is executable"
else
  fail "/usr/local/bin/genesis-pi does not exist or is not executable"
fi

# The brig labels.
labels="$(docker image inspect -f '{{json .Config.Labels}}' "$IMAGE" 2>/dev/null || echo "{}")"
for label in "sh.brig.agent:genesis-pi" "sh.brig.agent.cli:genesis-pi" "sh.brig.variant:stock"; do
  key="${label%%:*}"
  value="${label#*:}"
  if printf '%s' "$labels" | jq -e --arg key "$key" --arg value "$value" '.[$key] == $value' >/dev/null 2>&1; then
    pass "the label $key is $value"
  else
    fail "the label $key is not $value"
  fi
done

if [[ $FAILED -eq 0 ]]; then
  printf 'the image satisfies the brig guest requirements: %s\n' "$IMAGE"
else
  printf 'the image does not satisfy the brig guest requirements: %s\n' "$IMAGE"
fi
exit $FAILED
