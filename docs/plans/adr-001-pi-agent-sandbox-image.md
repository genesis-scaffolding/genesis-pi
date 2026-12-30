# Plan for adr-001

The per-user agent sandbox image: the `genesis-pi` repository, the
image it builds, and the contract the image consumes.

## Steps

1. Create the repository `genesis-pi` at `~/Documents/genesis-pi`, on
   branch `main`, with the fleet's skeleton: `AGENTS.md`, `README.md`,
   `Makefile`, `pyproject.toml`, `uv.lock`, `.python-version`,
   `.dockerignore`, `docs/`, `src/`, `tests/`.
2. Add `versions.env` as the single pin file: the node base image, pi,
   pi-web, uv, the python version, the playwright version and the
   `genesis-agent-tools` commit.
3. Add `src/genesis_pi/` (the `pi-provision` contract consumer):
   `contract.py` (manifest schema and address rules), `provision.py`
   (materialisation and the report), `cli.py` (`validate` and `apply`),
   `__main__.py`.
4. Add the tests for the contract consumer: the manifest schema, the
   loopback rejection, the idempotence and the no-secret-written
   guarantee.
5. Add `pi-web/package.json` and the committed `pi-web/package-lock.json`
   (pi-web ships no lockfile, so the image keeps its own).
6. Add `Dockerfile`: the base image, the guest utilities, uv and the
   uv-managed python, pi from npm, the front door from our lockfile, the
   toolchain from the pinned checkout, the contract consumer, the
   entrypoint, the non-root user and the health probe.
7. Add `entrypoint.sh`: resolve the profile home, materialise the
   toolchain, apply the contract, exec the front door (or any other
   command).
8. Add `network-manifest.json`: the binaries that perform network I/O,
   with absolute paths, and the front door's listening port.
9. Add `scripts/assemble-context.sh` and the `Makefile` targets
   (`build-context`, `build`, `smoke`), so the local build and the CI
   build assemble the same context.
10. Add `scripts/smoke.sh`: the local QA gates (C3, C5, C6, C8, C9,
    C10).
11. Add `.github/workflows/docker-image.yml`: the pinned toolchain
    checkout, the context assembly, the per-arch build, the GHCR push,
    the cosign signing, the manifest job and the smoke job.
12. Add `.github/workflows/check-pinned-versions.yml`: the weekly
    upstream comparison, the pi-web/pi coherence check and the issue.
13. Add the docs: `docs/image-layout.md`, `docs/provisioning-contract.md`,
    `docs/front-door.md`.
14. Add `docs/adr/adr-001-pi-agent-sandbox-image.md` (the ADR text) and
    this plan.
15. Build the image locally and run the local QA gates against it.

## Outcome

Steps 1 to 14 are in the repository. Step 15 is run on the build
machine: the image builds, and the local gates (C3, C5, C6, C8, C9, C10)
run against the built image. The gates that need the registry (C1, C2,
C7) and the acceptance steps that need the launcher and the cluster
(L1 to L9) are not part of this repository's run.
