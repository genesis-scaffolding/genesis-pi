# The provisioning contract

The contract is the interface between the genesis agent launcher (the
producer, deferred, not built here) and the image (the consumer, built
here). The contract is written so the image is correct once the
launcher exists, and correct without it in development mode.

The launcher authenticates the user, resolves the cluster-wide
endpoints, prepares the configuration files, creates the sandbox from
the image (pinned by digest), delivers the contract root into the
sandbox, and hands the user a URL and the credentials.

The image validates the contract, places the non-secret configuration,
and starts. It never copies a credential, never rewrites an address,
and never serves a contract it could not validate.

## The contract root

`~/.pi/launcher/` inside the sandbox. One directory, one config set. It
may be delivered as a read-only mount, copied in before start, or
uploaded after start; `pi-provision apply` is idempotent and
re-runnable.

```
~/.pi/launcher/
├── manifest.json      required   the endpoint map and the front door's shape
├── frontdoor.env      optional   KEY=VALUE for the front door (may hold a secret)
├── models.json        optional   pi provider config (overrides the baked default)
├── settings.json      optional   pi settings overlay (merged over the baked file)
└── cli/               optional   files the CLIs read from the working directory
    ├── gac-tokens.json
    ├── genesis-tokens.json
    ├── gmail-config.json
    ├── gmail-tokens.json
    ├── ntfy-config.yaml
    └── web-config.json
```

## `manifest.json`

```json
{
  "schema": "genesis-pi/provision/1",
  "workspace": "/workspace",
  "endpoints": {
    "model_gateway": "http://bifrost.genesis.svc.cluster.local:8090/v1",
    "genesis_api":  "http://genesis-api.genesis.svc.cluster.local:8765",
    "gac_api":      "http://gac-api.gac.svc.cluster.local:8766",
    "crawl4ai":     "http://crawl4ai.genesis.svc.cluster.local:11235",
    "ntfy":         "http://ntfy.genesis.svc.cluster.local:8092"
  },
  "frontdoor": { "port": 30141, "bind": "0.0.0.0" }
}
```

Rules:

* `schema` must equal `genesis-pi/provision/1`. A different value is a
  contract violation and the image refuses to serve.
* `workspace` is an absolute path, the user's working directory inside
  the sandbox. The image does not hard-code it.
* `endpoints.model_gateway` is **required**: without a model channel
  the agent cannot work.
* Every other endpoint is optional, but if present it must be an
  absolute `http`/`https` URL whose host is **not** a loopback address.
  `127.0.0.1`, `localhost` and `::1` mean "this sandbox"; the image
  rejects them loudly.
* `frontdoor.port` and `frontdoor.bind` are optional; the image's
  defaults are `30141` and `0.0.0.0`.
* An unknown top-level key is a warning, not a violation. The schema is
  versioned so it can grow.

## The address shape

The launcher writes the addresses, because the launcher knows the
sandbox's network view.

* `api_host` in `gac-tokens.json` and `genesis-tokens.json`: the
  **sandbox-internal** address of the service. The CLI must reach it
  from inside the sandbox.
* `ui_host` in the same files: the **browser-facing** address, which
  may be a public domain. The CLI prints deep links with it; it never
  dials it.
* `default_host` in `ntfy-config.yaml`: sandbox-internal.
* `server` in `web-config.json`: sandbox-internal (the crawl4ai
  instance).
* The model gateway address goes into `~/.pi/agent/models.json` as the
  provider's base URL.

The image **never rewrites an address**. It validates the shape and
reports the file and field names it checked, never their values.

## The CLI credential files

Every credential file the CLIs read is scoped to the **current working
directory**, not to the home: `gac` -> `<cwd>/.pi/gac-tokens.json`,
`genesis` -> `<cwd>/.pi/genesis-tokens.json`, `gmail` ->
`<cwd>/.pi/gmail-config.json` and `gmail-tokens.json`, the ntfy wrapper
-> `<cwd>/.pi/ntfy-config.yaml`, `web` -> `<cwd>/.pi/web-config.json`
(with a global fallback at `$XDG_CONFIG_HOME/my-extensions/web.json`).

Consequences for the contract:

* The launcher writes the CLI credential files into the **workspace's
  `.pi/`**, which is where the CLIs look when the agent runs there.
  That is the producer side, and it is the launcher's job.
* The image's role is to **validate** that the workspace's `.pi/`
  carries the files the tools need, and to refuse to serve otherwise.
  It does not copy, does not rewrite, does not print.
* The clean end state is an upstream change in `my-agent-skills`: give
  the CLIs a home-scoped fallback consulted when the cwd file is absent.
  That is an ADR in that repository, recommended, not implemented here.

### What the image requires, and what it only checks

| File | Requirement |
|---|---|
| `gac-tokens.json` | required in the workspace's `.pi/` |
| `genesis-tokens.json` | required in the workspace's `.pi/` |
| `gmail-config.json`, `gmail-tokens.json`, `ntfy-config.yaml`, `web-config.json` | optional, but required when the launcher ships the file in the contract root's `cli/` directory |

Every credential file present in the workspace's `.pi/` is checked for
a loopback host address in its host field (`api_host`, `server`,
`default_host`). A loopback address there is a violation: it points at
the sandbox, not at the service.

Shipping a file in the contract root's `cli/` directory is how the
launcher says "this file is part of the contract". The image then
requires it in the workspace.

## `frontdoor.env`

`KEY=VALUE` lines. The image applies them to the front door's
environment. The values are never logged and never reported: only the
key names appear in the report.

The known keys are `PORT`, `PI_CODING_AGENT_DIR`, `PI_OFFLINE`,
`PI_PROVISION_REQUIRED`, `PI_SKIP_VERSION_CHECK`, `PI_TELEMETRY`, and
everything in pi-web's own `PI_WEB_*` namespace. Any other key is
ignored with a warning.

The file's values win over the manifest's `frontdoor.port` and
`frontdoor.bind`. The image's own defaults are the fallback.

## `models.json` and `settings.json`

`models.json` replaces the baked provider configuration in
`$HOME/.pi/agent/models.json`.

The baked provider (`profile/models.json` in this repository) names the
cluster model gateway with a placeholder key, and **carries no model
catalogue**. The launcher must ship a `models.json` with the cluster's
model IDs; until it does, the sandbox has no model to talk to and every
chat fails at the gateway. Dev mode (no contract at all) is
unprovisioned for the same reason.

`settings.json` is an overlay: it is merged over the profile's
`$HOME/.pi/agent/settings.json`. Nested objects are merged key by key;
every other value replaces. Writing the same overlay twice changes
nothing: `pi-provision apply` is idempotent.

## Hand-over semantics

1. The launcher creates the sandbox from the image, **pinned by
   digest**.
2. The launcher delivers the contract root into `~/.pi/launcher/`
   (mount, copy before start, or upload after start) and the workspace's
   `.pi/` credential files into the workspace.
3. The image validates the contract. A present-but-invalid contract is
   a **hard failure**: the front door does not start, the container
   exits non-zero, the sandbox is never handed over. An **absent**
   contract is dev mode: the front door starts with the image's defaults
   and a loud warning, unless `PI_PROVISION_REQUIRED=1`, in which case
   absent is also a failure.
4. The front door starts and answers its readiness probe (`GET /` on
   the front door's port, status < 500).
5. The launcher waits for readiness, then hands the user a URL (a
   domain in production, `host:port` in development) and the
   authentication material (the `PI_WEB_PASSWORD` it chose, or its own
   front-end session in front of the sandbox).
6. The front door is bound inside the sandbox and is **not** published
   directly to the internet. The launcher's routing puts an
   authenticating proxy in front of it; `PI_WEB_ALLOWED_HOSTS` carries
   the forwarded hostname.

## What the contract does not cover

* The launcher's own authentication, its user model, its routing, its
  domain names, its TLS.
* The outer layer's own lifecycle and credential delivery. OpenShell's
  provider-file channel is explicitly non-secret and limited to 16
  files of 64 KiB; **the token files cannot travel that way**. They
  need a host-side provisioning step, an upload, or a mount.
* How the workspace is mounted or copied.
* How the front door's port is published.

## The consumer side

`pi-provision` ships in the image at `/opt/pi-agent/pi-provision` and
on `PATH` as `pi-provision`.

```
pi-provision validate [--contract-root DIR] [--workspace DIR] [--agent-dir DIR] [--json]
pi-provision apply   [--contract-root DIR] [--workspace DIR] [--agent-dir DIR] [--env-file PATH] [--json]
```

* `--contract-root` defaults to `$HOME/.pi/launcher`.
* `--workspace` defaults to the manifest's `workspace`, and to the
  current directory when the manifest names none.
* `--env-file` writes the front door's environment to a file (mode
  600) that the entrypoint sources. The file holds the manifest's
  `frontdoor.port` and `frontdoor.bind`, overridden by
  `frontdoor.env`.
* Exit codes: 0 when the contract holds, 1 when it does not, 2 on a
  usage error.

The consumer never writes a secret, never writes into the workspace's
`.pi/` (it only reads it), never touches the workspace's
`settings.json` or `workspace.json`, and never rewrites an address.
