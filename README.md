# genesis-pi

The pi agent sandbox image: a container that carries pi, the pi-web
front door and the whole `my-agent-skills` toolchain, for one user,
running one long-running agent worker behind a web UI.

This repository holds the image build and the contract consumer. It
duplicates nothing from `my-agent-skills`: the toolchain is consumed
from a pinned checkout at build time.

## What the image is

* **pi**, pinned, installed from npm (not mise: the bundled SEA binary
  breaks extensions whose transitive dependencies use `require("X/")`).
* **The front door**, pi-web, pinned and installed from this
  repository's own lockfile, started as the sandbox's canonical
  process: one long-running foreground server on port 30141.
* **The toolchain**, the pinned `my-agent-skills` checkout: the 12
  CLIs, the 5 extensions, the skills, `optin`, `agent-workspace` and
  `ntfy`, installed at build time and materialised into a writable
  profile at start-up.
* **The contract consumer**, `pi-provision`, which validates what the
  genesis agent launcher provisioned before the front door serves
  anything.

The image carries no credential and no egress logic: the outer layer
owns egress, the launcher owns the credentials.

## Pull and run

```bash
docker pull ghcr.io/genesis-scaffolding/genesis-pi:latest

# development mode: no provisioning contract, the front door starts
# with the image's defaults
docker run --rm -p 30141:30141 ghcr.io/genesis-scaffolding/genesis-pi:latest

# with a contract from the launcher
docker run --rm -p 30141:30141 \
  -v "$HOME/.pi/launcher:/home/pi/.pi/launcher:ro" \
  -v "$HOME/Documents:/workspace" \
  ghcr.io/genesis-scaffolding/genesis-pi:latest
```

Then open <http://127.0.0.1:30141>.

## Build locally

```bash
make install          # uv sync
make test             # the contract consumer's unit tests
make build            # assemble the context and build genesis-pi:local
make smoke            # the local QA gates against the built image
```

`make build` needs the toolchain checkout next to this repository
(`../my-agent-skills` by default; override with `MY_AGENT_SKILLS_DIR`).
It assembles the same build context the CI workflow assembles.

## The repository

```
Dockerfile                 the image
entrypoint.sh              profile, materialisation, contract, start
versions.env               every pin, in one file
network-manifest.json      the binaries that perform network I/O
pi-web/                    the front door's install context (pinned, locked)
profile/models.json        the baked pi provider configuration (the cluster
                           model gateway with a placeholder key, and no
                           model catalogue: the launcher ships that)
pi-provision/              (src/genesis_pi) the contract consumer
scripts/assemble-context.sh  the build context assembly
scripts/scan-secrets.sh    the C5 gate: no secret in the image
scripts/smoke.sh           the local QA gates
docs/adr/                  the ADRs
docs/plans/                the plans
docs/image-layout.md       the prefixes, the environment, C1 to C12
docs/provisioning-contract.md  the contract the launcher satisfies
docs/front-door.md         the front door, its environment, its seam
```

## The provisioning contract

The future genesis agent launcher authenticates the user, resolves the
cluster-wide endpoints, prepares the configuration and delivers it into
the sandbox. The image consumes it:

```
~/.pi/launcher/
├── manifest.json      required   the endpoint map and the front door's shape
├── frontdoor.env      optional   KEY=VALUE for the front door
├── models.json        optional   pi provider config
├── settings.json      optional   pi settings overlay
└── cli/               optional   the credential files the CLIs read
```

A present but invalid contract is a hard failure: the front door does
not start. An absent contract is development mode, unless
`PI_PROVISION_REQUIRED=1`.

See `docs/provisioning-contract.md`.

## CI

* `docker-image.yml`: the pinned toolchain checkout, the context
  assembly, the per-arch build, the GHCR push, the cosign signing and
  the smoke job.
* `check-pinned-versions.yml`: the weekly upstream comparison, the
  pi-web/pi coherence check, and the issue it opens when the pins
  drift. It never bumps a pin.

## Status

The image builds and the local gates pass. The gates that need the
registry (the build, the pins, the signature) run in CI. The
acceptance steps that need the launcher and the cluster (a real chat
through the gateway, the CLIs authenticating, several agents in one
sandbox) are the launcher's business, not this repository's.

## The image size

Measured on the build machine (amd64, `docker image inspect`):

| Image | Uncompressed | Compressed |
|---|---|---|
| `genesis-pi:local` (chromium) | 3.94 GB | 932 MB |
| `genesis-pi:no-chromium` | 2.12 GB | 469 MB |

Chromium costs about **1.8 GB**: 919 MB of playwright browsers plus the
system packages `--with-deps` pulls in. That is more than the ~400 MB
the plan estimated. `INSTALL_CHROMIUM=1` is a size decision, not a
default the plan made: build with `--build-arg INSTALL_CHROMIUM=0` (or
`make build INSTALL_CHROMIUM=0`) when the sandbox does not need it.

The rest of the image: the front door's `node_modules` 563 MB, pi
171 MB, the toolchain's uv venv 165 MB, the staged profile 75 MB, the
front door's build output 37 MB.
