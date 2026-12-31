# The operator guide

How the genesis-pi sandbox is put together, and what to do with it.

## 1. The picture

```
host
├── the launcher (not this repository, not built yet)
│     1. creates the guest home and the workspace
│     2. writes models.json / settings.json into the guest home
│        and the CLI credential files into the workspace's .pi/
│     3. issues a brig command that starts the sandbox and publishes
│        30141
│
└── brig
      ├── boots the image (a plain OCI image, genericBoot: true)
      │     the container's command is brig's own: sleep infinity
      │     the entrypoint (ours) serves the front door
      ├── mounts the guest home (host dir) at /root
      ├── mounts the workspace  (host dir) at /work/<basename>
      ├── sets HOME=/root and BRIG_PROJECT=/work/<basename>
      └── publishes guest 30141 on 127.0.0.1:30141 on the host
            │
            └── inside the guest
                  ├── pid 1: /usr/local/bin/genesis-pi  (our entrypoint)
                  │     resolves HOME, materialises the toolchain into
                  │     $HOME/.pi/agent, prints the start-up report,
                  │     execs node /opt/pi-web/bin/pi-web.js
                  ├── /opt/pi-agent   the baked toolchain (read-only)
                  ├── /opt/pi-web     the baked front door (read-only)
                  └── $HOME/.pi/agent the writable profile (extensions,
                        skills, settings, models.json, sessions, auth.json)
```

Three sentences matter:

* The launcher creates the directories and starts the sandbox.
* brig runs the container and publishes the port.
* The image serves pi-web and holds the user's work in the guest home.

The launcher is referred to by its role. This repository never describes
its internals.

## 2. What the image provides

| | |
|---|---|
| The entrypoint | `/usr/local/bin/genesis-pi`, on the PATH, the image's `ENTRYPOINT` and the profile's `binary:` |
| The port | `30141`, inside the guest on `0.0.0.0` |
| The guest home | `/root` |
| The guest account | `root`, uid `0` |
| The workspace | `$BRIG_PROJECT`, which brig sets to `/work/<basename>`; the image never hard-codes it |
| The labels | `sh.brig.agent=genesis-pi`, `sh.brig.agent.cli=genesis-pi`, `sh.brig.variant=stock` |
| The image | `ghcr.io/genesis-scaffolding/genesis-pi`, signed with cosign (keyless) |

## 3. The brig profile

`docs/brig-profile.example.yaml` is the profile the operator imports.
Line by line:

| Line | What it is for |
|---|---|
| `image:` | the image brig boots. Pin it by digest when the operator wants an exact one. |
| `guestHome: /root` | not cosmetic. The last element is the guest account brig runs the sandbox as, so it has to be the image's own user. The image runs as root: hull on Linux skips its gateway admission only for uid 0, and a rootless install maps guest uid 0 to the invoking host user, who owns the guest home. |
| `binary: /usr/local/bin/genesis-pi` | the one command that starts the service. The absolute path does not depend on the exec's `PATH`. The bare name `genesis-pi` works too: it is on the `PATH`. |
| `genericBoot: true` | a plain OCI image. brig supplies the kernel. |
| `mem:`, `cpus:` | brig requires both. 4 GB and 4 vCPU is the working default: the image is about 2.1 GB and pi-web, node and the toolchain want room. |
| `network: shared` | the agent has to reach the model gateway. `isolated` with an egress policy works too; `offline` gives a sandbox with no model. |
| `env:` | the front door's environment. `PI_WEB_PASSWORD` is the operator's choice and is never baked into the image. |
| `headless: true` | there is no display in a sandbox. |

## 4. Starting a sandbox

```bash
# the profile
brig agent import docs/brig-profile.example.yaml
brig plan genesis-pi

# a session, with the workspace and the published port
brig run -d genesis-pi@session1 /path/to/workspace --publish 30141

# the port on the host
curl -I http://127.0.0.1:30141/
```

The host side binds `127.0.0.1` unless the operator says otherwise.
`brig network publish` publishes a port afterwards. To reach the
sandbox from another machine (for example over a VPN), publish on a
non-loopback address, `--publish <host-ip>:30142:30141`, and set
`PI_WEB_ALLOWED_HOSTS` in the profile to the hostname the browser
dials, or the front door answers `403 Untrusted request` (§13).

The guest home is a host directory brig creates. `--home` names it, so
the same guest home can be shared between sessions (the user's own
extensions and CLIs then follow the user between sandboxes).

## 5. How the configuration arrives

Two host directories, no schema. The launcher writes into them before
the sandbox boots.

| What | Where it lives in the guest | Who writes it |
|---|---|---|
| `models.json` (pi's provider configuration) | `$HOME/.pi/agent/models.json` | the launcher, into the guest home |
| pi's `settings.json` | `$HOME/.pi/agent/settings.json` | the launcher, or the image's default when it is absent. After a toolchain pin bump the image's default wins: see §11. |
| pi's `auth.json` (the provider key) | `$HOME/.pi/agent/auth.json` | the launcher, the operator, or the front door's Models panel |
| the CLI credential files (`gac-tokens.json`, `genesis-tokens.json`, `gmail-config.json`, `gmail-tokens.json`, `ntfy-config.yaml`, `web-config.json`) | `<workspace>/.pi/` | the launcher, into the workspace |
| the front door's password and allowed hosts | the process environment | the profile's `env:` block |

Two alternatives, both optional:

* **brig's `files:` binding.** It writes a stored secret into a path
  under the guest home. It has to land inside a declared tmpfs, so what
  it delivers does not survive a stop. Fine for a rotated credential,
  wrong for `models.json`.
* **The front door's Models panel.** pi-web writes pi's model
  configuration and keys itself, into the same `$HOME/.pi/agent`. This
  is the operator's path when no launcher is in the picture: open the
  UI, add a provider, and it persists in the guest home.

Nothing in the image is required. A missing `models.json`, a missing
setting, a missing credential: the container starts, and the start-up
report names what is missing.

## 6. What persists and what does not

| | |
|---|---|
| The guest home | persists across stop and start. It is the only writable tree the agent needs. `brig rm` deletes a guest home brig created; `brig stop` keeps it. |
| The workspace | whatever the operator mounted. It is the user's own directory, shared with the host. |
| The image | immutable. A new image reaches a running sandbox on the next start. |
| A tmpfs-covered path | does not persist. A `files:` binding lands there. |
| A relocated profile | if the guest home is not writable, the entrypoint moves the profile to `/tmp/genesis-pi-home-<uid>`, which does not persist. The report says so. |

## 7. The user's own work

| The user writes | Where | How it is found | Survives a restart |
|---|---|---|---|
| a pi extension | `$HOME/.pi/agent/extensions/<name>/` | pi auto-discovers `<agent-dir>/extensions/`; `/reload` picks it up | yes |
| a pi skill | `$HOME/.agents/skills/<name>/` | pi discovers the skills in the agent dir and in `~/.agents/skills/` | yes |
| a CLI | `$HOME/.local/bin/<name>` | the guest home's `.local/bin` is on the `PATH` | yes |
| a prompt, a theme, an MCP server | `$HOME/.pi/agent/{prompts,themes,mcp.json}` | pi's own paths | yes |

All four live in the guest home, not in a project directory, and the
`PATH` does not change with the working directory. They work in every
project in the sandbox.

One caveat: a skill or an extension the user writes into the guest home
is not in the image and not in the toolchain pin. It is per sandbox (or
per guest home, if the home is shared between sessions), and it does
not travel with a new image.

## 8. Operating the sandbox

```bash
brig ls                      # the sandboxes and their state
brig logs genesis-pi@session1   # the start-up report and the front door's log
brig sh genesis-pi@session1     # a shell in the guest
brig stop genesis-pi@session1   # stop it, keep the guest home
brig rm genesis-pi@session1     # remove it, and the guest home brig created
brig network publish 30141      # publish a port
brig network unpublish 30141
```

## 9. The local acceptance list

The list an operator walks through on the box that runs brig. **L1 runs
anywhere**: it is the build and the gates, and it is what CI runs. L2 to
L12 need brig, so they run on the fleet's Linux box.

| # | Step | How it passes |
|---|---|---|
| L1 | the local build and the local gates | `make build` and `make smoke` pass, and the local context is the CI context |
| L2 | brig's own guest check | brig's `script/check-guest-image.sh <image> genesis-pi` exits 0 against the real image under our profile |
| L3 | the profile | `brig agent import docs/brig-profile.example.yaml`, then `brig plan genesis-pi` shows the expected image, guest home, ports and memory |
| L4 | the boot | `brig run -d genesis-pi@<session> <workspace> --publish 30141` returns, `brig ls` shows the sandbox up, the published port answers, and `brig logs` shows the start-up report |
| L5 | the materialisation | `brig sh` shows the 5 extensions and the 18 skills in the guest home, the settings file with the opt-in exclusions, and the shims on the `PATH` |
| L6 | the user's own CLI | a script written to `~/.local/bin` runs from the workspace and from a second project directory, and is still there after a stop and a start |
| L7 | the user's own extension | an extension dropped into `~/.pi/agent/extensions/` is discovered by pi and loads without error |
| L8 | the workspace | the host's workspace content is visible in the guest, and a file written in the guest lands on the host |
| L9 | the unprovisioned start | with nothing provisioned, the sandbox comes up and the report names the missing pieces; after a `models.json` is dropped into the guest home and the sandbox restarts, the model is there |
| L10 | the persistence | a stop and a start keep the sessions, the user's files and the provisioned configuration |
| L11 | a real chat | with a provisioned `models.json` and the cluster reachable, a message in the front door gets an answer |
| L12 | the size | the image is about 820 MB compressed; no gate fails on size |

The gates cover what docker can see (G2 to G11 in `scripts/smoke.sh`).
The list covers what only brig can show: that the sandbox boots, that
the guest account matches the image's user, that the workspace lands
where brig says it lands, and that the published port answers.

## 10. When it does not start

The start-up report is printed on every start, before the front door
starts. It names what was found and what is missing.

```
[genesis-pi] image: genesis-pi 0.1.0 (toolchain c187b4216fe905ef350a533e6434cfa9d83c24e6, pi 1.7.0, pi-web 0.20.0)
[genesis-pi] home: /root (writable)
[genesis-pi] profile: /root/.pi/agent (5 extensions, 18 skills, settings.json)
[genesis-pi] workspace: /work/Documents (BRIG_PROJECT)
[genesis-pi] models: none at /root/.pi/agent/models.json (the agent has no model configured)
[genesis-pi] auth: no PI_WEB_PASSWORD (anyone who can reach the published port reaches the agent)
[genesis-pi] serving: http://0.0.0.0:30141
```

The three common cases:

| What the report says | What it means | What to do |
|---|---|---|
| `models: none at ...` | the sandbox has no model. The front door is up; the chats fail. | write a `models.json` into the guest home and restart, or add a provider in the Models panel. |
| `auth: no PI_WEB_PASSWORD` | anybody who can reach the published port reaches the agent. | set `PI_WEB_PASSWORD` in the profile's `env:` block. |
| `home: relocated to /tmp/...` | the guest home is not writable. The profile does not persist. | check the guest home's ownership on the host. On a rootless install guest uid 0 maps to the invoking host user, so the home must be owned by that user. |

`workspace: /work (the default)` means brig did not export
`BRIG_PROJECT`: no project was mounted, and the sandbox works in
`/work`.

## 11. Upgrades

The guest home persists, so a new image reaches a running sandbox on
the next start. The toolchain is refreshed when the image's toolchain
pin moved: the managed files under `$HOME/.pi/agent` and
`$HOME/.agents/skills` are overwritten with the new ones, and the
files the user created are left alone.

To roll back, start the sandbox on the previous image (by digest, or
by the previous `sha-<short>` tag). The profile's toolchain stamp is
older than the image's, so the managed files are refreshed back.

## 12. The security posture

The image holds no credential and no model configuration. The front
door binds `0.0.0.0` inside the sandbox, and brig publishes it on
`127.0.0.1` on the host by default. Set `PI_WEB_PASSWORD` in the
profile. The boundary is the microVM, not the account inside it: the
the guest runs as root, and everything the agent does happens inside
the virtual machine, not on the host.

## 13. What the boot looks like, and what the guest sees

Measured on the fleet box (brig 0.7.5, hull 0.3.4, hvi monitor) on
2026-12-31. `brig info` reports the stack as: hull over containerd,
runtime `io.containerd.urunc.v2`, hypervisor `hvi`, rootfs
`overlay-block`.

### The boot chain

1. **brig** reads the profile, pulls the image into its own
   containerd namespace, and asks hull to boot it. hull starts the
   guest kernel in a microVM under the `hvi` monitor, then hands the
   container rootfs to a containerd shim, `urunc`. The shim is the
   process that starts the guest's init and waits for the container's
   main process; brig's `sleep infinity` keep-alive is the command it
   passes, and the image's entrypoint serves the front door instead
   (§4). The microVM is the boundary: the guest's kernel is its own,
   and the only host paths inside are the two virtiofs shares.
2. **The entrypoint** resolves the home, materialises the toolchain,
   takes the lock, and `exec`s pi-web, which becomes pid 1's child.
   The front door then opens in the workspace brig mounted.

### The filesystem after boot

| Mount | Type | Host backing | Persists |
|---|---|---|---|
| `/` | overlay over `/lowerroot`, upperdir `/run/urunc-overlay/upper` | the image | no |
| `/root` | virtiofs `share0` | `~/.brig/homes/brig-<ref>/` (the guest home) | yes |
| `/work/<basename>` | virtiofs `share1` | the project named on the `brig run` line | yes (it is your directory) |
| `/tmp`, `/dev/shm` | tmpfs | none | no |

`/root` is the guest home, not `/home/root`: `/home` is empty, and
`HOME=/root`. `pi-cwd` in `/root` is a symlink the entrypoint creates
to the workspace brig mounted (`/work/<basename>`), so the agent can
find the default working directory without knowing the mount name.
Nothing else from the host is mounted; the rootfs is the image itself.

The workspace is the project argument of `brig run`:
`brig run -d genesis-pi /path/to/repo --publish ...` mounts it at
`/work/repo`, and the front door opens there. Without a project
argument brig mounts nothing and the front door opens in `/work`.

### The network

The guest is a normal Linux box on a flat network, not a sealed one.
Measured from inside the guest:

- One resolver: `198.18.0.1`, also the default gateway. Public names
  resolve and connect (IPv4 only; the guest has a link-local `fe80::`
  and `::1`, but no global IPv6 address). `/etc/hosts` holds only
  `localhost` and the guest hostname. There is no `host.docker.internal`,
  `host.containers.internal` or `brig.internal` entry.
- Egress is unrestricted. There is no allow list and no egress policy
  on the profile.
- Host services are reachable: the guest resolves the host's name and
  reaches services bound on it (the model gateway on `p3:8090`, the
  bare-metal pi-web on `p3:30141`). This is what makes a `models.json`
  with `baseUrl: http://p3:8090/v1` work inside the sandbox.
- The posture is `shared`: every sandbox on the host shares one
  network, and sandboxes on it can reach each other. `isolated`
  gives the sandbox its own network; neither posture restricts
  outbound traffic. An egress policy is a separate choice, enforced
  at the network gateway on hull/hvi.
- The credential broker is not reachable from this profile: it vends
  no credentials, only a literal `PI_WEB_ALLOWED_HOSTS` value.

Publishing on a non-loopback address (for example
`--publish 100.125.22.29:30142:30141`) exposes the front door on the
network the host is on. The browser then sends a `Host:` header for
the name it dialled, and pi-web trusts only the names in
`PI_WEB_ALLOWED_HOSTS` (plus loopback and the IP itself): an untrusted
`Host:` gets `403 Untrusted request`. The profile's `env:` block must
therefore carry the hostname the browser uses, as a literal `value:`,
not only the password. The bare-metal instance on the same host
carries the same variable for the same reason.

### The CLI credential files

The pi configuration lives in `/root/.pi/agent` (`models.json`,
`auth.json`, `settings.json`, `extensions/`, `sessions/`). The
`genesis`, `gac` and `gmail` CLIs do not look there: each resolves its
token file from the current working directory, walking up from it,
and falls back to the pi home only when no ancestor holds one
(`t-bo3407`, ADR 0003 in `genesis-agent-tools`). A `models.json`
written into the guest home survives restarts; a token written into
the workspace's `.pi/` is a host-visible file in the mounted project.
An unauthenticated CLI is reported by its `config show` / `status`,
never by a silent failure.
