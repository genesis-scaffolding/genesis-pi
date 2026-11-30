# syntax=docker/dockerfile:1
#
# The genesis-pi sandbox image: pi, the pi-web front door and the whole
# my-agent-skills toolchain, in one container, for one user.
#
# Build context layout (assembled by scripts/assemble-context.sh, the
# same way the CI workflow and `make build` do it):
#
#   <context>/Dockerfile
#   <context>/entrypoint.sh
#   <context>/versions.env
#   <context>/pi-provision/         the contract consumer (src/genesis_pi)
#   <context>/pi-web/               package.json + package-lock.json
#   <context>/my-agent-skills/      the pinned checkout of the toolchain repo
#
# Every version comes from versions.env; CI mirrors the values into the
# build arguments below.
ARG NODE_IMAGE=node:24-bookworm-slim
ARG PI_VERSION=1.5.2
ARG PI_WEB_VERSION=0.17.0
ARG UV_VERSION=0.13.8
ARG PYTHON_VERSION=3.12
ARG PLAYWRIGHT_VERSION=1.55.0
ARG INSTALL_CHROMIUM=1
ARG MY_AGENT_SKILLS_REF=unknown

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
ARG MY_AGENT_SKILLS_REF

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ENV DEBIAN_FRONTEND=noninteractive

# The utilities the outer layers name as guest requirements (sh, bash,
# cat, true, sleep, stat, mount, mkdir, dirname, chown, chmod, rm), plus
# git for pi-web's project tools, curl for the readiness probe and the
# ntfy installer, jq for the report, ripgrep and friends for the agent.
RUN apt-get update && apt-get install -y --no-install-recommends \
      bash ca-certificates coreutils curl file git jq less procps ripgrep \
      socat tar tmux unzip xz-utils zip \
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
    HOME=/home/pi \
    PI_TOOLCHAIN_ROOT=/opt/pi-agent \
    PI_WEB_ROOT=/opt/pi-web \
    PI_OFFLINE=1 \
    PI_SKIP_VERSION_CHECK=1 \
    PI_TELEMETRY=0 \
    PORT=30141 \
    PI_WEB_HOSTNAME=0.0.0.0 \
    PI_WEB_NO_OPEN=1 \
    PI_WEB_SKIP_VERSION_CHECK=1 \
    PI_WEB_IDLE_TIMEOUT_MS=0 \
    PATH=/opt/pi-agent/bin:/usr/local/bin:/usr/sbin:/usr/local/sbin:/usr/bin:/sbin:/bin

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
COPY my-agent-skills/ /opt/pi-agent/my-agent-skills/
RUN cd /opt/pi-agent/my-agent-skills \
 && uv build --wheel --out-dir /opt/pi-agent/dist \
 && PATH="/opt/pi-agent/home/.local/bin:$PATH" \
    HOME=/opt/pi-agent/home bash /opt/pi-agent/my-agent-skills/install.sh --update all \
 && (uv tool uninstall my-extensions || true) \
 && uv tool install --force /opt/pi-agent/dist/my_extensions-*.whl \
 && mkdir -p /opt/pi-agent/bin \
 && cp -a /opt/pi-agent/home/.local/bin/. /opt/pi-agent/bin/ \
 && rm -rf /opt/pi-agent/dist /opt/pi-agent/my-agent-skills/tests \
 && printf '%s\n' "${MY_AGENT_SKILLS_REF}" > /opt/pi-agent/MY_AGENT_SKILLS_REF \
 && ls /opt/pi-agent/home/.pi/agent \
 && ls /opt/pi-agent/bin

# The contract consumer and the entrypoint.
COPY pi-provision/ /opt/pi-agent/pi-provision/
COPY entrypoint.sh /opt/pi-agent/entrypoint.sh
COPY network-manifest.json /opt/pi-agent/network-manifest.json

# The baked provider configuration: the cluster model gateway, with a
# placeholder key. The launcher's contract may replace it.
COPY profile/models.json /opt/pi-agent/home/.pi/agent/models.json

RUN printf '#!/bin/sh\nPYTHONPATH="/opt/pi-agent/pi-provision${PYTHONPATH:+:$PYTHONPATH}" exec /usr/local/bin/python3 -m genesis_pi "$@"\n' \
        > /opt/pi-agent/bin/pi-provision \
 && printf '#!/bin/sh\nexec node /opt/pi-web/bin/pi-web.js "$@"\n' \
        > /usr/local/bin/pi-web \
 && chmod +x /opt/pi-agent/bin/pi-provision /usr/local/bin/pi-web \
 && chmod +x /opt/pi-agent/entrypoint.sh \
 && /opt/pi-agent/bin/pi-provision --version \
 && /usr/local/bin/pi-web --version

# Chromium, the optional extra. Off with --build-arg INSTALL_CHROMIUM=0.
ENV PLAYWRIGHT_BROWSERS_PATH=/opt/pi-agent/ms-playwright
RUN if [ "${INSTALL_CHROMIUM}" = "1" ]; then \
      npx --yes "playwright@${PLAYWRIGHT_VERSION}" install --with-deps chromium ; \
    fi

# The runtime user and the writable roots. The base image ships a
# "node" user on uid 1000; the sandbox's user takes that uid.
#
# /opt/pi-web/.next is writable by the runtime user on purpose: pi-web
# rewrites its prerender-manifest.json at every launch to replace the
# preview-mode secrets baked into the published tarball. Without that
# rewrite the published values stay valid and could bypass pi-web's
# password gate. Everything else under /opt/pi-web stays read-only.
RUN (userdel --remove node 2>/dev/null || true) \
 && useradd --create-home --uid 1000 --home-dir /home/pi --shell /bin/bash pi \
 && mkdir -p /home/pi/.pi /workspace /tmp/pi-home \
 && chown -R pi:pi /home/pi /workspace \
 && chown -R pi:pi /opt/pi-web/.next \
 && rm -rf /home/pi/.npm /home/pi/.local /var/cache/npm /var/cache/uv \
 && chmod 755 /opt/pi-agent /opt/pi-web

ENV HOME=/home/pi \
    PI_TOOLCHAIN_ROOT=/opt/pi-agent \
    PI_WEB_ROOT=/opt/pi-web \
    PI_OFFLINE=1 \
    PI_SKIP_VERSION_CHECK=1 \
    PI_TELEMETRY=0 \
    PORT=30141 \
    PI_WEB_HOSTNAME=0.0.0.0 \
    PI_WEB_NO_OPEN=1 \
    PI_WEB_SKIP_VERSION_CHECK=1 \
    PI_WEB_IDLE_TIMEOUT_MS=0 \
    PATH=/opt/pi-agent/bin:/usr/local/bin:/usr/sbin:/usr/local/sbin:/usr/bin:/sbin:/bin

WORKDIR /workspace
USER pi
EXPOSE 30141

HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
  CMD ["node", "-e", "fetch('http://127.0.0.1:'+(process.env.PORT||30141)).then(r=>process.exit(r.status<500?0:1)).catch(()=>process.exit(1))"]

ENTRYPOINT ["/opt/pi-agent/entrypoint.sh"]
CMD ["front-door"]
