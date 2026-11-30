# The image layout

What the image carries, where it puts it, and what the outer layer has
to be able to do with it.

The image is a distribution unit for a running agent: the pinned pi, the
pinned front door, the pinned `my-agent-skills` toolchain, the minimal
toolchains, a baked provider configuration pointing at the cluster model
gateway, and a start-up that materialises the toolchain into a writable
profile, validates the launcher's provisioned config, and starts the
front door as the long-running process.

It carries no credential, no egress logic, and no opinion about which
outer layer hosts it.

## The prefixes

```
/opt/pi-agent/                     the toolchain prefix (read-only at runtime)
├── bin/                           the CLI shims: 12 uv shims, optin,
│                                  agent-workspace, pi-yolo, ntfy, pi-provision
├── home/                          the staged HOME install.sh wrote at build time
│   ├── .pi/agent/                 extensions/ (with node_modules), lib/,
│   │                              settings.json (the opt-in exclusions),
│   │                              models.json (the baked gateway provider),
│   │                              PERSONA.md, PROFILE.md, WORKSPACE.md,
│   │                              optin-catalog.json, external-clis.yaml
│   └── .agents/skills/            the skills
├── uv/python/                     the uv-managed CPython
├── uv/tools/                      the my-extensions tool venv
├── ms-playwright/                 chromium (optional, INSTALL_CHROMIUM=1)
├── pi-provision/                  the contract consumer
├── entrypoint.sh                  materialisation, validation, start
├── network-manifest.json          the network-capable binaries
└── MY_AGENT_SKILLS_REF            the pinned toolchain commit

/opt/pi-web/                        the front door prefix (read-only at runtime)
├── bin/pi-web.js                  the start command
├── node_modules/                  the front door's dependencies
├── .next/, public/                the front door's build output
└── VERSION                        the pinned pi-web version

/usr/local/bin/pi                  pi from npm (not mise: the SEA/jiti trap)
/usr/local/bin/python3             the uv-managed CPython, wrapped
/workspace                          WORKDIR; the contract may name another path
```

`/opt/pi-agent/home` is the tree `install.sh` wrote at build time. It
is the source the entrypoint copies from, and it stays in the image so
the copy has a stable, read-only origin.

## The environment contract

Set by the image, overridable by the contract.

```
HOME=/home/pi                      relocated by the entrypoint if unwritable
PI_TOOLCHAIN_ROOT=/opt/pi-agent
PI_WEB_ROOT=/opt/pi-web
PATH=/opt/pi-agent/bin:/usr/local/bin:/usr/bin:/bin
UV_TOOL_DIR=/opt/pi-agent/uv/tools
UV_TOOL_BIN_DIR=/opt/pi-agent/bin
UV_PYTHON_INSTALL_DIR=/opt/pi-agent/uv/python
XDG_CONFIG_HOME=$HOME/.config
PLAYWRIGHT_BROWSERS_PATH=/opt/pi-agent/ms-playwright
PI_CODING_AGENT_DIR=$HOME/.pi/agent
PI_OFFLINE=1
PI_SKIP_VERSION_CHECK=1
PI_TELEMETRY=0
PORT=30141
PI_WEB_HOSTNAME=0.0.0.0
PI_WEB_NO_OPEN=1
PI_WEB_SKIP_VERSION_CHECK=1
PI_WEB_IDLE_TIMEOUT_MS=0           a sandbox never idles itself out
```

`PI_CODING_AGENT_DIR` is not baked as a literal: the entrypoint computes
it from the (possibly relocated) `HOME`.

## The baked provider configuration

`/opt/pi-agent/home/.pi/agent/models.json` is the image's baked pi
provider configuration: the cluster model gateway, with a placeholder
key. **It carries no model catalogue.** The cluster's model IDs are not
known to this repository, so the launcher must ship a `models.json`
through the contract; until it does, the sandbox has no model to talk
to and every chat fails at the gateway. Dev mode (no contract) is
therefore unprovisioned: the front door comes up, the profile is
materialised, but there is no usable model.

## The start-up

The entrypoint (`/opt/pi-agent/entrypoint.sh`) does, in order:

1. **Resolve the profile home.** `HOME` stays if it is writable;
   otherwise the profile is relocated to `${PI_PROFILE_HOME:-/tmp/pi-home}`
   and `HOME` is re-exported.
2. **Materialise the toolchain** into `$HOME/.pi/agent/`: the
   extensions, the shared libraries, the settings file, the persona
   files, the opt-in catalogue, the external-CLI catalogue and the
   skills, each one only when it is absent. Copying rather than
   symlinking keeps the profile self-contained and lets a sandbox
   override a file without touching the shared prefix.
3. **Apply the contract**: `pi-provision apply --contract-root
   ~/.pi/launcher --workspace <workspace>`. It validates the manifest,
   places the launcher's non-secret configuration, validates the
   credential files in the workspace's `.pi/` and prints a report of
   paths and field names, never values. It exits non-zero on a
   contract violation, which stops the start.
4. **Start the front door**: `exec node /opt/pi-web/bin/pi-web.js`.
   `exec` makes the front door PID 1, so SIGTERM from the outer layer
   reaches it directly.

Any other command (`pi`, `bash`, `pi-provision`) runs after the same
materialisation and validation, so a debugging session gets the same
profile as the front door.

## The outer-layer compatibility contract

The image is compatible with an outer layer **iff** that layer can
satisfy these invariants.

| # | Invariant | brig | OpenShell |
|---|---|---|---|
| C1 | The toolchain lives under one read-only prefix (`/opt/pi-agent`), the front door under another (`/opt/pi-web`), and the profile knows where they are (`PI_TOOLCHAIN_ROOT`, `PI_WEB_ROOT`). | The guest filesystem policy must allow reading both prefixes. | The Landlock policy needs `read_only: [/opt/pi-agent, /opt/pi-web]`. |
| C2 | A **writable profile root** exists, is exported as `$HOME/.pi` (pi's agent dir = `$HOME/.pi/agent`), and **persists for the sandbox's life** (the agent's sessions live there). | brig mounts a **guest home** at the profile's `guestHome` path, and it persists across `stop`/`start` -> set `HOME` to it. | The policy must grant write access; `/tmp` works under the default policy, but the Docker driver's durable storage is the **container's writable layer**, so a container-level profile persists for the container's life. |
| C3 | The image runs as a **non-root** user by default, with a writable home. | brig's example profile uses `guestHome: /root`; the image also provides `/root` so such a profile works. | "The workload also refuses root images unless the policy sets a non-root `run_as_user`". |
| C4 | The workspace is whatever path the contract names (`manifest.workspace`); the image must not hard-code it. | The project is mounted at `/work/<basename>`. | The workspace root is the image's `WORKDIR` or an upload target; the contract states the path. |
| C5 | The guest carries the utilities both layers name: `sh`, `bash`, `cat`, `true`, `sleep`, `stat`, `mount`, `mkdir`, `dirname`, `chown`, `chmod`, `rm`, plus `git` (pi-web's project tools) and `curl` (the readiness probe). | brig's requirement list. | The sandbox runtime starts `/bin/bash -l` when no command is given. |
| C6 | The image declares the **binaries that perform network I/O** with absolute paths, and the **front door's listening port**. | brig/openshell rules bind to the executable path and its ancestors. | Same; the provider profile names `/usr/local/bin/node` for pi, ours are python and node. |
| C7 | Credentials are **files**, delivered by the launcher into the sandbox at hand-over, and the image only validates them. | brig delivers file bindings into a tmpfs -> drop them in. | OpenShell's provider-file channel is non-secret by design -> secrets need a host-side provisioning step, an upload, or a mount. **Caveat, stated.** |
| C8 | The image is **signed** (cosign keyless) and published under a pinned digest. | brig verifies images and boot assets with cosign before boot. | OpenShell pulls by reference (`--from`), with `image_pull_policy`. |
| C9 | The image starts with **no network activity of its own** (no runtime downloads, no catalogue refresh, no front-door update check). | brig's egress policy is deny-by-default. | The workload has `network=none`; start-up calls would be mediated and denied. -> `PI_OFFLINE=1`, `PI_WEB_SKIP_VERSION_CHECK=1`, a baked provider catalogue. |
| C10 | The image's default command starts **one long-running foreground process** (the front door) on a documented port, and the image is what an outer layer boots as the sandbox's canonical process. | brig boots the image and runs the profile's command; a foreground server fits the persistent guest. | The canonical process must stay alive for the sandbox to be `Ready`; `exec` is refused once it is gone. |
| C11 | The front door does not accept traffic until the provisioning contract validates. A present-but-invalid contract is a hard failure; an absent contract is dev mode unless `PI_PROVISION_REQUIRED=1`. | The launcher delivers the contract before or at start. | The launcher delivers the contract by its own secret route (C7 caveat), then the image validates. |
| C12 | The front door is a **seam**: one start command, one port, one readiness probe, one env block. | n/a | n/a |

### Two notes on C1 and C12

* pi-web rewrites its `.next/prerender-manifest.json` at every launch,
  to replace the preview-mode secrets baked into the published tarball.
  The image therefore leaves `/opt/pi-web/.next` writable by the
  runtime user; everything else under the prefix stays read-only.
  Under a filesystem policy that makes the whole prefix read-only, that
  rewrite cannot happen and pi-web logs a warning: the published
  preview values stay valid and could bypass pi-web's password gate.
* The front door's default session directory is `~/pi-cwd/<date>`. The
  entrypoint links `~/pi-cwd` to the contract's workspace, so a new
  session lands in the user's directory. Set `PI_LINK_DEFAULT_CWD=0` to
  turn the link off.

## The build context

The image is built from an assembled context, the same way locally
(`make build`) and in CI:

```
<context>/Dockerfile
<context>/entrypoint.sh
<context>/versions.env
<context>/network-manifest.json
<context>/pi-provision/         the contract consumer (src/genesis_pi)
<context>/pi-web/               package.json + package-lock.json
<context>/profile/              the baked pi provider configuration
<context>/my-agent-skills/      the pinned checkout of the toolchain repo
```

`scripts/assemble-context.sh` builds it. The toolchain checkout is
copied without `.git`, `.venv` and `node_modules`.

## The pins

`versions.env` is the single source of truth. CI reads it and mirrors
the values into the Dockerfile's build arguments. The weekly
`check-pinned-versions` workflow compares the pins with npm, GitHub and
the toolchain repository and opens an issue when they drift. It never
bumps a pin: a pin moves by a reviewed pull request.
