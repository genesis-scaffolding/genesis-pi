#!/usr/bin/env bash
#
# Assemble the docker build context.
#
#   <context>/Dockerfile
#   <context>/entrypoint.sh
#   <context>/versions.env
#   <context>/network-manifest.json
#   <context>/pi-provision/         the contract consumer (src/genesis_pi)
#   <context>/pi-web/               package.json + package-lock.json
#   <context>/my-agent-skills/      the pinned checkout of the toolchain repo
#
# The CI workflow and `make build` both call this, so the local build and
# the CI build see the same context.
#
# Usage: scripts/assemble-context.sh [CONTEXT_DIR]
#   CONTEXT_DIR   where to assemble (default: <repo>/.build-context)
#
# Environment:
#   MY_AGENT_SKILLS_DIR   the toolchain checkout to copy in
#                         (default: <repo>/../my-agent-skills)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONTEXT_DIR="${1:-$REPO_ROOT/.build-context}"
TOOLCHAIN_DIR="${MY_AGENT_SKILLS_DIR:-$REPO_ROOT/../my-agent-skills}"

log() { printf '[assemble-context] %s\n' "$*"; }
die() {
  printf '[assemble-context] ERROR: %s\n' "$*" >&2
  exit 1
}

[[ -d "$TOOLCHAIN_DIR" ]] || die "the toolchain checkout $TOOLCHAIN_DIR does not exist"

rm -rf "$CONTEXT_DIR"
mkdir -p "$CONTEXT_DIR"

cp "$REPO_ROOT/Dockerfile" \
   "$REPO_ROOT/entrypoint.sh" \
   "$REPO_ROOT/versions.env" \
   "$REPO_ROOT/network-manifest.json" \
   "$REPO_ROOT/.dockerignore" \
   "$CONTEXT_DIR/"

mkdir -p "$CONTEXT_DIR/pi-provision"
cp -a "$REPO_ROOT/src/genesis_pi" "$CONTEXT_DIR/pi-provision/"
rm -rf "$CONTEXT_DIR/pi-provision/genesis_pi/__pycache__"
cp -a "$REPO_ROOT/pi-web" "$CONTEXT_DIR/pi-web"
mkdir -p "$CONTEXT_DIR/profile"
cp -a "$REPO_ROOT/profile/." "$CONTEXT_DIR/profile/"

# The toolchain checkout, without the parts the image does not need.
mkdir -p "$CONTEXT_DIR/my-agent-skills"
tar -C "$TOOLCHAIN_DIR" \
  --exclude=.git \
  --exclude=.venv \
  --exclude=node_modules \
  --exclude=.pytest_cache \
  --exclude=.ruff_cache \
  --exclude='*/__pycache__' \
  --exclude=.pi \
  --exclude=.cptr \
  -cf - . | tar -C "$CONTEXT_DIR/my-agent-skills" -xf -

log "assembled $CONTEXT_DIR"
log "toolchain: $TOOLCHAIN_DIR ($(git -C "$TOOLCHAIN_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown))"
