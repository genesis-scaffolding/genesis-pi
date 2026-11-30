#!/usr/bin/env bash
#
# The genesis-pi sandbox entrypoint.
#
#   1. resolve the profile home (relocate it when it is not writable)
#   2. materialise the baked toolchain into $HOME/.pi/agent
#   3. apply the launcher's provisioning contract
#   4. exec the requested command (the front door by default)
#
# The image's default command is "front-door": the front door is the
# sandbox's canonical process, one long-running foreground server on the
# documented port. Any other command runs after the same materialisation
# and validation, so a debugging session gets the same profile.
set -euo pipefail

TOOLCHAIN_ROOT="${PI_TOOLCHAIN_ROOT:-/opt/pi-agent}"
WEB_ROOT="${PI_WEB_ROOT:-/opt/pi-web}"
PROFILE_HOME_FALLBACK="${PI_PROFILE_HOME:-/tmp/pi-home}"
CONTRACT_ROOT="${PI_CONTRACT_ROOT:-$HOME/.pi/launcher}"
PROVISION_REQUIRED="${PI_PROVISION_REQUIRED:-0}"
# The contract's front door environment, while it is being applied. It
# holds a secret, so it is removed as soon as it has been sourced, and
# by a trap if the container dies in the meantime.
CONTRACT_ENV_FILE=""

# The entrypoint's own lines go to stderr: stdout belongs to the
# command the container was asked to run.
log() { printf '[entrypoint] %s\n' "$*" >&2; }
warn() { printf '[entrypoint] WARNING: %s\n' "$*" >&2; }
die() {
  printf '[entrypoint] ERROR: %s\n' "$*" >&2
  exit 1
}

# --------------------------------------------------------------------------
# 1. the profile home
# --------------------------------------------------------------------------
resolve_profile_home() {
  local home="${HOME:-/home/pi}"
  if [[ -d "$home" && -w "$home" ]]; then
    export HOME="$home"
    return
  fi
  mkdir -p "$PROFILE_HOME_FALLBACK" 2>/dev/null || true
  if [[ ! -w "$PROFILE_HOME_FALLBACK" ]]; then
    die "no writable profile home: $home is not writable and $PROFILE_HOME_FALLBACK is not writable either"
  fi
  export HOME="$PROFILE_HOME_FALLBACK"
  warn "profile home relocated to $HOME (the previous home was not writable)"
}

# --------------------------------------------------------------------------
# 2. the toolchain
# --------------------------------------------------------------------------
materialise_toolchain() {
  local staged="$TOOLCHAIN_ROOT/home"
  local agent_dir="$HOME/.pi/agent"
  local name source target

  mkdir -p "$agent_dir" "$HOME/.agents/skills"

  for name in settings.json models.json PERSONA.md PROFILE.md WORKSPACE.md optin-catalog.json external-clis.yaml; do
    source="$staged/.pi/agent/$name"
    target="$agent_dir/$name"
    [[ -f "$source" ]] || continue
    [[ -e "$target" ]] && continue
    cp -a "$source" "$target"
    log "materialised $target"
  done

  for name in extensions lib; do
    source="$staged/.pi/agent/$name"
    target="$agent_dir/$name"
    [[ -d "$source" ]] || continue
    [[ -e "$target" ]] && continue
    cp -a "$source" "$target"
    log "materialised $target"
  done

  if [[ -d "$staged/.agents/skills" ]]; then
    for source in "$staged/.agents/skills"/*/; do
      [[ -d "$source" ]] || continue
      name="$(basename "$source")"
      target="$HOME/.agents/skills/$name"
      [[ -e "$target" ]] && continue
      cp -a "$source" "$target"
    done
    log "materialised the skills into $HOME/.agents/skills"
  fi
}

# --------------------------------------------------------------------------
# 3. the provisioning contract
# --------------------------------------------------------------------------
manifest_workspace() {
  local manifest="$1"
  [[ -f "$manifest" ]] || return 0
  python3 - "$manifest" <<'PY' 2>/dev/null || true
import json
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as handle:
        data = json.load(handle)
except Exception:
    raise SystemExit(0)
if not isinstance(data, dict):
    raise SystemExit(0)
workspace = data.get("workspace")
if isinstance(workspace, str) and workspace.startswith("/"):
    print(workspace)
PY
}

apply_contract() {
  local workspace="$1"

  if [[ -n "$CONTRACT_ROOT" && -d "$CONTRACT_ROOT" ]]; then
    CONTRACT_ENV_FILE="$(mktemp "${TMPDIR:-/tmp}/pi-frontdoor-env.XXXXXX")"
    chmod 600 "$CONTRACT_ENV_FILE"
    # The env file holds the front door's password. A container killed
    # in this window must not leave it in the writable layer.
    trap 'rm -f "$CONTRACT_ENV_FILE"' EXIT INT TERM
    if ! pi-provision apply \
      --contract-root "$CONTRACT_ROOT" \
      --workspace "$workspace" \
      --env-file "$CONTRACT_ENV_FILE"; then
      die "the provisioning contract is invalid; refusing to serve"
    fi
    if [[ -s "$CONTRACT_ENV_FILE" ]]; then
      set -a
      # shellcheck disable=SC1090
      . "$CONTRACT_ENV_FILE"
      set +a
      log "front door environment applied from the contract"
    fi
    rm -f "$CONTRACT_ENV_FILE"
    CONTRACT_ENV_FILE=""
    trap - EXIT INT TERM
  else
    if [[ "$PROVISION_REQUIRED" == "1" ]]; then
      die "no provisioning contract at $CONTRACT_ROOT and PI_PROVISION_REQUIRED=1"
    fi
    warn "no provisioning contract at $CONTRACT_ROOT; starting in development mode"
  fi
}

# --------------------------------------------------------------------------
# 4. the front door
# --------------------------------------------------------------------------
link_default_cwd() {
  local workspace="$1"
  local link="$HOME/pi-cwd"
  [[ "${PI_LINK_DEFAULT_CWD:-1}" == "1" ]] || return 0
  [[ -n "$workspace" && -d "$workspace" ]] || return 0
  [[ -e "$link" || -L "$link" ]] && return 0
  ln -s "$workspace" "$link" 2>/dev/null || true
}

start_front_door() {
  local workspace="$1"
  shift || true

  export PORT="${PORT:-30141}"
  export PI_WEB_HOSTNAME="${PI_WEB_HOSTNAME:-0.0.0.0}"
  export PI_WEB_NO_OPEN="${PI_WEB_NO_OPEN:-1}"
  export PI_WEB_SKIP_VERSION_CHECK="${PI_WEB_SKIP_VERSION_CHECK:-1}"
  export PI_WEB_IDLE_TIMEOUT_MS="${PI_WEB_IDLE_TIMEOUT_MS:-0}"
  export PI_CODING_AGENT_DIR="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
  export PI_OFFLINE="${PI_OFFLINE:-1}"
  export PI_SKIP_VERSION_CHECK="${PI_SKIP_VERSION_CHECK:-1}"
  export PI_TELEMETRY="${PI_TELEMETRY:-0}"
  export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
  mkdir -p "$XDG_CONFIG_HOME"

  link_default_cwd "$workspace"
  if [[ -n "$workspace" && -d "$workspace" ]]; then
    cd "$workspace" || true
  fi

  log "starting the front door on $PI_WEB_HOSTNAME:$PORT"
  exec node "$WEB_ROOT/bin/pi-web.js" "$@"
}

# --------------------------------------------------------------------------
# run
# --------------------------------------------------------------------------
resolve_profile_home
materialise_toolchain

WORKSPACE="${PI_WORKSPACE:-}"
if [[ -z "$WORKSPACE" ]]; then
  WORKSPACE="$(manifest_workspace "$CONTRACT_ROOT/manifest.json")"
fi
[[ -n "$WORKSPACE" ]] || WORKSPACE="$PWD"
log "workspace: $WORKSPACE"

apply_contract "$WORKSPACE"

if [[ $# -eq 0 ]]; then
  set -- front-door
fi

case "$1" in
front-door)
  shift
  start_front_door "$WORKSPACE" "$@"
  ;;
*)
  exec "$@"
  ;;
esac
