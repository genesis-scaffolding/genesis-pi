# syntax=docker/dockerfile:1
#
# The genesis-pi sandbox image: pi, the pi-web front door and the whole
# genesis-agent-tools toolchain, in one container, for one user.
#
# It is the container brig runs. brig boots it with "sleep infinity" as
# the command, so the image's CMD never runs: the entrypoint serves the
# front door whatever it is given. See docs/image-layout.md.
#
# Build context layout (assembled by scripts/assemble-context.sh, the
# same way the CI workflow and `make build` do it):
#
#   <context>/Dockerfile
#   <context>/entrypoint.sh
#   <context>/versions.env
#   <context>/network-manifest.json
#   <context>/pi-web/               package.json + package-lock.json
#   <context>/genesis-agent-tools/      the pinned checkout of the toolchain repo
#
# Every version comes from versions.env; CI and `make build` mirror the
# values into the build arguments below. The defaults here mirror
# versions.env too, so a bare `docker build` produces the pinned image
# and not a different one. The gates compare the built image against
# versions.env (G2), so a stale default cannot reach the registry.
ARG NODE_IMAGE=node:24-bookworm-slim
ARG PI_VERSION=1.7.0
ARG PI_WEB_VERSION=0.20.0
ARG UV_VERSION=0.13.11
ARG PYTHON_VERSION=3.12
ARG PLAYWRIGHT_VERSION=1.55.0
ARG INSTALL_CHROMIUM=0
ARG GENESIS_AGENT_TOOLS_REF=0062d5861c3b0787913b71790f8ce8d02d82c202
ARG IMAGE_VERSION=0.1.0
ARG IMAGE_REVISION=unknown
ARG IMAGE_SOURCE=https://github.com/genesis-scaffolding/genesis-pi
ARG FRONTDOOR_PORT=30141

# The uv image is a stage of its own: a variable cannot be expanded in a
# `COPY --from` reference, but it can in a `FROM` line.
FROM ghcr.io/astral-sh/uv:${UV_VERSION} AS uv

FROM ${NODE_IMAGE}

ARG PI_VERSION
ARG PI_WEB_VERSION
ARG UV_VERSION
ARG PYTHON_VERSION
ARG PLAYWRIGHT_VERSION
ARG INSTALL_CHROMIUM
ARG GENESIS_AGENT_TOOLS_REF
ARG IMAGE_VERSION
ARG IMAGE_REVISION
ARG IMAGE_SOURCE
ARG FRONTDOOR_PORT

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# The utilities brig names as guest requirements (sh, bash, cat, true,
# sleep, stat, mount, mkdir, dirname, chown, chmod, rm), plus git for
# pi-web's project tools, curl for the readiness probe and the ntfy
# installer, jq for the report, ripgrep and friends for the agent.
# util-linux carries mount and flock; the entrypoint's single-instance
# guard needs flock.
#
# DEBIAN_FRONTEND is a build-time variable: it is set for apt here and
# not left in the image's environment.
RUN DEBIAN_FRONTEND=noninteractive apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      bash ca-certificates coreutils curl file git jq less procps ripgrep \
      socat tar tmux unzip util-linux xz-utils zip \
 && rm -rf /var/lib/apt/lists/*

# uv (pinned) and the uv-managed CPython (pinned). The python lives
# under the toolchain prefix so the profile stays the only writable tree.
COPY --from=uv /uv /uvx /usr/local/bin/

ENV UV_PYTHON=${PYTHON_VERSION} \
    UV_PYTHON_INSTALL_DIR=/opt/pi-agent/uv/python \
    UV_TOOL_DIR=/opt/pi-agent/uv/tools \
    UV_TOOL_BIN_DIR=/opt/pi-agent/bin \
    UV_CACHE_DIR=/var/cache/uv \
    UV_LINK_MODE=copy \
    NPM_CONFIG_CACHE=/var/cache/npm \
    HOME=/root \
    PI_TOOLCHAIN_ROOT=/opt/pi-agent \
    PI_WEB_ROOT=/opt/pi-web \
    PI_OFFLINE=1 \
    PI_SKIP_VERSION_CHECK=1 \
    PI_TELEMETRY=0 \
    PI_WEB_HOSTNAME=0.0.0.0 \
    PI_WEB_NO_OPEN=1 \
    PI_WEB_SKIP_VERSION_CHECK=1 \
    PI_WEB_IDLE_TIMEOUT_MS=0 \
    PORT=${FRONTDOOR_PORT} \
    PATH=/root/.local/bin:/opt/pi-agent/bin:/usr/local/bin:/usr/sbin:/usr/local/sbin:/usr/bin:/sbin:/bin

RUN uv python install "${PYTHON_VERSION}" \
 && python_bin="$(uv python find "${PYTHON_VERSION}")" \
 && test -n "${python_bin}" \
 && printf '#!/bin/sh\nexec "%s" "$@"\n' "${python_bin}" > /usr/local/bin/python3 \
 && chmod +x /usr/local/bin/python3 \
 && printf '#!/bin/sh\nexec "%s" "$@"\n' "${python_bin}" > /usr/local/bin/python \
 && chmod +x /usr/local/bin/python \
 && python3 --version

# pi from npm, NOT mise: the mise build is a SEA binary that forces jiti
# tryNative=false and breaks extensions whose transitive deps use
# require("X/") (the tr46/punycode case).
RUN npm install -g --ignore-scripts "@earendil-works/pi-coding-agent@${PI_VERSION}" \
 && pi --version \
 && rm -rf /var/cache/npm

# The front door: pi-web, installed from OUR lockfile (pi-web ships no
# lockfile of its own, so its dependencies would resolve afresh).
# --ignore-scripts matches pi-web's own Dockerfile: node-pty loads its
# prebuilt linux-x64/linux-arm64 binaries without an install script and
# the root postinstall only fixes macOS binaries.
COPY pi-web/ /tmp/pi-web-build/
RUN cd /tmp/pi-web-build \
 && npm ci --ignore-scripts \
 && mkdir -p /opt/pi-web \
 && cp -a node_modules/. /opt/pi-web/node_modules/ \
 && cp -a node_modules/@agegr/pi-web/bin node_modules/@agegr/pi-web/.next \
        node_modules/@agegr/pi-web/public node_modules/@agegr/pi-web/next.config.ts \
        node_modules/@agegr/pi-web/package.json /opt/pi-web/ \
 && rm -rf node_modules/@agegr/pi-web \
 && printf '%s\n' "${PI_WEB_VERSION}" > /opt/pi-web/VERSION \
 && rm -rf /tmp/pi-web-build /var/cache/npm \
 && node -e "const { rotatePreviewSecrets } = require('/opt/pi-web/bin/rotate-preview-secrets.js'); const result = rotatePreviewSecrets('/opt/pi-web/.next'); if (!result.ok) { console.error('the preview secrets could not be rotated:', result.reason); process.exit(1); } console.log('the preview secrets were rotated at build time');"

# The toolchain, baked into the read-only prefix. install.sh writes only
# under $HOME, so the build points HOME at the staging tree and moves
# the result into the prefix afterwards.
#
# The staged tree stays in the image (about 75 MB): brig mounts a host
# directory over the guest home, so the toolchain cannot live in the
# home. The entrypoint copies it in at start-up.
COPY genesis-agent-tools/ /opt/pi-agent/genesis-agent-tools/
RUN cd /opt/pi-agent/genesis-agent-tools \
 && uv build --wheel --out-dir /opt/pi-agent/dist \
 && PATH="/opt/pi-agent/home/.local/bin:$PATH" \
    HOME=/opt/pi-agent/home bash /opt/pi-agent/genesis-agent-tools/install.sh --update all \
 && (uv tool uninstall my-extensions || true) \
 && uv tool install --force /opt/pi-agent/dist/my_extensions-*.whl \
 && mkdir -p /opt/pi-agent/bin \
 && cp -a /opt/pi-agent/home/.local/bin/. /opt/pi-agent/bin/ \
 && rm -rf /opt/pi-agent/dist /opt/pi-agent/genesis-agent-tools/tests \
 && printf '%s\n' "${GENESIS_AGENT_TOOLS_REF}" > /opt/pi-agent/GENESIS_AGENT_TOOLS_REF \
 && ls /opt/pi-agent/home/.pi/agent \
 && ls /opt/pi-agent/bin

# The entrypoint: the one command brig runs in the guest. It is
# installed twice: under the toolchain prefix, where the image's own
# layout keeps it, and at /usr/local/bin, where the PATH and the brig
# profile find it.
COPY entrypoint.sh /opt/pi-agent/entrypoint.sh
COPY network-manifest.json /opt/pi-agent/network-manifest.json

RUN printf '#!/bin/sh\nexec node /opt/pi-web/bin/pi-web.js "$@"\n' \
        > /usr/local/bin/pi-web \
 && chmod +x /usr/local/bin/pi-web \
 && install -m 0755 /opt/pi-agent/entrypoint.sh /usr/local/bin/genesis-pi \
 && printf '%s\n' "${IMAGE_VERSION}" > /opt/pi-agent/IMAGE_VERSION \
 && printf '%s\n' "${PI_VERSION}" > /opt/pi-agent/PI_VERSION \
 && printf '%s\n' "${IMAGE_REVISION}" > /opt/pi-agent/IMAGE_REVISION \
 && printf '%s\n' "${FRONTDOOR_PORT}" > /opt/pi-agent/PORT \
 && /usr/local/bin/genesis-pi --version

# Chromium, the optional extra. Off by default: the toolchain does not
# use it, and brig pages the image into the guest at boot, where every
# megabyte is paid for. Build with --build-arg INSTALL_CHROMIUM=1.
ENV PLAYWRIGHT_BROWSERS_PATH=/opt/pi-agent/ms-playwright
RUN if [ "${INSTALL_CHROMIUM}" = "1" ]; then \
      npx --yes "playwright@${PLAYWRIGHT_VERSION}" install --with-deps chromium ; \
    fi

# The guest runs as root. That is not a security choice: it is what
# brig on Linux requires. The guest account brig derives is the last
# element of the profile's guestHome, so guestHome is /root. Hull on
# Linux skips its gateway admission only for uid 0, and a rootless
# install maps guest uid 0 to the invoking host user, who owns the
# guest home. Any non-root uid fails both: hvi joins the network
# gateway as that uid and is refused, and the guest home maps to a
# subordinate host uid that does not own it. The boundary is the
# microVM, not the guest account.
#
# The base image ships a "node" user on uid 1000; it is removed so the
# image carries no second account. /root/.local/bin is on the image's
# PATH: the user's own CLIs live there, and every process in the guest
# (the front door's tree and the execs brig runs) has to find them.
# The entrypoint prepends the resolved home's .local/bin again at run
# time, for the case where the profile relocates the home.
#
# /opt/pi-web/.next stays writable by the runtime user on purpose:
# pi-web rewrites its prerender-manifest.json at every launch to
# replace the preview-mode secrets baked into the published tarball.
# Without that rewrite the published values stay valid and could
# bypass pi-web's password gate. Everything else under /opt/pi-web
# stays read-only.
#
# The fallback profile home is NOT created here: it belongs to the
# runtime user and is created by the entrypoint at run time.
RUN (userdel --remove node 2>/dev/null || true) \
 && mkdir -p /root/.pi /work \
 && rm -rf /root/.npm /root/.local /var/cache/npm /var/cache/uv \
 && chmod -R a+rX /opt/pi-agent /opt/pi-web

LABEL org.opencontainers.image.title="genesis-pi" \
      org.opencontainers.image.description="The pi agent sandbox image: pi, the pi-web front door and the genesis-agent-tools toolchain." \
      org.opencontainers.image.source="${IMAGE_SOURCE}" \
      org.opencontainers.image.revision="${IMAGE_REVISION}" \
      org.opencontainers.image.version="${IMAGE_VERSION}" \
      org.opencontainers.image.licenses="MIT" \
      sh.brig.agent="genesis-pi" \
      sh.brig.agent.cli="genesis-pi" \
      sh.brig.variant="stock"

ENV HOME=/root \
    PI_TOOLCHAIN_ROOT=/opt/pi-agent \
    PI_WEB_ROOT=/opt/pi-web \
    PI_OFFLINE=1 \
    PI_SKIP_VERSION_CHECK=1 \
    PI_TELEMETRY=0 \
    PORT=${FRONTDOOR_PORT} \
    PI_WEB_HOSTNAME=0.0.0.0 \
    PI_WEB_NO_OPEN=1 \
    PI_WEB_SKIP_VERSION_CHECK=1 \
    PI_WEB_IDLE_TIMEOUT_MS=0 \
    PATH=/root/.local/bin:/opt/pi-agent/bin:/usr/local/bin:/usr/sbin:/usr/local/sbin:/usr/bin:/sbin:/bin

# An exec'd shell does not inherit the image's ENV PATH: brig sh starts
# a plain shell, and a login shell's PATH is rebuilt from /etc/profile
# and the profile.d scripts. Put the toolchain directories on PATH for
# both, so `genesis`, `gac`, `gmail` and the rest resolve from any
# shell opened inside the guest, not only from the front door.
RUN mkdir -p /etc/profile.d \
 && printf '%s\n' 'case ":${PATH}:" in *":/opt/pi-agent/bin:"*) ;; *) PATH="/root/.local/bin:/opt/pi-agent/bin:${PATH}" ;; esac' \
      'export PATH' > /etc/profile.d/pi-agent-path.sh \
 && printf '%s\n' 'case ":${PATH}:" in *":/opt/pi-agent/bin:"*) ;; *) PATH="/root/.local/bin:/opt/pi-agent/bin:${PATH}" ;; esac' \
      'export PATH' >> /etc/profile \
 && printf '%s\n' 'case ":${PATH}:" in *":/opt/pi-agent/bin:"*) ;; *) PATH="/root/.local/bin:/opt/pi-agent/bin:${PATH}" ;; esac' \
      'export PATH' >> /root/.bashrc

# brig mounts the project under /work/<basename> and exports
# BRIG_PROJECT. The image never hard-codes a workspace path.
WORKDIR /work
# No USER directive: the image runs as root. Hull on Linux takes only a
# numeric uid and gid (or root) for the image's user, and root is the
# only uid that passes its gateway admission and maps to the host user
# who owns the guest home on a rootless install.
USER 0
EXPOSE ${FRONTDOOR_PORT}

HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
  CMD ["node", "-e", "fetch('http://127.0.0.1:'+(process.env.PORT||30141)).then(r=>process.exit(r.status<500?0:1)).catch(()=>process.exit(1))"]

# The entrypoint serves the front door. brig passes "sleep infinity" as
# the container's command; the entrypoint ignores it and serves.
ENTRYPOINT ["/usr/local/bin/genesis-pi"]
CMD ["serve"]
