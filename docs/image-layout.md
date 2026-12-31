# The image layout

What the image carries, where it puts it, and what it owes the outer
layer that boots it.

The image is a distribution unit for a running agent: the pinned pi, the
pinned front door, the pinned `genesis-agent-tools` toolchain, the minimal
toolchains, and a start-up that resolves the home, materialises the
toolchain into it, reports what it found, and serves the front door.

It carries no credential, no model configuration and no opinion about
who provisions the sandbox.

## The prefixes

```
/opt/pi-agent/                     the toolchain prefix (read-only at runtime)
├── bin/                           the CLI shims: 12 uv shims, optin,
│                                  agent-workspace, pi-yolo, ntfy
├── home/                          the staged HOME install.sh wrote at build time
│   ├── .pi/agent/                 extensions/ (with node_modules), lib/,
│   │                              settings.json (the opt-in exclusions),
│   │                              PERSONA.md, PROFILE.md, WORKSPACE.md,
│   │                              optin-catalog.json, external-clis.yaml
│   └── .agents/skills/            the skills
├── genesis-agent-tools/               the pinned toolchain checkout (the source
│                                  the build installed from, about 4 MB)
├── uv/python/                     the uv-managed CPython
├── uv/tools/                      the my-extensions tool venv
├── ms-playwright/                 chromium (optional, INSTALL_CHROMIUM=1)
├── entrypoint.sh                  home, materialisation, report, lock, serve
├── network-manifest.json          the network-capable binaries
├── IMAGE_VERSION                  the image's version
├── PI_VERSION                     the pinned pi version
├── PORT                           the front door's port (FRONTDOOR_PORT)
├── GENESIS_AGENT_TOOLS_REF            the pinned toolchain commit

/opt/pi-web/                        the front door prefix (read-only at runtime)
├── bin/pi-web.js                  the start command
├── node_modules/                  the front door's dependencies
├── .next/, public/                the front door's build output
└── VERSION                        the pinned pi-web version

/usr/local/bin/genesis-pi          the entrypoint (the image's ENTRYPOINT)
/usr/local/bin/pi                  pi from npm (not mise: the SEA/jiti trap)
/usr/local/bin/pi-web              the front door's shim
/usr/local/bin/python3             the uv-managed CPython, wrapped
/work                              WORKDIR; brig mounts the project under it
```

`/opt/pi-agent/home` is the tree `install.sh` wrote at build time. It
is the source the entrypoint copies from, and it stays in the image so
the copy has a stable, read-only origin.

`/opt/pi-web/.next` is writable by the runtime user on purpose:
pi-web rewrites its `prerender-manifest.json` at every launch, to
replace the preview-mode secrets baked into the published tarball.
Without that rewrite the published values stay valid and could bypass
pi-web's password gate. Everything else under `/opt/pi-web` stays
read-only. No privilege boundary is crossed: the agent runs as the
same uid.

## The environment contract

Set by the image, overridable by the operator's profile.

```
HOME=/root                        relocated by the entrypoint if unwritable
PI_TOOLCHAIN_ROOT=/opt/pi-agent
PI_WEB_ROOT=/opt/pi-web
PATH=/root/.local/bin:/opt/pi-agent/bin:/usr/local/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin
UV_TOOL_DIR=/opt/pi-agent/uv/tools
UV_TOOL_BIN_DIR=/opt/pi-agent/bin
UV_PYTHON_INSTALL_DIR=/opt/pi-agent/uv/python
PLAYWRIGHT_BROWSERS_PATH=/opt/pi-agent/ms-playwright
PI_OFFLINE=1
PI_SKIP_VERSION_CHECK=1
PI_TELEMETRY=0
PORT=30141                          the FRONTDOOR_PORT pin, as a build argument
PI_WEB_HOSTNAME=0.0.0.0
PI_WEB_NO_OPEN=1
PI_WEB_SKIP_VERSION_CHECK=1
PI_WEB_IDLE_TIMEOUT_MS=0           a sandbox never idles itself out
```

`FRONTDOOR_PORT` in `versions.env` is the one source for the port: the
build argument sets `ENV PORT`, `EXPOSE` and `/opt/pi-agent/PORT`,
which is the entrypoint's fallback.

`/root/.local/bin` is on the image's `PATH` because the user's own
CLIs live there, and every process in the guest has to find them: the
front door's tree and the execs brig runs. The entrypoint prepends the
resolved home's `.local/bin` again at run time, for the case where
the profile relocates the home.

The image `PATH` does not reach a shell opened with `brig sh`: that
shell starts with a plain `PATH` and rebuilds it from `/etc/profile`
and the `profile.d` scripts. The image therefore writes
`/etc/profile.d/pi-agent-path.sh` and appends the same guard to
`/etc/profile` and `/root/.bashrc`, prepending `/root/.local/bin` and
`/opt/pi-agent/bin` when they are absent. `genesis`, `gac`, `gmail`
and the rest resolve from any shell in the guest, not only from the
front door.

The entrypoint computes three more, once, from the resolved home, and
exports them:

```
PI_CODING_AGENT_DIR=$HOME/.pi/agent
XDG_CONFIG_HOME=$HOME/.config
PATH=$HOME/.local/bin:...           the user's own CLIs come first
```

Nothing else in the image reads a home.

## The start-up

The entrypoint (`/usr/local/bin/genesis-pi`, the same script as
`/opt/pi-agent/entrypoint.sh`) does, in order:

1. **Resolve the home.** `HOME` stays if it is a writable directory;
   otherwise the profile is relocated to
   `${PI_PROFILE_HOME:-/tmp/genesis-pi-home-<uid>}`, which the
   entrypoint creates at run time, as the runtime user. Nothing is
   baked there: a baked fallback belongs to root and breaks every uid
   but zero.
2. **Materialise the toolchain** into `$HOME/.pi/agent` and
   `$HOME/.agents/skills` (see below).
3. **Print the start-up report**: the image's version, the home, the
   profile's contents, the workspace, the model configuration, the
   front door's password and the port. Every line is a fact about the
   machine. A line that reports something missing says so in words.
4. **Take the single-instance lock** (`$HOME/.pi/genesis-pi.lock`). The
   entrypoint is both the image's `ENTRYPOINT` and the profile's
   `binary:`, so under an attached run both can happen. The second
   instance logs it and exits 0.
5. **Serve the front door**: `exec node /opt/pi-web/bin/pi-web.js`.
   `exec` makes the front door pid 1, so SIGTERM from the outer layer
   reaches it directly.

The subcommands `exec` and `shell` run after the same materialisation,
so a debugging session gets the same profile.

### The materialisation

brig mounts a host directory over the guest home at boot. Anything the
image bakes there is invisible while the sandbox is up, so the
toolchain cannot live in the home: it is baked at
`/opt/pi-agent/home` and copied into the home at start-up.

| From | To | Rule |
|---|---|---|
| `/opt/pi-agent/home/.pi/agent/extensions/<name>` | `$HOME/.pi/agent/extensions/<name>` | per extension, copied when the target is absent |
| `/opt/pi-agent/home/.pi/agent/lib` | `$HOME/.pi/agent/lib` | copied when absent |
| `/opt/pi-agent/home/.pi/agent/settings.json` | `$HOME/.pi/agent/settings.json` | copied when absent |
| `/opt/pi-agent/home/.pi/agent/{PERSONA,PROFILE,WORKSPACE}.md` | `$HOME/.pi/agent/...` | copied when absent |
| `/opt/pi-agent/home/.pi/agent/{optin-catalog.json,external-clis.yaml}` | `$HOME/.pi/agent/...` | copied when absent |
| `/opt/pi-agent/home/.agents/skills/<name>` | `$HOME/.agents/skills/<name>` | per skill, copied when absent |

Two rules on top of "copied when absent":

* **A version stamp.** The entrypoint writes
  `$HOME/.pi/agent/.genesis-pi-toolchain-ref` with the image's
  toolchain pin. When the stamp exists and names a different pin, the
  managed files above are refreshed (overwritten) and the stamp is
  updated. The image's toolchain therefore reaches a sandbox whose
  home survived an image upgrade.
* **Never the user's files.** The copy is per managed item. A file or
  a directory the user created under `$HOME/.pi/agent` or
  `$HOME/.agents/skills` is never deleted and never overwritten, except
  where the user's own name collides with a baked one (then the baked
  one wins on a refresh, and the log line says so).

No model configuration is materialised. `models.json` belongs to
whoever provisions the sandbox; the image never writes one and never
refuses to start without it.

## The brig guest requirements

brig boots the container with `sleep infinity` as the command, so the
image's `CMD` never runs. The service has to be started by the
`ENTRYPOINT`, and the entrypoint has to ignore the argument brig
passes. The image owes brig:

| Obligation | How it is met |
|---|---|
| A single, documented command that starts the service | `/usr/local/bin/genesis-pi`, on the `PATH`, the image's `ENTRYPOINT`, and the profile's `binary:` |
| The service starts without an exec from brig | the entrypoint serves the front door whatever the arguments are |
| A documented listening port | `30141` (`FRONTDOOR_PORT`): `EXPOSE 30141`, `PORT=30141`, `PI_WEB_HOSTNAME=0.0.0.0` |
| A documented readiness signal | the front door answers `GET /` with a status below 500 |
| The guest account | `root`, uid 0, home `/root`. The image has no `USER` directive: hull on Linux skips its gateway admission only for uid 0, and a rootless install maps guest uid 0 to the invoking host user |
| A writable home | the guest home is a host directory owned by the invoking host user (guest uid 0 maps to them on a rootless install); the entrypoint relocates and says so when it is not writable |
| The brig guest binaries | `bash`, `sh`, `cat`, `true`, `sleep`, `stat`, `mount`, `mkdir`, `dirname`, `chown`, `chmod`, `rm`, plus `git`, `curl`, `jq`, `rg` |
| The install trees readable by the runtime user | `chmod -R a+rX` over `/opt/pi-agent` and `/opt/pi-web` in the build; the G8 gate asserts it |
| Labels | `sh.brig.agent=genesis-pi`, `sh.brig.agent.cli=genesis-pi`, `sh.brig.variant=stock`, plus the OCI labels |
| No credential in the image | the G5 secret scan gate, before the push |
| A writable `/work` | created in the build; brig mounts the project under it |
| A stable, pinnable image reference | GHCR, cosign keyless signature, `latest`, `sha-<short>`, `vX.Y.Z` tags, digest pinning |

`scripts/check-guest-image.sh` is the static half of brig's own
`script/check-guest-image.sh`. It runs against a local image with
docker alone, so it is a CI gate as well as a local step.

## The build context

The image is built from an assembled context, the same way locally
(`make build`) and in CI:

```
<context>/Dockerfile
<context>/entrypoint.sh
<context>/versions.env
<context>/network-manifest.json
<context>/pi-web/               package.json + package-lock.json
<context>/genesis-agent-tools/      the pinned checkout of the toolchain repo
```

`scripts/assemble-context.sh` builds it. The toolchain checkout is
copied without `.git`, `.venv` and `node_modules`.

## The pins

`versions.env` is the single source of truth. CI reads it and mirrors
the values into the Dockerfile's build arguments. The weekly
`check-pinned-versions` workflow compares the pins with npm, GitHub and
the toolchain repository and opens an issue when they drift. It never
bumps a pin: a pin moves by a reviewed pull request.
