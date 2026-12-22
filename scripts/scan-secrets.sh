#!/usr/bin/env bash
#
# The G5 gate: no secret in the image.
#
#   scripts/scan-secrets.sh IMAGE
#
# It runs against a local image (the build job scans the image it has
# just built, before it is pushed) or against a pulled one (the smoke
# job). The image is never pushed before this gate passes.
#
# Exit codes: 0 when the image carries no secret, 1 when it does.
set -uo pipefail

IMAGE="${1:-}"
if [[ -z "$IMAGE" ]]; then
  printf 'usage: %s IMAGE\n' "${0##*/}" >&2
  exit 2
fi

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

# 1. No credential file anywhere in the image.
secret_files="$(docker run --rm --network none --entrypoint bash "$IMAGE" -c '
  find / -xdev -type f \
    \( -name "auth.json" -o -name "*-tokens.json" -o -name "gmail-config.json" \
       -o -name "ntfy-config.yaml" -o -name "web-config.json" -o -name ".env" \) \
    -not -path "/proc/*" -not -path "/sys/*" 2>/dev/null | head -n 20
' 2>/dev/null)"
if [[ -n "$secret_files" ]]; then
  fail "the image carries credential files:"
  info "$secret_files"
else
  pass "no credential file in the image"
fi

# 2. No front door password in the image's environment.
if docker run --rm --network none --entrypoint env "$IMAGE" 2>/dev/null | grep -q "PI_WEB_PASSWORD"; then
  fail "the image environment carries a front door password"
else
  pass "the image environment carries no front door password"
fi

# 3. No baked model configuration. The image ships no model: whoever
# provisions the sandbox writes it into the guest home.
baked_models="$(docker run --rm --network none --entrypoint bash "$IMAGE" -c '
  find / -xdev -type f -name "models.json" \
    -not -path "/proc/*" -not -path "/sys/*" 2>/dev/null | head -n 20
' 2>/dev/null)"
if [[ -n "$baked_models" ]]; then
  fail "the image carries a baked model configuration:"
  info "$baked_models"
else
  pass "no baked model configuration in the image"
fi

# 4. No credential-looking text in the trees the image owns.
secret_text="$(docker run --rm --network none --entrypoint bash "$IMAGE" -c '
  grep -rIl --exclude-dir=node_modules --exclude-dir=.next \
    -e "PI_WEB_PASSWORD=" -e "GENESIS_API_KEY" -e "sk-ant-" \
    /opt/pi-agent/home /opt/pi-agent/entrypoint.sh /home /etc 2>/dev/null | head -n 20
' 2>/dev/null)"
if [[ -n "$secret_text" ]]; then
  fail "the image contains credential-looking text:"
  info "$secret_text"
else
  pass "no credential-looking text in the image"
fi

# 5. Nothing secret in the build history.
if docker history --no-trunc "$IMAGE" 2>/dev/null | grep -qiE "PI_WEB_PASSWORD=|sk-ant-|auth\.json"; then
  fail "the build history mentions a secret"
else
  pass "the build history mentions no secret"
fi

if [[ $FAILED -eq 0 ]]; then
  printf 'no secret in %s\n' "$IMAGE"
else
  printf 'a secret was found in %s\n' "$IMAGE"
fi
exit $FAILED
