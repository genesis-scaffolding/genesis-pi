# Development Rules

This project is the pi agent sandbox image: the container brig runs for
one user, carrying pi, the pi-web front door and the whole
`genesis-agent-tools` toolchain. Shell, Docker and GitHub Actions. There
is no python in this repository.

## Conversational Style

Use plain language. Short sentences. No emojis, no fluff, no filler text. Plain ASCII only. No em-dashes. Be direct and concise.

Example:

```
# Good
Thanks. The plan looks right. I will start coding.

# Bad
Sounds great! Let me get started on this for you. I'll work through each
step carefully and keep you posted on progress.
```

## Tool Chain

The repository is shell, Docker and YAML. There is no package manager
here: no uv, no pip, no npm install of your own.

```
# Correct
bash scripts/smoke.sh genesis-pi:local
docker build ...
make build

# Wrong
uv run pytest
pip install ...
```

`make` holds the dev commands. Run `make help` to see the targets.

Shell scripts are bash. Use `bash -n` before committing one, and
`set -euo pipefail` at the top of every script.

## Workflow

```
ADR -> Plan -> Code
```

### When to Write an ADR

Write an ADR only for real architectural decisions. A decision needs an ADR if it:
- Changes module boundaries or import direction
- Introduces a new pattern or tool
- Makes a commitment that is hard to reverse

Trivial changes — a new field, a renamed function, a moved file — do not need an ADR.

### When to Write a Plan

Write a plan when the change touches multiple files or involves architecture. Trivial changes: just do it and test.

### Plan Approval Before Coding

1. Agent investigates the problem and proposes questions or alternatives.
2. Agent and developer discuss until developer is satisfied.
3. Agent writes the ADR and plan.
4. Developer reviews and approves.
5. Agent codes with full autonomy until done.
6. Agent runs the gates.
7. Agent turns control to developer for final review and commit.

## ADR Conventions

Location: `docs/adr/adr-NNN-kebab-case-title.md`

NNN is sequential, zero-padded, never reused.

Structure (Nygard format):

```
# NNN. Title

## Context
Forces at play. What is the problem? What constraints exist?

## Decision
We will [what we decided]. Full sentences.

## Status
Proposed / Accepted / Superseded by adr-NNN

## Consequences
What changes as a result? Positive, negative, neutral.
```

Do not edit existing ADRs. When an ADR is replaced, mark it `Superseded by adr-NNN` and keep the file.

Before making a decision, check existing ADRs. Do not conflict with accepted decisions without a new ADR.

## Plan Conventions

Location: `docs/plans/adr-NNN-kebab-case-title.md`

A plan is a step-by-step todo list. File-level, not implementation details.

```
# Plan for adr-NNN

## Steps

1. Create `src/myproject/new_module.py`
2. Add `Facade` class with `do_the_thing()` method
3. Update `docs/architecture.md`
...
```

## Testing Conventions

The gates are the tests. There is no unit test suite in this
repository: the image is the unit, and the gates run against it.

```
make build            # the image
make smoke            # the local QA gates against the built image
make check-guest      # the brig guest requirements
```

The CI gates are named G1 to G11 and are listed in the README. The
local acceptance list (the brig boot, a real chat, the persistence) is
in `docs/operator-guide.md`.

A gate that needs the registry, the launcher or the cluster is a CI
gate or an acceptance step, not a local one. Do not fake it.

Test the public contract: the image's entrypoint, its ports, its
labels, its files. Follow the regression model: when something breaks,
add a gate so it never breaks again. Do not preemptively add gates.

## Code Conventions

### Comments

Minimal. Code should explain itself. Only write comments for:
- Workarounds (with bug reference if known)
- Non-obvious "why" that cannot be inferred from code and types

### Shell

Quote every expansion. Use `$(...)`, not backticks. Prefer `[[ ]]` over
`[ ]`. Use `local` in every function. Fail loudly: a script that
cannot do its job exits non-zero.

The entrypoint is the exception: it never fails because something is
missing. It reports what is missing and carries on.

### Errors

Crash loudly by default. Only silently use defaults if developer explicitly approves.

### Naming

Shell functions and variables are lower_case_with_underscores. Files
are kebab-case. No abbreviations in public names.

## Dependencies

Developer approval is required before adding any new package to the
image.

The image carries no credential and no egress logic. The toolchain is
consumed from the pinned `genesis-agent-tools` checkout at build time;
nothing in this repository duplicates it.

## Docs

Agent proposes updates to architecture docs. Developer confirms.

New architectural decisions: write a new ADR. Do not edit existing ADRs.

- `docs/image-layout.md` — the prefixes, the environment contract, the
  start-up algorithm, the brig guest requirements
- `docs/front-door.md` — the front door, its environment, its seam
- `docs/operator-guide.md` — the picture and how to use the image
- `docs/brig-profile.example.yaml` — the profile that boots the image

## The Image

`versions.env` holds every pin. CI reads it; the weekly
`check-pinned-versions` workflow reports the drift and opens an issue.
**Never bump a pin in the same commit that reacts to the drift.** A pin
moves by a reviewed pull request, on its own.

`make build` assembles the build context (`scripts/assemble-context.sh`)
and builds the image. `make smoke` runs the local QA gates against the
built image.

The image carries no credential and no model configuration. The
`genesis-agent-tools` toolchain is consumed from the pinned checkout at
build time; nothing in this repository duplicates it.

## Git Workflow

Work on a branch off main.

```
feature/<kebab-name>   # new work
fix/<kebab-name>        # bugfixes
```

Never commit directly to main.

Commit message: one line, concise. No body.

```
# Correct
feat(image): the brig guest image and its entrypoint

# Wrong
feat(image): added the genesis-pi sandbox image, which carries pi, the
pi-web front door and the genesis-agent-tools toolchain, and which the brig
profile boots.
```

Developer signs off before commit.

## Parallel Agent Rules

Multiple agents may work on different files in the same worktree simultaneously.

### Committing

- Only commit files you changed in this session.
- Never use `git add -A` or `git add .`. Stage specific files only.
- Run `git status` before committing. Verify you are staging only your files.
- Track which files you created, modified, or deleted.

### Forbidden

- `git reset --hard` — destroys uncommitted changes
- `git checkout .` — destroys uncommitted changes
- `git clean -fd` — deletes untracked files
- `git stash` — stashes all changes including other agents' work
- `git add -A` / `git add .` — stages other agents' uncommitted work
- `git commit --no-verify` — never allowed

### If Rebase Conflicts Occur

Resolve conflicts in your files only. If there's a conflict in files you did not modify, abort and ask the developer. Never force push.

### Conflict With These Rules

If developer instructions conflict with rules here, ask for confirmation before overriding.
