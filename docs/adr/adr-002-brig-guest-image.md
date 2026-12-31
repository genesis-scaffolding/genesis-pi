# 002. The brig guest image: a self-starting sandbox with a host-delivered configuration

## Context

Gen's design of 2026-11-16 asked for a container image that carries pi
and the toolchain, built by a GitHub Action, for a sandbox that an
outer layer would host. The plan of 2026-11-17 (adr-001) kept the
outer layer undecided and made the image neutral between brig and
OpenShell. It also defined a provisioning contract: a launcher would
deliver a manifest and a set of files, and a python program in the
image would validate them before the front door served anything.

On 2026-12-01 Gen rejected that shape and re-scoped the task. The
sandbox provider is brig. The launcher is not built here and is not
named in this repository. The launcher authenticates the user and
holds the tokens for GAC, genesis and the rest. Those tokens are not
necessarily present, and the sandbox must run anyway. The image
carries, out of the gate, the web UI (pi-web for now), pi and the
whole genesis-agent-tools toolchain. The repository stays minimal and
carries operator documentation that explains the picture and how to
use the image.

The re-scope also removes the python provisioning toolchain
(src/genesis_pi) as over-engineered. That removes the consumer that
read the contract, which leaves the question of how models.json and
the configuration arrive, and what the image does when they do not.

Three facts from brig's own documentation and source shape what is
left.

First, brig boots the container with `sleep infinity`, not with the
image's command. The image's CMD never runs. The process that matters
is the one the profile's `binary:` names, and that only runs when
`brig run` is attached to a terminal. A detached run boots the
sandbox and returns.

Second, brig mounts a host directory over the guest's home at boot.
Anything the image bakes under /root is invisible while the sandbox
is up, so the toolchain has to live outside the home and be
materialised into it at start-up.

Third, the guest account is the last element of the profile's
`guestHome:`, and the image has to run as that account. A fallback
profile root that is baked root-owned breaks every uid but zero.

The re-scope asks for one more thing of the image: it must not stop
for a missing configuration file. The findings of the s-vp0nf
investigation point the same way. The contract root tracked $HOME in
two places at once, the absence of a model was silent, the fallback
profile root was root-owned, and PI_PROVISION_REQUIRED was never read
by the program that was supposed to honour it.

## Decision

We will publish one container image, `genesis-pi`, built by GitHub
Actions and signed with cosign. It is the container brig runs.

The image is a plain OCI image, not a bootable microVM image. The brig
profile sets `genericBoot: true` and brig supplies the kernel. This is
the shape brig's own shipped profiles use. A bootable guest image
would need a pinned third-party BuildKit frontend, an overlay stage
that compiles and injects the guest init, and a check that asserts
the guest kernel; a generic boot needs none of it.

The image runs as root, with the home `/root`. The profile's
`guestHome` is `/root`, so the guest account brig derives is `root`
and the image's user and the guest home agree. The boundary is the
microVM, not the guest account.

Root is not a preference, it is what brig on Linux requires. Hull
takes only a numeric uid and gid (or root) for the image's user,
refusing `USER pi` because resolving the name would mean reading the
image's files, and it skips its gateway admission only for uid 0:
for any other uid, hvi joins the network gateway as that uid and is
refused, because on a rootless install only the invoking host user
may write to the gateway socket. A rootless install also maps guest
uid 0 to the invoking host user, who owns the guest home; any other
uid maps to a subordinate host uid that does not. Verified on
2026-12-31 against brig 0.7.5 and hull 0.3.4: `USER 1000:1000` boots
no further than the kernel line, with `hvi: Permission denied`, and
a stock root image boots. So there is no `pi` account in the image
at all.

The image starts its own service. Its entrypoint is
`/usr/local/bin/genesis-pi`, on the PATH, and it serves the front
door whatever brig passes on the command line, because brig passes its
keep-alive and never the image's command. The entrypoint is also the
profile's `binary:`, so an attached `brig run` starts the same thing.
A second instance in the same sandbox does not start a second front
door: it finds the lock held and exits.

The front door is pi-web, pinned, behind a seam: one prefix
(`/opt/pi-web`), one start command (`genesis-pi serve`), one port
(30141) and one environment block. pi-web is what we have today. Our
own web UI replaces it later without changing the shape of the image.

The toolchain is the pinned `genesis-agent-tools` checkout, baked under
`/opt/pi-agent` and materialised into the writable profile at
start-up: the extensions, the shared libraries, the skills, the
settings file and the default files. The materialisation is
idempotent, and it refreshes the managed files when the image's
toolchain pin changes. It never touches a file the user created.

The user's own work lives in the guest home, which brig persists:
`$HOME/.pi/agent/extensions` for extensions, `$HOME/.local/bin` for
CLIs. Both are on the PATH the image sets, so they work in every
project in the sandbox and survive a restart.

The image carries no configuration and no credential. The model
configuration, the pi settings and the credential files the CLIs read
belong to whoever provisions the sandbox, and they arrive through the
guest home and the workspace, which are host directories. The image
never writes a secret, never validates one, and never refuses to
start because one is missing. Its start-up report names what it found
and what is missing, every time, so an unprovisioned sandbox is never
silent.

The image has no Chromium. The toolchain does not use it, and brig
pages the image into the guest at boot, where every megabyte is paid
for.

Every version is pinned in `versions.env`: the base image, pi, pi-web,
uv, python and the toolchain commit. A weekly workflow compares the
pins with npm and the toolchain repository, checks that the front
door's bundled pi version matches the pinned pi version, and opens an
issue when they drift. It never bumps a pin.

The CI gates run against docker alone: the build, the pins, the
toolchain, the front door, the secret scan, the no-network start, the
signature, the brig guest requirements and the size budget. The brig
boot itself is a local acceptance step on the box that runs brig,
because brig is not installable in the CI runner.

## Status

Accepted. Supersedes adr-001, which stays as the record of the
neutral, contract-driven image.

## Consequences

- The repository loses the provisioning contract, the python consumer
  and the placeholder model configuration. The image's contract with
  whoever provisions a sandbox is now a handful of file paths in two
  host directories, not a schema.
- The image targets brig. A different outer layer would need a
  different way to start the service, because brig's keep-alive
  command and its guest-home mount are what the entrypoint is written
  against.
- An unprovisioned sandbox runs but has no model. The front door's
  Models panel can configure one, and it writes into the guest home,
  where it persists.
- The image is smaller: about 2.1 GB instead of 3.94 GB.
- The entrypoint ignores the command brig passes. That is deliberate,
  and it is the one place where the image depends on how brig starts
  a container.
- The toolchain is copied into the guest home at every first start.
  That costs disk on the host and a second or two at boot.
- The guest account and the image's user have to agree. A profile
  with a different `guestHome` needs a different image.
- pi-web is pre-1.0 and moves fast. The pins move by a reviewed pull
  request, and the front door and the pi CLI have to move together.

## Addendum, 2026-12-31: what the running sandbox actually does

The design above was verified by booting the image on the fleet box
(brig 0.7.5, hull 0.3.4, hvi monitor) and measuring from inside the
guest. The facts below are recorded so the next session does not have
to re-derive them, and they are the source for §13 of the operator
guide.

The boot chain is brig, hull, containerd, then the `urunc` shim,
which starts the guest init under the `hvi` monitor. `brig info`
reports the stack as hull over containerd, runtime
`io.containerd.urunc.v2`, hypervisor `hvi`, rootfs `overlay-block`.
The guest filesystem after boot has exactly two host mounts: the
guest home (`share0` on `/root`) and the project (`share1` on
`/work/<basename>`), both virtiofs. The rootfs is an overlay over
`/lowerroot`; `/tmp` and `/dev/shm` are tmpfs. `/home` is empty: the
guest home is `/root`, and `pi-cwd` in `/root` is the entrypoint's
symlink to the workspace.

The network is not sealed. The guest has one resolver (`198.18.0.1`,
the gateway), IPv4 only, unrestricted egress, and reaches host
services bound on the host (the model gateway on `p3:8090`). The
profile's `network: shared` puts every sandbox on the host on one
network; isolation separates sandboxes but restricts no outbound
traffic, and an egress policy is a separate choice. Publishing the
front door on a non-loopback address makes pi-web's `Host:` trust
check live: `PI_WEB_ALLOWED_HOSTS` must name the hostname the
browser dials, or the front door answers `403 Untrusted request`.
The profile example carries it as a literal `value:`.

Two consequences were learned the hard way. First, `brig sh` starts
a plain shell that does not inherit the image's `ENV PATH`, so the
toolchain was invisible from a shell opened in the guest until the
image wrote `/etc/profile.d/pi-agent-path.sh` and guarded `/etc/profile`
and `/root/.bashrc` (commit `65ee7bf`). Second, the `genesis`, `gac`
and `gmail` CLIs resolve their token files from the current working
directory, not from the pi home; that premise changed with one user
per box, and the escalation to the pi home is `t-bo3407` (ADR 0003 in
genesis-agent-tools).
