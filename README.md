# genesis-pi

The pi agent sandbox image: the container brig runs for one user, with
one long-running agent worker behind a web UI.

This repository holds the image build. It duplicates nothing from
`genesis-agent-tools`: the toolchain is consumed from a pinned checkout at
build time.

## What the image is

* **pi**, pinned, installed from npm (not mise: the bundled SEA binary
  breaks extensions whose transitive dependencies use `require("X/")`).
* **The front door**, pi-web, pinned and installed from this
  repository's own lockfile, served on port 30141.
* **The toolchain**, the pinned `genesis-agent-tools` checkout: the 12
  CLIs, the 5 extensions, the 18 skills, `optin`, `agent-workspace`,
  `pi-yolo` and `ntfy`, baked at build time and materialised into a
  writable profile at start-up.
* **node, python, git, curl**, and the utilities brig runs in a guest.

The image carries no credential, no model configuration and no Chromium.

It is a plain OCI image, not a bootable microVM image. brig supplies
the kernel, so the profile sets `genericBoot: true`.

It starts its own service. brig boots the container with `sleep
infinity` as the command, so the image's `CMD` never runs: the
entrypoint `/usr/local/bin/genesis-pi` serves the front door whatever
it is given.

## Pull and run

The image is private. Log in to GHCR first:

```bash
echo "$GHCR_TOKEN" | docker login ghcr.io -u "$GHCR_USER" --password-stdin
docker pull ghcr.io/genesis-scaffolding/genesis-pi:latest

# the front door on http://127.0.0.1:30141
docker run --rm -p 30141:30141 ghcr.io/genesis-scaffolding/genesis-pi:latest

# a workspace, the way brig mounts one
docker run --rm -p 30141:30141 \
  -v "$HOME/Documents:/work/Documents" \
  -e BRIG_PROJECT=/work/Documents \
  ghcr.io/genesis-scaffolding/genesis-pi:latest
```

Then open <http://127.0.0.1:30141>.

The tags are `latest` (the rolling main tip), `sha-<short>` (per
commit) and `vX.Y.Z` (per release). The image is signed with cosign:

```bash
cosign verify \
  --certificate-identity-regexp "^https://github.com/genesis-scaffolding/genesis-pi/.github/workflows/.*" \
  --certificate-oidc-issuer "https://token.actions.githubusercontent.com" \
  ghcr.io/genesis-scaffolding/genesis-pi:latest
```

## The entrypoint

`/usr/local/bin/genesis-pi` is the image's `ENTRYPOINT` and the brig
profile's `binary:`.

| Command | What it does |
|---|---|
| `genesis-pi` | serve the front door on `30141` |
| `genesis-pi serve` | the same |
| `genesis-pi exec CMD...` | run `CMD` after the same materialisation |
| `genesis-pi shell` | run `bash -l` |
| `genesis-pi --version` | print the image's version block |
| anything else | serve the front door, and log what was ignored |

The readiness signal is `GET /` on the port: a status below 500. The
image's own `HEALTHCHECK` does the same for a plain container runtime.

Before serving, the entrypoint prints what it found:

```
[genesis-pi] image: genesis-pi 0.1.0 (toolchain 0062d5861c3b0787913b71790f8ce8d02d82c202, pi 1.7.0, pi-web 0.20.0)
[genesis-pi] home: /home/pi (writable)
[genesis-pi] profile: /home/pi/.pi/agent (5 extensions, 18 skills, settings.json)
[genesis-pi] workspace: /work/Documents (BRIG_PROJECT)
[genesis-pi] models: none at /home/pi/.pi/agent/models.json (the agent has no model configured)
[genesis-pi] auth: no PI_WEB_PASSWORD (anyone who can reach the published port reaches the agent)
[genesis-pi] serving: http://0.0.0.0:30141
```

## Build locally

```bash
make build            # assemble the context and build genesis-pi:local
make smoke            # the local QA gates against the built image
make check-guest      # the brig guest requirements
```

`make build` needs the toolchain checkout next to this repository
(`../genesis-agent-tools` by default; override with `GENESIS_AGENT_TOOLS_DIR`).
It assembles the same build context the CI workflow assembles.

## The repository

```
Dockerfile                 the image
entrypoint.sh              the one command brig runs: home, materialise,
                           report, lock, serve
versions.env               every pin, in one file
network-manifest.json      the binaries that perform network I/O
pi-web/                    the front door's install context (pinned, locked)
scripts/assemble-context.sh  the build context assembly
scripts/scan-secrets.sh    the G5 gate: no secret in the image
scripts/check-guest-image.sh  the G8 gate: the brig guest requirements
scripts/smoke.sh           the local QA gates
docs/adr/                  the ADRs
docs/plans/                the plans
docs/image-layout.md       the prefixes, the environment, the start-up
docs/front-door.md         the front door, its environment, its seam
docs/operator-guide.md     the picture and how to use the image
docs/brig-profile.example.yaml  a profile that boots the image
```

## The gates

CI runs against docker alone:

| Gate | What it checks |
|---|---|
| G1 | the build succeeds and the image is pushed |
| G2 | the pins are honoured, and the front door bundles the pinned pi |
| G3 | the toolchain is complete |
| G4 | the front door comes up and answers |
| G5 | no secret in the image (before the push) |
| G6 | the image starts with no network |
| G7 | the image is signed |
| G8 | the brig guest requirements |
| G9 | the size budget |
| G10 | the unprovisioned start |
| G11 | the toolchain refresh: the managed files are refreshed when the image's toolchain pin moved, and the user's own files are not |

The brig boot itself is a local acceptance step on the box that runs
brig: brig is not installable in the CI runner. The list is in
`docs/operator-guide.md`.

## Pointers

* `docs/operator-guide.md`: the picture, the profile, the ports, how
  the configuration arrives, what persists, what to do when it does not
  start.
* `docs/image-layout.md`: the prefixes, the environment contract, the
  start-up algorithm, the materialisation table.
* `docs/front-door.md`: the front door and its seam.
* `docs/brig-profile.example.yaml`: a ready-to-import brig profile.
* `docs/adr/adr-002-brig-guest-image.md`: why the image looks like
  this.

## The image size

The budget is 2.5 GB uncompressed and 600 MB compressed: brig pages
the image into the guest at boot, where every megabyte is paid for.

The largest items: the front door's `node_modules` (563 MB), pi
(171 MB), the toolchain's uv venvs (165 MB), the staged profile
(75 MB), the front door's build output (37 MB).

Chromium is out of the default image. It cost about 1.8 GB (919 MB of
playwright browsers plus the system packages `--with-deps` pulls in)
and the toolchain does not use it. `INSTALL_CHROMIUM=1` builds it as an
opt-in extra.
