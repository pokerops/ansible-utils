# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Development Environment

This project uses **devbox** for development environment management with **uv** for Python dependency management. The environment is configured for Ansible collection development with molecule testing.

### Setup Commands

```bash
devbox install           # Install all required packages and dependencies
devbox run uv sync       # Sync Python dependencies
```

### Dependency Management

**Initial Setup:**

```bash
uv lock                  # Create uv.lock with pinned versions
```

**Updating Dependencies:**

```bash
uv sync --upgrade        # Update to latest compatible versions
uv lock --upgrade        # Update lock file with new versions
```

**Adding New Dependencies:**

```bash
uv add package@latest    # Add to [project].dependencies, then `just lock` to exact-pin
```

This repository declares no `dev` group — the toolchain lives in `[project].dependencies`
and reaches consuming repos transitively through the plugin's dev-group git entry.

**Updating All Dependencies to Latest Versions:**

```bash
just update              # Updates to latest versions and shows formatted output for pyproject.toml
```

### Core Development Commands

The root `justfile` is **standalone by design** — it does not import the plugin
justfile, so only dependency-maintenance recipes exist at the repository root:

```bash
just update              # Re-pin to latest compatible versions, then exact-pin from the lock
just upgrade             # Same, but resolves to latest versions first
just lock                # Rewrite pyproject.toml pins from the resolved lock file
just check-deps          # Fail if any dependency is unpinned
just configure           # Point config/pyproject.toml at the current repo and branch
just renovate-test       # Dry-run renovate against tests/renovate (needs docker or podman, and a GitHub token)
```

Use `just`. **`make` is deprecated** — see [Make Deprecation](#make-deprecation).

The plugin's `lint`, `build`, `test`, `converge`, `verify`, and `publish` recipes are
**not** available at the repository root, and importing them would be actively harmful:
the plugin's `sync` runs `uv sync --only-dev`, which would resolve to this repository's
`pyproject.toml` — it declares no `dev` group — and prune `.venv` of the entire
toolchain. Exercise those recipes in the consumer projects under `tests/` instead.

## Architecture

### Repository Structure

- `action.yml` - Composite action that runs `devbox run -- <run>` in a target
  repository, defaulting to `just test`
- `.github/workflows/` - Reusable workflows consumed downstream via `workflow_call`
  (`build.yml`, `lint.yml`, `release.yml`, `renovate.yml`, `version.yml`), plus this
  repository's own CI (`devbox.yml`, `dependencies.yml`)
- `devbox/` - Devbox configuration and utilities
  - `molecule/` - Molecule testing configuration
    - `config/` - justfile, pyproject.toml, workflow and skill templates (plus a
      deprecated `Makefile`)
    - `config/{build,lint,release-collection,release-role,renovate,version,molecule}.yml` - Workflow templates installed
      into consuming repositories as `.github/workflows/*`
    - `config/skill.md` - Claude Code skill installed into consuming repositories
    - `plugin.json` - Devbox plugin definition for molecule
- `renovate/ansible.json` - Renovate preset for role and collection tags, devbox
  packages, python pins, and GitHub Actions, consumed by the reusable `renovate.yml` as
  `github>pokerops/ansible-utils//renovate/ansible`
- `renovate.json` - This repository's own Renovate rules (the python split); never
  shipped downstream
- `tests/` - Consumer projects that exercise the devbox molecule plugin
  - `collection/` - Minimal `pokerops.test` collection (`galaxy.yml`,
    `playbooks/test.yml`, molecule scenario under `extensions/molecule/default/`)
  - `role/` - Minimal role (`meta/main.yml`, molecule scenario under
    `molecule/default/`)
  - `renovate/` - Deliberately stale ansible, devbox, python, and GitHub Actions pins for
    `just renovate-test`; not a devbox project, never installed from

There is no `actions/` directory; the workflow definitions live in the two locations
above.

### Development Workflow

This is an **Ansible actions repository** providing reusable GitHub Actions workflows for Ansible collections. The workflows are designed to be called from other repositories via `workflow_call`.

### Testing the Devbox Molecule Plugin

`tests/collection/` (a `pokerops.test` collection) and `tests/role/` are standalone
devbox projects that include the plugin and define no `justfile` or `pyproject.toml`,
so the full wrapper fallback applies. They are where the plugin's own
recipes get exercised:

```bash
cd tests/collection      # or tests/role
devbox run -- just debug # print every path the wrapper resolved
devbox run -- just lint  # yamllint, then ansible-lint
devbox run -- just test  # full molecule sequence
```

Equivalently, `devbox shell` first and drop the `devbox run --` prefix. Bare `molecule`,
`ansible-lint`, and `yamllint` are not on `PATH` and will not pick up the plugin config.

### Agent Skill Injection

`just init` / `just overwrite` installs
`devbox/molecule/config/skill.md` into the consuming repository at
`.claude/skills/pokerops-ansible/SKILL.md`, alongside the generated workflow files. The
plugin writes a self-ignoring `.gitignore` next to it, so the skill is never committed
downstream and is refreshed from this repository on every `init`.

When changing the targets, conventions, or CI gates that consuming repositories rely on,
update `devbox/molecule/config/skill.md` in the same change.

### Install Destinations Are Encoded in the Rendered Filename

`init` / `overwrite` dispatch on the prefix of the rendered virtenv filename, not on a
list of paths in the recipe. Adding a downstream file means adding a `create_files`
entry in `plugin.json` under the right prefix:

| Rendered name               | Installed to                  | Gated on        |
| --------------------------- | ----------------------------- | --------------- |
| `action_all_<n>.yml`        | `.github/workflows/<n>`       | always          |
| `action_collection_<n>.yml` | `.github/workflows/<n>`       | `galaxy.yml`    |
| `action_role_<n>.yml`       | `.github/workflows/<n>`       | `meta/main.yml` |
| `skill_<n>.md`              | `.claude/skills/<n>/SKILL.md` | always          |

Only skills are force-refreshed; actions are installed on `init` only when absent, and
replaced on `overwrite`.

Both recipes also delete a downstream `.github/dependabot.yml` left by an older plugin,
see [Renovate Owns GitHub Actions](#renovate-owns-github-actions).

Downstream the templates fall into two tiers, and `config/skill.md` documents the split
so agents in consuming repositories stop treating them alike:

- **Upstream-owned** — `lint.yml`, `build.yml`, `version.yml`, `release.yml`,
  `renovate.yml`. Each is a single `uses:` line pointing at a reusable workflow here,
  so behaviour changes belong in `.github/workflows/` of this repository, never in the
  installed copy.
- **Seeds** — `molecule.yml`. The consuming repository owns its runner, image matrix,
  secrets, and log-upload steps, so `overwrite` flattens real work; the skill sends
  downstream agents to `init` by default and to `git checkout --` afterwards.

Keep the seed minimal and expect it to diverge downstream. A consuming repository knows
things this template cannot: which scenarios exist and which of them are shared, which
need a libvirt runner or secrets, and what has to run after `just ... test` —
`pokerops.rke2` uploads molecule logs, splits scenarios across workflows, and pins
`max-parallel`. Machinery that tries to infer any of that upstream — discovering
scenarios, adding template inputs — buys regeneration and costs the ability to express
the real case. A seed only has to be a plausible starting point; `config/skill.md` tells
downstream agents the file is theirs to edit.

Adding a template means deciding which tier it belongs to and saying so in
`config/skill.md`.

### Renovate for Role and Collection Tags

Every dependency bump runs through Renovate, not Dependabot, which has no Ansible
ecosystem. The design keeps Galaxy off both the install path and the update path:
downstream entries are pinned as git `type: git` collections and git `src` roles, and
Renovate resolves their tags from git. Bare Galaxy names carry no `version`, so
Renovate skips them; they have to be converted by hand, because mapping a Galaxy name
to its source repository needs Galaxy.

These things in `renovate/ansible.json` must not be removed:

- `managerFilePatterns` adds `roles.yml`. The `ansible-galaxy` manager's default
  pattern only matches `galaxy.yml` and `requirements.yml`, so without it every role
  pin downstream goes unseen.
- The `overrideDatasource: git-tags` rule. Renovate extracts a github.com `type: git`
  collection as `github-tags` but passes the full clone URL as `packageName`, which that
  datasource cannot resolve. It reports `no-result` at debug level, with no warning, and
  proposes nothing. `just renovate-test` fails if this rule goes missing; that failure
  was checked by deleting the rule.
- The `customManagers` entry for GitHub release URLs. The `ansible-galaxy` manager skips
  `type: url` collections as `unsupported`. It looks up releases, not tags, so a tag
  whose release failed is never proposed.
- `enabledManagers` (`ansible-galaxy`, `devbox`, `pep621`, `github-actions`,
  `custom.regex`). A repository that sets its own replaces this list, it does not extend
  it; `custom.regex` is here so that downstream `customManagers`, which do merge, work without that.
  `just update` overlaps `pep621` on purpose: it is the manual bulk path, Renovate
  the scheduled one.
- The devbox `latest` rule. The devbox manager reads `latest` as a version and
  proposes swapping it for a fixed one (`just@latest` → `0.11.2` as a "minor"), so
  `latest` entries are disabled and keep floating with `devbox.lock`.

### Renovate Owns GitHub Actions

Dependabot used to bump actions from a `.github/dependabot.yml` copied into every
consuming repository, so changing its behaviour meant changing each copy. The rules now
live in `renovate/ansible.json`, which the reusable `renovate.yml` reads from this
repository's default branch, so a merge here reaches every consumer on its next run. Only
the cron line in the installed `renovate.yml` stays per repository.

- Every action update, majors included, goes into one `Update github actions` PR, as
  Dependabot did. It is kept out of the `dependencies` group because GitHub rejects a
  push that touches `.github/workflows/` unless the token has workflow permission.
  Dependabot needed none. `RENOVATE_TOKEN` must be a classic PAT with the `workflow`
  scope, or a fine-grained PAT or App token with _Workflows: write_. The fallback
  `GITHUB_TOKEN` can never have it, so a repository without the secret gets no action
  updates.
- The `github-actions` manager also extracts `runs-on` images, containers, services, and
  tool versions such as `python-version`. Dependabot never touched those, and a rule
  disables them: they belong to the repository that owns the workflow. `renovate-version`
  must not be bumped apart from `RENOVATE_VERSION` either.
- Refs on `@master` get no update.
- `bumpVersions` applies, so in a collection an actions PR also raises the `galaxy.yml`
  patch version and passes `version-check`, which Dependabot PRs could not do.
- A consuming repository that sets its own `enabledManagers`, as `pokerops.rke2` does,
  must add `github-actions` to it, or nothing updates its actions.

`init` and `overwrite` delete a downstream `.github/dependabot.yml` only when its blob
hash is that of the one template ever shipped; a customised file is kept and reported.
Until that runs, both bots open PRs for the same lines.

`just renovate-test` covers the extraction, the disabled types, and the branch split. It
does not push, so it says nothing about the token.

### Releases Publish the Built Collection to GitHub

A git install of a collection only contains what is committed. Collections such as
`pokerops.rke2` gitignore the external roles listed in `roles.yml`, so a git pin
installs them without those roles. `release.yml` therefore attaches the tarball from
`just build`, which has the roles, to a GitHub release for the tag. Consumers install it
with `type: url`, and Galaxy is not involved.

- The `github` and `galaxy` jobs are independent, so either can fail without holding
  back the other.
- The `github` job must not declare `permissions`. Consumers call this workflow at
  `@master`, and GitHub rejects the entire run when a called job requests more than its
  caller grants, so a declared `contents: write` would also stop Galaxy publishing in
  every repository that still has the old `contents: read` template. Without it, only
  the `github` job fails there, with a message naming the missing permission.
- An artifact that is already published is never replaced.
- Roles get no GitHub release. A role is complete in git, so a git tag already installs
  all of it; the `github` job skips its steps when there is no `galaxy.yml`.
- The caller template is split for the permission alone: `release-collection.yml` grants
  `contents: write`, `release-role.yml` keeps `contents: read`. Keep them otherwise
  identical. A single `read` template would not do, because `just overwrite` would take
  the permission away from collections again.

### `requirements` Installs With `--force`, Never `--force-with-deps`

`--force-with-deps` re-resolves every transitive dependency from Galaxy, even one the
`ansible` package already bundles. That turns a fully git-pinned `requirements.yml`
back into a Galaxy dependency. PR #108 hit this: a git-pinned community.general pulls
in `community.library_inventory_filtering_v1`, and `build` failed with a 503 while
Galaxy was down. `--force` reinstalls everything listed and reuses dependencies that
are already present. A transitive dependency that is not bundled still reaches
Galaxy, and listing it as a git pin in the same file does not help: ansible-galaxy
looks up a `"*"` dependency on Galaxy unless the collection is already installed.
`deploy` keeps `--force-with-deps`, because installing the built collection with its
`galaxy.yml` dependencies is the point of that recipe.

The same one-flag fix went into the frozen `config/Makefile`. The `build (make)` CI
job still runs its `requirements` target, so leaving it would keep CI failing. It
adds no recipe.

### `ANSIBLE_GALAXY_DISABLE` Is Opt-In

`pokerops.rke2` cannot install without Galaxy under `--force`. Its own `galaxy.yml`,
and those of `nephelaiio.consul` and `nephelaiio.libvirt`, declare
`nephelaiio.plugins: "*"`. Git URLs cannot replace those keys, because galaxy-importer
splits every dependency name on `.` and rejects anything but `namespace.name` at
publish. Stripping the entries from `galaxy.yml` would work, but it would also stop
Galaxy users of those collections from getting their dependencies, permanently.

`REQUIREMENTS_NO_DEPS` is the deprecated name of this setting. The justfile uses it as
the default for `ANSIBLE_GALAXY_DISABLE`, so the new name wins when both are set.
Recipes read only the new one.

`ANSIBLE_GALAXY_DISABLE=true` makes `requirements` pass `--no-deps`, which installs
exactly what is listed and resolves nothing. It is off by default, so a repo that has
not converted to git pins keeps resolving through Galaxy; a converted repo sets it in
`devbox.json` `env` and lists its whole dependency closure. Every recipe that calls
`ansible-galaxy`, `ansible-lint` or `molecule` must honour it; `deploy` is the only
exception. A recipe that does not was the cause of every downstream issue here, so
check the whole justfile when adding one.

`publish` builds, then skips the Galaxy push and exits 0, for collections and roles
alike. Galaxy does not accept uploads while it is in limited functionality mode
(<https://forum.ansible.com/t/galaxy-ansible-com-is-in-limited-functionality-mode/47041>),
which failed the `galaxy` job of `release.yml` on every tag. The check lives in the
recipe, not the workflow, because the default comes from the consumer's `devbox.json`.

`release.yml` maps the caller's `ANSIBLE_GALAXY_DISABLE` repository or organization
variable into the environment of both jobs, so publishing can be switched without a
commit. The caller cannot do it: `env` is not passed to a reusable workflow, `vars` is.
Precedence is the GitHub variable, then `devbox.json`, then the justfile's `false`:

- Consumers write `${ANSIBLE_GALAXY_DISABLE:-true}` in `devbox.json`. A literal `true`
  there replaces the outer environment, so the variable has no effect and a tag that
  carries it is never published to Galaxy.
- Never give the mapping a default. It would always be set, and override `devbox.json`.
- An undefined variable arrives as an empty string, so the justfile treats empty as
  unset. Otherwise it would mask `REQUIREMENTS_NO_DEPS` and publish to Galaxy.

Molecule needs `prerun: false` and `dependency.options.no-deps: true`. Its prerun
(ansible-compat `prepare_environment`) installs `requirements.yml` itself with
`ansible-galaxy collection install --pre -r`, before and independently of the
dependency step, so `no-deps` alone still reached Galaxy. Prerun runs for
every subcommand, `destroy` and `reset` included. The `molecule` recipe applies both
settings through `config/molecule-no-deps.yml`, passed as `--base-config`, and every
molecule-calling recipe goes through that recipe. An explicit `--base-config`
replaces molecule's own lookup of `.config/molecule/config.yml`, so the recipe asks
molecule for that lookup (`molecule.shell.LOCAL_CONFIG`) and passes it first.
Order of precedence: repo base config, then the no-deps file, then the scenario's
`molecule.yml`. A scenario that sets `prerun: true` explicitly still wins. With
prerun off, the collection under test is only installed if `requirements.yml`
lists it as `type: dir`.

Checked in a copy of `tests/collection` whose `galaxy.yml` declares
`nephelaiio.plugins: "*"` (git-pinned in `requirements.yml`), with
`ANSIBLE_GALAXY_SERVER` unreachable, from an empty `.ansible`: `just test` and
`just local` fail with the flag off and pass with it on. A repo
`.config/molecule/config.yml` was still applied. The earlier per-scenario settings
were checked the same way in `tests/collection`, against a 503ing Galaxy. Always start
from an empty `.ansible`: a leftover install satisfies the `"*"` locally and makes the
broken configurations pass.

`lint` follows the same setting. ansible-lint prepares its own environment first
(ansible-compat `prepare_environment` again): it installs `requirements.yml` with
dependency resolution, then installs every `galaxy.yml` dependency one by one, and
either step reaches Galaxy for a `"*"` dependency on a collection the `ansible`
package does not bundle. pokerops.rke2's lint failed that way on a 503. With
`ANSIBLE_GALAXY_DISABLE=true`, `lint` installs `requirements.yml` and the collection
itself with `--no-deps`, then runs `ansible-lint --offline`. Offline mode skips that
preparation entirely, including the install of the collection under lint, which is
why `lint` installs it rather than relying on a `source: .` entry. Checked in
pokerops.rke2 against an unreachable Galaxy from an empty `.ansible`: the old recipe
fails on `nephelaiio.plugins`, the new one passes. `tests/collection` does not
reproduce it, because nothing it pins depends on an unbundled collection.

### Bundled Collections Stay on the Path

The plugin once ran a `scrub` recipe before every `molecule` command, and as part of
`clean`. It deleted every `ansible_collections` directory under the project `.venv`,
bundled ones included. It dated from before this repository existed, when collection
versions were not deterministic: runs sometimes picked up older collections left in a
Python environment by other projects. Three things now rule that out, each checked in
`pokerops.rke2`, the case where `scrub` actually deleted something:

- `ANSIBLE_HOME` is the project's `.ansible`, so `~/.ansible` is off the search path.
  On the machine checked it still held stale `amazon.aws` 11.4.0, and none of it was
  visible.
- The venv is per project, either the repo's `.venv` or the plugin virtenv, and
  pinned by `uv.lock`. None of the Nix store paths devbox puts on `PYTHONPATH`
  contains `ansible_collections`.
- A collection installed into `<project>/.ansible/collections` wins over the bundled
  copy. With a git-pinned `community.general` 14.0.1 installed next to the bundled
  14.1.0, `collection list` ranked the older one first, and `ansible-doc` loaded its
  filter from the project. ansible-compat only prepends project paths, its cache and
  `<project>/roles`, never a global one.

`scrub` had also become the nondeterministic part. With the bundled copies gone,
molecule's prerun installed every Galaxy-name entry at whatever version Galaxy served
that day, and a Galaxy-free repo with a `pyproject.toml` had to git-pin collections
that are already bundled. Only repos with their own `pyproject.toml` were affected:
elsewhere `VENV_DIR` pointed at a `.venv` that does not exist, and `scrub` deleted
nothing. The frozen `config/Makefile` keeps its own `scrub`.

### Renovate PRs Bump the Collection Release

`version-check` fails any collection PR that does not raise the `galaxy.yml` version,
and Renovate PRs are no exception. Here, the `version-update` job checks
`tests/collection/galaxy.yml` on every PR. So both the preset (root `galaxy.yml`,
downstream) and this repository's `renovate.json` (`tests/collection/galaxy.yml`) use
`bumpVersions`, which is still experimental in Renovate, to raise the patch version on
every branch. Renovate compares against the base branch, so a re-run does not bump
twice. When one Renovate PR merges, the others conflict on that line, and Renovate
rebases them onto the next version. This was verified against a local Gitea copy:
three PRs each took 0.1.31 → 0.1.32, a second run left them there, and `version-check`
passed on the branch.

`bumpVersions` replaced a `postUpgradeTasks` attempt, and the choice matters for two
reasons:

- Renovate does not run post-upgrade commands through a shell. It splits the command
  into argv, so `[ ... ] || { ...; }` executed `[` as a binary and failed with
  `missing ']'`.
- Commands need `allowedCommands` in the global config, and `RENOVATE_TOKEN` is an
  organization secret. Any allowlist pattern looser than an exact match would let
  every consuming repository's `renovate.json` run commands with that token.
  `bumpVersions` is plain repository config, so neither problem arises.

`just renovate-test` does not cover this. The `local` platform never writes branches,
so the bump is only observable on a real platform.

### One Minor/Patch PR, One PR per Major

The preset puts every minor and patch update, GitHub Actions aside, in a single
`dependencies` group titled `Update dependencies`. Each major update keeps its own PR,
titled `Update dependency <name> to v<major>`. The titles carry no prefix:
`semanticCommits: disabled` stops Renovate from adding `chore(deps):` in repositories
whose history looks like conventional commits. This was verified against a local Gitea
copy with the `ansible` lines downgraded and `kubernetes` held one major back. One
grouped PR carried devbox, python (all three `ansible` lines on their own lines) and the
test collection pins; a separate PR carried the `kubernetes` major. Each PR bumped
`galaxy.yml` once, and `uv.lock --check` passed for both.

### Devbox Pins Stop at the Root `devbox.json`

The root `devbox.json` pins exact versions so Renovate can bump them, and Renovate
regenerates `devbox.lock` in the same PR by running `devbox install`.
`devbox/molecule/plugin.json` deliberately stays on `@latest`. A pinned plugin reaches
every consuming repository through `include`, so each plugin bump rewrites every
consumer's committed `devbox.lock` on its next `devbox install`. `just build` then
fails with "Uncommitted build detected". This was reproduced with a simulated `just`
bump in `tests/role`. Pinning the plugin needs that dirty check, and lock refresh
downstream, solved first.

### The Python Split in `pyproject.toml`

`ansible` is pinned once per python line on purpose. Each line sits on the newest
`ansible` its python supports: 12.x on 3.11, 14.x on 3.12, 15.x on 3.13, according to
the `requires_python` metadata on PyPI. Renovate drops the `; python_full_version ...`
marker on extraction, so without help it proposes 15.x for every line. The
repository-local `renovate.json`, which is never shipped downstream, holds the split:

- `constraintsFiltering: strict` with `constraints.python: "3.11"` keeps any
  dependency on releases that still support the oldest python in `requires-python`.
- One rule per `ansible` line, keyed on its current major via `matchCurrentValue`,
  narrows that line to its own python. Constraints are single versions because strict
  filtering given a range such as `>=3.11,<3.14` rejects every release, including
  ones that support the whole range.
- A line matching none of the rules, such as after the split is re-cut to new
  majors, falls back to the 3.11 floor and is frozen rather than broken. Re-cutting
  the split means updating these rules and `tests/renovate/python/pyproject.toml`.
- With `uv.lock` present, every `ansible` line reports the first locked entry (12.x)
  as its current version. The newer lines then look like majors and would leave the
  preset's combined minor/patch `dependencies` group for PRs of their own, each
  rewriting `uv.lock`. So the whole split is pinned into that group with
  `separateMajorMinor: false`, a genuine major included.

Renovate rewrites `"ansible==14.0.0 ; python..."` as `"ansible==14.7.0; python..."`,
losing the space before `;`. This is cosmetic: `check-deps` passes, and the next
`just lock` restores the spacing.

The split, the grouping, and the `uv.lock` rewrite were verified end to end against a
local Gitea copy of this repository, where `uv lock --check` passed on the PR branch.
`just renovate-test` asserts that each line keeps its major and that `ansible-core`
stays on 2.19. Stripping the constraints makes it fail with 12 → 15.1.0, 14 → 15.1.0,
and `ansible-core` → 2.22.1.

`just renovate-test` runs the same `ghcr.io/renovatebot/renovate` image the scheduled
workflow uses, not `npx renovate@<version>`. An npx install pins Renovate itself but
resolves its dependency tree from npm on every run. On PR #112 that broke CI on an
unchanged Renovate: an AWS SDK release that was still being published required
`@aws-sdk/credential-provider-login@^3.973.3` four minutes before that version
existed. The image's tree is fixed when it is published. Docker is used when present,
otherwise Podman, and `CONTAINER_RUNTIME` overrides the choice. Both were verified
rootless against a read-only mount. The image runs as uid 12021, so the recipe sets
`safe.directory` through `GIT_CONFIG_*` for a repository it does not own.

It runs on Renovate's `local` platform, which needs two workarounds.
Renovate finds package files with `git ls-files`, so the recipe copies the fixture into
a throwaway repository and commits it; run in place, untracked files give "Found 0
package file(s)" and the recipe would pass having checked nothing. It also needs a
GitHub token: without one, github.com collections are skipped as
`github-token-required` before the override applies.

The `local` platform only looks up versions and never writes a branch, so the YAML
rewrite was checked separately: Renovate's `gitea` platform was run against a local
Gitea container, and the PR diff was reviewed.

`RENOVATE_VERSION` in the root justfile and `renovate-version` in
`.github/workflows/renovate.yml` must move together.

PRs opened with the fallback `GITHUB_TOKEN` do not trigger `pull_request` workflows, so
lint and molecule never run on them. Consuming repositories need a `RENOVATE_TOKEN`
secret (a PAT or GitHub App token) for gated PRs. The fallback also needs _Allow GitHub
Actions to create and approve pull requests_ enabled in the repository settings.

### Configuration Files

- `devbox.json` - Main devbox configuration, includes molecule plugin
- `devbox/molecule/plugin.json` - Molecule-specific devbox environment with Python, uv, just, and testing tools
- `.ansible-lint.yml` - Ansible-lint configuration
- `devbox/molecule/.yamllint` - YAML linting rules for this repository
- `devbox/molecule/config/.yamllint` - Default yamllint rules for consuming repositories
- `devbox/molecule/config/.ansible-lint.yml` - Default ansible-lint config for consuming repositories

Both defaults are rendered into the plugin virtenv and used by the `lint` target only
when the consuming repository defines none of its own. For ansible-lint the target
also passes `--project-dir`, because ansible-lint derives its project root from the
config file location — without it the root would land in the virtenv and file
discovery would collapse to a single lintable.

### Downstream Python Dependencies

`devbox/molecule/config/pyproject.toml` is both the virtenv fallback and the seed
copied by `just pyproject` into a consuming repository that needs
its own python package. Its `dev` group pulls this repository over git, so the pinned
toolchain in the root `pyproject.toml` reaches downstream transitively — a consuming
repo adds packages alongside that entry and never pins ansible/molecule/lint itself.

A root `pyproject.toml` downstream is supported: the justfile branches on it
(`UV_OPTION_PROJECT`) to point `uv` at the repository.

### The `just` Wrapper

`just` is wrapped by a real script, `devbox/molecule/config/bin/just`, rendered into
`{{.Virtenv}}/bin/just` and put ahead of the raw binary by the plugin's `PATH` entry.
It falls back to `$JUSTFILE` only when the repository has no root `justfile`.

It must stay a `PATH` executable rather than the shell alias it replaced. Devbox
sources its init hook — and therefore any alias — only on the outermost entry into the
environment; a `devbox run` nested inside `devbox shell` or another `devbox run`
carries `__DEVBOX_SKIP_INIT_HOOK_*` and skips it. In those paths bare `just` reached
the raw binary, which searches _parent_ directories: a consuming repo failed with "no
justfile found", and a repo nested under another one silently ran the ancestor's
justfile instead. Environment `PATH` has no such gap.

Two invariants the wrapper encodes:

- `--working-directory .` must accompany `--justfile`. Without it just runs recipes
  from the justfile's own directory, putting every relative path — `yamllint .`,
  ansible-lint's discovery root — inside the virtenv, where `lint` passes having
  examined almost nothing.
- Never export `JUST_JUSTFILE` to reach the plugin copy. It _outranks_ a repository's
  own `justfile` instead of yielding to it, so it silently disables the override
  documented below. The wrapper only honours it when something else set it.

### Editing `config/` Requires a Forced Re-Render

Files under `devbox/molecule/config/` are `create_files` **sources**. What runs is the
rendered copy in `.devbox/virtenv/molecule/`, and devbox keys re-rendering off the
config hash in `.devbox/state.json` — **not** off the content of the source files.
Editing `config/justfile` or `config/Makefile` and re-running `devbox install` leaves
the old rendered copy in place, and deleting the rendered file does not bring it back.

So testing an edit against a consumer project requires:

```bash
cd tests/collection                       # or tests/role
rm -f .devbox/state.json && devbox install
```

Verify the rendered copy actually changed before trusting a result. Testing a `config/`
edit without this step exercises the previous version and reports it as the new one —
and for a destructive recipe that means running the old command believing it is the
fixed one.

Rendering is Go `text/template`, so a GitHub Actions expression in a workflow template
must be escaped as `{{ "${{ matrix.scenario }}" }}`. An unescaped one fails with
`function "matrix" not defined` — and `devbox install` prints that and still **exits
0**, leaving the stale rendered copy behind. On a fresh checkout there is no stale copy,
so the file is simply absent and `_install-actions` installs nothing for that prefix,
also without failing. Read the render output after touching a template that contains
`${{ ... }}`; the exit code will not tell you.

Re-rendering only _writes_ files; it never prunes. Deleting a `create_files` entry
leaves its rendered copy in `.devbox/virtenv/molecule/` even after
`rm .devbox/state.json && devbox install`, and because `_install-actions` globs by
prefix, that orphan keeps installing downstream as though
the template still existed. Removing a template means deleting the rendered file too:

```bash
find . -name "action_all_<name>.yml" -delete   # or rm -rf .devbox/virtenv/molecule
```

### Project-Scoped Ansible Content

The plugin sets `ANSIBLE_HOME` to `$DEVBOX_PROJECT_ROOT/.ansible`, which relocates both
`COLLECTIONS_PATHS` and `DEFAULT_ROLES_PATH` into the project. `~/.ansible` leaves the
search path entirely rather than being deprioritized — it had been _winning_ over the
venv's own bundled collections, so a stale global `community.general` shadowed the
pinned one and `lint` ran against versions nobody selected.

`clean` therefore removes `${ANSIBLE_HOME}/{collections,roles}` and never touches
machine-global state, which matters because it is a dependency of `requirements`,
`build`, `publish`, `destroy`, `cleanup`, and `reset`. Write the braces unquoted —
`"${DIR}/{collections,roles}"` is a literal path that never exists, which is exactly
how this recipe silently did nothing for as long as it did.

`.ansible/` is already gitignored, and `lint` already passes `--exclude ".ansible/*"`.
A consuming repo whose CI caches `~/.ansible` must move that cache key to
`<project>/.ansible`.

### Downstream Wrapper Overrides

A consuming repository may keep its own root `justfile` as long as it re-imports the
plugin copy, whose rendered path is stable at `.devbox/virtenv/molecule/justfile`:

```just
import? '.devbox/virtenv/molecule/justfile'
```

Only the optional forms are safe — a plain `import` fails to parse before
`devbox install` has materialized the virtenv. Import paths cannot interpolate
`$JUSTFILE`/`$VIRTENV`, so the literal path is load-bearing: renaming the plugin in
`devbox/molecule/plugin.json` breaks every downstream import.

`config/justfile` declares `set shell` and `set export`, and just rejects a setting
redeclared by an importing file. Adding a setting there is therefore a breaking change
for any consuming repo whose root justfile already declares it.

### Make Deprecation

`make` is deprecated across this repository and every consuming repository. `just` is
the only supported entry point.

What still exists, and why: `config/Makefile`, the `gnumake` package, and the
`alias make=` line in `plugin.json` remain so that unmigrated consuming repositories
keep working. They are frozen — **new recipes go into `config/justfile` only**, and
`config/Makefile` is no longer kept in sync with it.

Every call site in this repository is on `just`: the reusable workflows, the generated
workflow templates in `config/`, the `run` default in `action.yml`, and the plugin's
`init` devbox script. Do not reintroduce a `make` invocation anywhere, including in
documentation.

`config/skill.md` instructs agents working in a consuming repository to migrate that
repository off `make` before doing anything else. Since `.github/workflows/` files are
generated here, a downstream migration needs `just overwrite` to pick up the templates
rather than hand-editing.

### Key Dependencies

- **Ansible 11.5.0+** - Core automation framework
- **Molecule 25.4.0+** - Testing framework for Ansible roles/collections
- **Python 3.13** - Runtime environment
- **uv** - Fast Python package manager

The workflows expect consuming repositories to have a `galaxy.yml` file for collection metadata and building.
