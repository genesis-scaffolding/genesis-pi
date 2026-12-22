# The front door

The front door is the web UI the user reaches. It is the sandbox's
canonical process: one long-running foreground server that hosts pi's
agent loop for that user.

## The choice

| Candidate | What it is | Verdict |
|---|---|---|
| **pi-web as-is** | A Next.js web UI for pi (`agegr/pi-web`, MIT). npm `@agegr/pi-web`, pinned **0.20.0**. Runs pi's agent loop **in-process** through pi's SDK. | **Chosen.** |
| A self-hosted equivalent | Our own web UI over pi's RPC mode (`pi --mode rpc`, JSONL over stdin/stdout, a long-lived subprocess) or over the SDK. | Not chosen: it is a web UI that already exists, in MIT-licensed form, with the features we would otherwise have to build (sessions, streaming, files, terminals, git, MCP, subagents). |
| pi's own web server | Does not exist. pi's output interfaces are text (TUI), print, `--mode json`, `--mode rpc`. No HTTP server, no web UI, no session browser. | Not a candidate. |

The gate is kept open: the front door is a seam (see below), so the
choice stays reversible.

### What pi-web gives us

* **A long-running, in-process agent host.** One Node process, many
  agent sessions. `POST /api/agent/[id]` creates the session in-process
  (`createAgentSessionFromServices()`); events stream over SSE
  (`GET /api/agent/[id]/events`).
* **A configuration surface.** The Models panel writes pi's model
  configuration and provider keys into the same `<agent-dir>` the image
  materialises, so an operator without a launcher can still configure a
  sandbox from the browser.
* **Version coherence with the pi CLI.** pi-web pins every
  `@earendil-works/*` package **exactly** at the same version the image
  pins for pi. The build fails when they drift apart.
* **Authentication.** `PI_WEB_PASSWORD` enables the browser password
  login; API clients may use Basic Auth with the username `pi`.
  `PI_WEB_ALLOWED_HOSTS` lists the exact proxy or custom hostnames a
  reverse proxy may present.
* **Binding.** Default `127.0.0.1:30141`; `PI_WEB_HOSTNAME` / `--hostname`
  and `PORT` / `--port` override. Inside a sandbox the bind must be
  `0.0.0.0`.
* **Multi-agent.** A session per chat, plus built-in subagents
  (`/api/subagents/*`, a built-in subagent switch and `maxConcurrent`).
  "Several pi agents in the same sandbox" is native, not bolted on.
* **Agent-adjacent tooling.** Terminal sessions (`node-pty`), a file
  browser and upload, git status and diff, worktrees, MCP management,
  model configuration, skill management.
* **Offline hygiene.** `PI_WEB_SKIP_VERSION_CHECK=1` disables its
  update check; `PI_OFFLINE` disables pi's automatic network activity.

### The costs, stated plainly

* **The image grows.** Next.js plus `node_modules` (react, xterm,
  node-pty) on top of the toolchain. The build log reports the size.
* **The front door pins pi.** pi-web bundles the pi SDK at an exact
  version. If pi-web releases a version built against a newer pi, the
  image's pi CLI pin and the front door's bundled pi drift apart. That
  is a **CI gate** (the coherence check), not a hope.
* **Reproducibility.** The published pi-web ships no lockfile, so its
  dependencies would resolve afresh on install. This repository keeps
  its own `pi-web/package-lock.json`, so the image is reproducible even
  though the tarball is not.
* **Pre-1.0.** pi-web is 0.x and moves fast. Every move is an image
  rebuild.

## The seam

The image treats the front door as a replaceable component:

* one documented start command (`genesis-pi serve`, which execs
  `node /opt/pi-web/bin/pi-web.js`),
* one documented port (`30141`),
* one documented readiness probe (`GET /` on that port, status < 500;
  the image's health check does exactly that),
* one environment block (`PI_WEB_*`, `PORT`, `PI_CODING_AGENT_DIR`),
  the image's defaults, overridable by the operator's environment,
* one prefix (`/opt/pi-web`), separate from the toolchain prefix
  (`/opt/pi-agent`).

Swapping pi-web for another UI (a fork, a different product, a thin RPC
wrapper) is a change to one start command, one port, one environment
block and one pin, not a redesign of the image.

## The auth model

The front door has no authentication unless `PI_WEB_PASSWORD` is set.
With it set, the browser gets a password login, and API clients may use
Basic Auth with the username `pi`. The password is never baked into
the image: the operator puts it in the brig profile's `env:` block, or
the launcher puts it in the container's environment.

`PI_WEB_ALLOWED_HOSTS` lists the exact proxy or custom hostnames a
reverse proxy may present. It does not change the address the front
door binds to.

The image does not refuse to serve without a password. The start-up
report says, on every start, when there is none: anybody who can reach
the published port reaches the agent.

## The idle timeout

`PI_WEB_IDLE_TIMEOUT_MS=0` is the image's default. pi-web's own default
is 600000 (ten minutes), which is wrong for a sandbox: a sandbox must
not evict its own agent after ten idle minutes.

## The Models panel

pi-web writes pi's model configuration and keys itself, into the same
`<agent-dir>` the rest of the image uses (`$HOME/.pi/agent`). That is
the operator's path when no launcher provisions the sandbox: open the
UI, add a provider, and it persists in the guest home, which brig
keeps.

## What our own UI later has to provide

A replacement front door has to give the user the same seam:

* a session per chat, with streaming, a file browser, a terminal and
  the git tools the agent needs,
* the same configuration surface: the model catalogue, the provider
  keys, the skills,
* the same readiness signal: `GET /` on the same port, a status below
  500,
* the same environment block, so the image's contract with the
  operator does not change.

Everything else the current front door does is a bonus, not a
requirement.

## The environment

| Key | Image default | Why |
|---|---|---|
| `PORT` | `30141` | The front door's port; also the readiness probe's target and brig's publication target. |
| `PI_WEB_HOSTNAME` | `0.0.0.0` | Inside the sandbox the front door must listen on all interfaces; brig publishes the port on `127.0.0.1` on the host, and the operator's reverse proxy is what keeps it unreachable from outside. |
| `PI_WEB_PASSWORD` | unset | The operator's choice; set in the brig profile's `env:` block and handed to the user with the URL. |
| `PI_WEB_ALLOWED_HOSTS` | unset | The hostname a reverse proxy presents; must match exactly. |
| `PI_WEB_IDLE_TIMEOUT_MS` | `0` | A sandbox must not evict its own agent after ten idle minutes. pi-web's default is 600000 (ten minutes), which is wrong for a sandbox. |
| `PI_WEB_NO_OPEN` | `1` | No browser in a container. |
| `PI_WEB_SKIP_VERSION_CHECK` | `1` | No start-up phone home. |
| `PI_CODING_AGENT_DIR` | `$HOME/.pi/agent` | pi and the front door share one agent dir: extensions, skills, settings, provider configuration and sessions. |
| `PI_OFFLINE` | `1` | No automatic catalogue refresh. Overridable if a user wants live catalogues. |

## The alternative front door, named for completeness

A thin front door over `pi --mode rpc` gives one OS process per agent.
RPC mode is explicitly designed for "language-independent integrations,
process isolation, IDEs, and custom user interfaces". It is the answer
if strict process-per-agent isolation is wanted, or if pi-web is only
wanted as a reference for the UI. It is not this image's choice; it is
the fallback if pi-web's in-process model is rejected.
