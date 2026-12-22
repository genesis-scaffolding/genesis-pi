# Plan for adr-002

The brig guest image: the python toolchain out, the entrypoint in, the
image shaped for brig. The steps are file-level.

## Steps

1. Delete the python provisioning toolchain: `src/genesis_pi/`,
   `tests/`, `pyproject.toml`, `uv.lock`, `.python-version` and
   `docs/provisioning-contract.md`.
2. Delete the baked model configuration: `profile/models.json` and the
   `profile/` directory. The image ships no model configuration.
3. Write `docs/adr/adr-002-brig-guest-image.md` and mark `adr-001`
   `Superseded by adr-002`.
4. Rewrite `entrypoint.sh`: resolve the home, materialise the toolchain
   into it, print the start-up report, take the single-instance lock,
   then serve the front door. Subcommands: `serve`, `exec`, `shell`,
   `--version`. An unknown argument serves.
5. Rewrite `Dockerfile`: drop the contract consumer and the baked
   `models.json`, add `util-linux`, install the entrypoint at
   `/usr/local/bin/genesis-pi`, make it the `ENTRYPOINT`, add the brig
   labels and the OCI labels, move the workspace to `/work`, and drop
   Chromium from the default build.
6. Rewrite `versions.env`: keep every pin, add `IMAGE_VERSION`, keep
   `FRONTDOOR_PORT`.
7. Bump the pins in a reviewed commit of their own: pi 1.7.0, pi-web
   0.20.0, uv 0.13.11, and `pi-web/package-lock.json` regenerated.
8. Trim `network-manifest.json`: drop the contract consumer, add the
   entrypoint, and rewrite the port note for brig.
9. Rewrite `scripts/assemble-context.sh`: no contract consumer, no
   profile.
10. Trim `scripts/scan-secrets.sh`: the paths it greps change, and the
    gate asserts that no model configuration is baked.
11. Write `scripts/check-guest-image.sh`: the brig guest requirements
    (the binaries, the guest account, the uid, the writable roots).
12. Rewrite `scripts/smoke.sh` for the round-4 gates: the pins, the
    toolchain, the front door, the secret scan, the no-network start,
    the brig guest requirements, the size budget and the
    unprovisioned start.
13. Rewrite `.github/workflows/docker-image.yml`: no python test job,
    the size gate, the gates renumbered G1 to G10.
14. Extend `.github/workflows/check-pinned-versions.yml` with the size
    of the published image in the weekly report.
15. Rewrite `Makefile`: drop the uv targets, add `check-guest` and
    `version`.
16. Rewrite `AGENTS.md` for a shell, Docker and Actions repository.
17. Rewrite `README.md`: what the image is, what is in it, how to pull
    and run it, the repository, the gates, the pointers.
18. Rewrite `docs/image-layout.md`: the prefixes, the environment
    contract, the start-up algorithm, the materialisation table, the
    brig guest requirements.
19. Edit `docs/front-door.md`: the seam, the environment block, the
    auth model, the idle timeout, the Models panel.
20. Write `docs/operator-guide.md`: the picture, the profile, the
    ports, how the configuration arrives, what persists, the user's own
    work, operating the sandbox, when it does not start, upgrades, the
    security posture.
21. Write `docs/brig-profile.example.yaml`: the ready-to-import
    profile.
