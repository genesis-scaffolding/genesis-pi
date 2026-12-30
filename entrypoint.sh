#!/usr/bin/env bash
#
# The genesis-pi entrypoint: the one command brig runs in the guest.
#
#   1. resolve the home (relocate it when it is not writable)
#   2. materialise the baked toolchain into the home
#   3. print the start-up report
#   4. take the single-instance lock
#   5. serve the front door
#
# brig boots the container with "sleep infinity" as the command, so the
# image's CMD never runs. The entrypoint therefore serves whatever it
# is given, unless the first argument names a known subcommand:
#
#   genesis-pi              serve the front door
#   genesis-pi serve        serve the front door
#   genesis-pi exec CMD...  run CMD after the same materialisation
#   genesis-pi shell        run bash -l
#   genesis-pi --version    print the image's version block and exit
#   anything else           serve the front door, and say what was ignored
#
# Nothing in the image is required. A missing model configuration, a
# missing setting, a missing credential: the container starts and the
# report names what is missing.
set -euo pipefail

TOOLCHAIN_ROOT="${PI_TOOLCHAIN_ROOT:-/opt/pi-agent}"
WEB_ROOT="${PI_WEB_ROOT:-/opt/pi-web}"

# The entrypoint's own lines go to stderr: stdout belongs to the
# command the container was asked to run.
log() { printf '[genesis-pi] %s\n' "$*" >&2; }

read_version() {
  local file="$1"
  local value=""
  if [[ -f "$file" ]]; then
    value="$(cat "$file" 2>/dev/null || true)"
  fi
  printf '%s' "${value:-unknown}"
}

IMAGE_VERSION="$(read_version "$TOOLCHAIN_ROOT/IMAGE_VERSION")"
PI_VERSION="$(read_version "$TOOLCHAIN_ROOT/PI_VERSION")"
PI_WEB_VERSION="$(read_version "$WEB_ROOT/VERSION")"
TOOLCHAIN_REF="$(read_version "$TOOLCHAIN_ROOT/GENESIS_AGENT_TOOLS_REF")"
PORT_PIN="$(read_version "$TOOLCHAIN_ROOT/PORT")"
if [[ "$PORT_PIN" == "unknown" ]]; then
  # The port is baked into the image from FRONTDOOR_PORT. The literal is
  # the last resort, for an entrypoint run outside the image.
  PORT_PIN="30141"
fi

HOME_NOTE="writable"
WORKSPACE=""
WORKSPACE_SOURCE=""

# --------------------------------------------------------------------------
# 1. the home
# --------------------------------------------------------------------------
resolve_home() {
  local home="${HOME:-/home/pi}"
  local fallback

  if [[ -d "$home" && -w "$home" ]]; then
    export HOME="$home"
    HOME_NOTE="writable"
    return
  fi

  # The fallback is created here, by the runtime user, at run time. It
  # is never baked: a baked fallback belongs to root and breaks every
  # uid but zero.
  fallback="${PI_PROFILE_HOME:-/tmp/genesis-pi-home-$(id -u)}"
  mkdir -p "$fallback" 2>/dev/null || true
  export HOME="$fallback"
  HOME_NOTE="relocated from $home"
  if [[ ! -w "$fallback" ]]; then
    log "ERROR: no writable home: $home is not writable and $fallback is not writable either"
  else
    log "home: relocated to $fallback ($home is not writable)"
  fi
}

# Everything that depends on the home is computed here, once, after the
# home is resolved, and exported. Nothing else in the image reads a
# home.
export_home_environment() {
  export PI_CODING_AGENT_DIR="$HOME/.pi/agent"
  export XDG_CONFIG_HOME="$HOME/.config"
  export PATH="$HOME/.local/bin:$TOOLCHAIN_ROOT/bin:/usr/local/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin"
  mkdir -p "$XDG_CONFIG_HOME" "$HOME/.local/bin" 2>/dev/null || true
}

# --------------------------------------------------------------------------
# 2. the toolchain
# --------------------------------------------------------------------------
install_managed_file() {
  local source="$1" target="$2" refresh="$3"
  if [[ -e "$target" ]]; then
    if [[ "$refresh" != "1" ]]; then
      return 0
    fi
    rm -rf "$target"
    cp -a "$source" "$target"
    log "refreshed $target"
    return 0
  fi
  cp -a "$source" "$target"
  log "materialised $target"
}

install_managed_dir() {
  local source="$1" target="$2" refresh="$3"
  if [[ -e "$target" ]]; then
    if [[ "$refresh" != "1" ]]; then
      return 0
    fi
    rm -rf "$target"
    cp -a "$source" "$target"
    log "refreshed $target"
    return 0
  fi
  mkdir -p "$(dirname "$target")"
  cp -a "$source" "$target"
  log "materialised $target"
}

materialise_toolchain() {
  local staged="$TOOLCHAIN_ROOT/home"
  local agent_dir="$PI_CODING_AGENT_DIR"
  local stamp_file="$agent_dir/.genesis-pi-toolchain-ref"
  local stamp="" refresh="0"
  local name source target

  mkdir -p "$agent_dir" "$HOME/.agents/skills" 2>/dev/null || true

  # A version stamp: when the image's toolchain pin moved, the managed
  # files are refreshed. Anything the user created is left alone.
  if [[ -f "$stamp_file" ]]; then
    stamp="$(cat "$stamp_file" 2>/dev/null || true)"
    if [[ "$stamp" != "$TOOLCHAIN_REF" ]]; then
      refresh="1"
      log "toolchain: the image's toolchain changed ($stamp -> $TOOLCHAIN_REF), the managed files are refreshed"
    fi
  fi

  # The default files.
  for name in settings.json PERSONA.md PROFILE.md WORKSPACE.md optin-catalog.json external-clis.yaml; do
    source="$staged/.pi/agent/$name"
    target="$agent_dir/$name"
    if [[ -f "$source" ]]; then
      install_managed_file "$source" "$target" "$refresh"
    fi
  done

  # The shared libraries.
  source="$staged/.pi/agent/lib"
  target="$agent_dir/lib"
  if [[ -d "$source" ]]; then
    install_managed_dir "$source" "$target" "$refresh"
  fi

  # The extensions, one by one, so a user's own extension survives.
  if [[ -d "$staged/.pi/agent/extensions" ]]; then
    for source in "$staged/.pi/agent/extensions"/*/; do
      [[ -d "$source" ]] || continue
      name="$(basename "$source")"
      target="$agent_dir/extensions/$name"
      install_managed_dir "${source%/}" "$target" "$refresh"
    done
  fi

  # The skills, one by one, for the same reason.
  if [[ -d "$staged/.agents/skills" ]]; then
    for source in "$staged/.agents/skills"/*/; do
      [[ -d "$source" ]] || continue
      name="$(basename "$source")"
      target="$HOME/.agents/skills/$name"
      install_managed_dir "${source%/}" "$target" "$refresh"
    done
  fi

  printf '%s\n' "$TOOLCHAIN_REF" > "$stamp_file" 2>/dev/null || true
}

# --------------------------------------------------------------------------
# 3. the workspace
# --------------------------------------------------------------------------
resolve_workspace() {
  if [[ -n "${BRIG_PROJECT:-}" ]]; then
    if [[ -d "$BRIG_PROJECT" ]]; then
      WORKSPACE="$BRIG_PROJECT"
      WORKSPACE_SOURCE="BRIG_PROJECT"
      return
    fi
    log "workspace: BRIG_PROJECT names $BRIG_PROJECT, which is not a directory; falling back"
  fi
  if [[ -d /work ]]; then
    WORKSPACE="/work"
    WORKSPACE_SOURCE="the default"
    return
  fi
  WORKSPACE="$PWD"
  WORKSPACE_SOURCE="the working directory"
}

# --------------------------------------------------------------------------
# 4. the start-up report
# --------------------------------------------------------------------------
count_entries() {
  local dir="$1"
  local count=0
  if [[ -d "$dir" ]]; then
    while IFS= read -r _; do
      count=$((count + 1))
    done < <(find "$dir" -mindepth 1 -maxdepth 1 -type d 2>/dev/null)
  fi
  printf '%s' "$count"
}

print_report() {
  local mode="$1"
  local agent_dir="$PI_CODING_AGENT_DIR"
  local extensions skills profile_items

  extensions="$(count_entries "$agent_dir/extensions")"
  skills="$(count_entries "$HOME/.agents/skills")"

  profile_items="$extensions extensions, $skills skills"
  if [[ -f "$agent_dir/settings.json" ]]; then
    profile_items="$profile_items, settings.json"
  fi

  log "image: genesis-pi $IMAGE_VERSION (toolchain $TOOLCHAIN_REF, pi $PI_VERSION, pi-web $PI_WEB_VERSION)"
  log "home: $HOME ($HOME_NOTE)"
  log "profile: $agent_dir ($profile_items)"
  log "workspace: $WORKSPACE ($WORKSPACE_SOURCE)"

  if [[ -f "$agent_dir/models.json" ]]; then
    log "models: $agent_dir/models.json"
  else
    log "models: none at $agent_dir/models.json (the agent has no model configured)"
  fi

  if [[ -n "${PI_WEB_PASSWORD:-}" ]]; then
    log "auth: PI_WEB_PASSWORD is set"
  else
    log "auth: no PI_WEB_PASSWORD (anyone who can reach the published port reaches the agent)"
  fi

  if [[ "$mode" == "serve" ]]; then
    log "serving: http://${PI_WEB_HOSTNAME:-0.0.0.0}:${PORT:-$PORT_PIN}"
  fi
}

print_version() {
  printf 'genesis-pi %s\n' "$IMAGE_VERSION"
  printf '  toolchain %s\n' "$TOOLCHAIN_REF"
  printf '  pi         %s\n' "$PI_VERSION"
  printf '  pi-web     %s\n' "$PI_WEB_VERSION"
}

# --------------------------------------------------------------------------
# 5. the single-instance guard
# --------------------------------------------------------------------------
# The entrypoint is both the image's ENTRYPOINT and the profile's
# binary:. Under an attached brig run, both can happen. Two front doors
# on one port is a failure, so the second instance exits.
acquire_lock() {
  local lock_file="$HOME/.pi/genesis-pi.lock"
  mkdir -p "$HOME/.pi" 2>/dev/null || true
  if ! exec 9>"$lock_file"; then
    log "WARNING: the single-instance lock could not be taken ($lock_file is not writable)"
    return 0
  fi
  if flock -n 9; then
    return 0
  fi
  log "another genesis-pi instance already serves this profile; nothing to do"
  exit 0
}

# --------------------------------------------------------------------------
# 6. the front door
# --------------------------------------------------------------------------
link_default_cwd() {
  local workspace="$1"
  local link="$HOME/pi-cwd"
  if [[ "${PI_LINK_DEFAULT_CWD:-1}" != "1" ]]; then
    return 0
  fi
  if [[ -z "$workspace" || ! -d "$workspace" ]]; then
    return 0
  fi
  if [[ -e "$link" || -L "$link" ]]; then
    return 0
  fi
  ln -s "$workspace" "$link" 2>/dev/null || true
}

serve() {
  export PORT="${PORT:-$PORT_PIN}"
  export PI_WEB_HOSTNAME="${PI_WEB_HOSTNAME:-0.0.0.0}"
  export PI_WEB_NO_OPEN="${PI_WEB_NO_OPEN:-1}"
  export PI_WEB_SKIP_VERSION_CHECK="${PI_WEB_SKIP_VERSION_CHECK:-1}"
  export PI_WEB_IDLE_TIMEOUT_MS="${PI_WEB_IDLE_TIMEOUT_MS:-0}"
  export PI_OFFLINE="${PI_OFFLINE:-1}"
  export PI_SKIP_VERSION_CHECK="${PI_SKIP_VERSION_CHECK:-1}"
  export PI_TELEMETRY="${PI_TELEMETRY:-0}"

  link_default_cwd "$WORKSPACE"
  if [[ -n "$WORKSPACE" && -d "$WORKSPACE" ]]; then
    cd "$WORKSPACE" || true
  fi

  # exec: the front door is the process the sandbox holds, so SIGTERM
  # from brig reaches it directly.
  exec node "$WEB_ROOT/bin/pi-web.js"
}

# --------------------------------------------------------------------------
# run
# --------------------------------------------------------------------------
main() {
  case "${1:-}" in
  --version | version)
    # The version block needs nothing from the machine: no home, no
    # profile, no materialisation.
    print_version
    exit 0
    ;;
  esac

  resolve_home
  export_home_environment
  materialise_toolchain
  resolve_workspace

  case "${1:-}" in
  serve)
    print_report serve
    acquire_lock
    serve
    ;;
  exec)
    shift
    if [[ $# -eq 0 ]]; then
      log "ERROR: exec needs a command"
      exit 2
    fi
    print_report exec
    exec "$@"
    ;;
  shell)
    print_report shell
    exec bash -l
    ;;
  "")
    print_report serve
    acquire_lock
    serve
    ;;
  *)
    # brig's keep-alive arrives here. The image serves anyway.
    log "ignoring the command '$*'; serving the front door instead"
    print_report serve
    acquire_lock
    serve
    ;;
  esac
}

main "$@"
