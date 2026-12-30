# 001. The per-user agent sandbox image

## Context

Gen wants each user to work with a pi agent that runs inside a
sandbox. The outer layer that provides the sandbox is undecided: brig
(a local orchestration and isolation layer that boots an OCI image as a
microVM) and NVIDIA OpenShell (a policy-enforcing supervisor around a
workload container) are both under investigation. This decision is not
about choosing between them. It is about what the image must look like
so that either can host it.

The unit is a sandbox for one user, running one long-running agent
worker. It is not a one-shot pi process per message. Both outer layers
assume a long-lived canonical process inside the sandbox, and a
one-shot process is a poor fit for that model.

The front door is a web UI. The user is handed a URL, authenticates,
and chats; pi runs under the hood; several pi agents can run inside
one sandbox. The reference implementation is pi-web, an MIT-licensed
web UI for pi.

The toolchain is currently installed per host by `install.sh`, which is
idempotent but not declarative: which pi, which extensions, which
skills is still a per-host fact. The image makes the image tag the
version.

A future service, the genesis agent launcher, will authenticate the
user, configure the cluster-wide endpoints, provision the sandbox and
copy or mount the configuration files into it before hand-over. That
service is not built yet. This decision defines the contract the
image consumes, not the producer.

Three facts from the outer-layer investigations shape the image. Both
treat the image as the tooling-distribution mechanism, so the tooling
belongs in the image. Both constrain the filesystem, so the toolchain
is baked under a read-only prefix and materialised into a writable
profile at start-up rather than baked into the home. Both want the
network to be somebody else's problem, so the image carries no proxy,
no allowlist and no credential.

The CLIs in the toolchain read their credential files from the current
working directory, not from the home. That constraint survives the move
to a sandboxed model, and it decides where the launcher must place
those files.

## Decision

We will ship a container image, built by GitHub Actions from a
dedicated `genesis-pi` repository, that carries pi, the pi-web front
door and the whole `genesis-agent-tools` toolchain, and that is designed
to run unchanged under either outer layer.

The image has one read-only prefix per component: `/opt/pi-agent` for
the toolchain and `/opt/pi-web` for the front door. Nothing is baked
into the home. The entrypoint copies the toolchain into the writable
profile at start-up and relocates the profile when the home is not
writable, so the image works under a read-only home and under a
replaced home alike.

The sandbox's canonical process is the front door. The image's default
command starts it in the foreground, it listens on a documented port,
and it answers a documented readiness probe. The front door is a seam:
one start command, one port, one environment block, so that it can be
replaced without redesigning the image.

The writable profile is one tree, `$HOME/.pi`. `$HOME/.pi/agent` is
pi's own agent directory: extensions, skills, settings, provider
configuration and sessions. `$HOME/.pi/launcher` is the contract root,
where the launcher delivers the provisioned configuration.

The provisioning contract has one producer and one consumer. The
producer is the launcher, which is not built here. The consumer is
`pi-provision`, which ships in the image: it validates the manifest,
places the launcher's non-secret configuration, and validates the
credential files in the working directory. It never writes a secret,
never copies a credential into the working directory and never rewrites
an address. The launcher knows the sandbox's network view, so it writes
the addresses that are correct from inside the sandbox; the image only
rejects loopback addresses, which would point at the sandbox itself.

The front door does not serve traffic until the contract validates. A
present but invalid contract is a hard failure. An absent contract is
development mode, unless the contract requires it.

The model channel is the cluster gateway. The image carries the
gateway provider with a placeholder key and the model catalogue; the
cloud provider credential stays in the gateway and no credential of any
kind is baked into the image. The front door's idle shutdown is
disabled: a sandbox must not evict its own agent.

Every version is pinned in one file: the node base image, pi, pi-web,
uv, the python version, the playwright version, and the `genesis-agent-tools`
commit. A scheduled workflow compares the pins against npm and the
toolchain repository, checks that the front door's bundled pi version
matches the pinned pi version, and opens an issue when they drift. It
never bumps a pin by itself.

The image is published to GHCR under the fleet's registry and signed
with cosign, because brig verifies images before boot.

We will not decide anything about alternative pi core tools. The image
keeps the extension point open: pi's package spec is a build argument,
the agent directory is writable, and the baked settings file is where
a built-in tool would be toggled off in favour of an extension.

## Status

Superseded by adr-002

## Consequences

- The toolchain stops being a per-host fact: one image is the
  distribution unit, and the image tag is the version.
- The image is neutral between the two outer layers, so the decision
  between them stays open and costs nothing to change later.
- The image carries no state that must survive a rebuild and no
  credential, so it can be published to a registry and shared.
- The front door and the pi CLI must move together: pi-web bundles the
  pi SDK at an exact version, and the build fails if it does not match
  the pinned pi version. A front-door upgrade is therefore an image
  rebuild, not a hotfix.
- pi-web is pre-1.0 and moves quickly. The pin-check workflow tracks
  it; the image never floats.
- The credential files live in the working directory, which means the
  launcher must place them there and the workspace's copy must not
  outlive the sandbox. A workspace that is copied per sandbox avoids
  leaving stale addresses on the host.
- The profile has to be materialised at start-up on every run, which
  costs a copy of the extensions and skills per sandbox.
- The launcher is not built by this decision. The image is correct
  without it, in development mode, and correct with it once the
  contract is honoured.
