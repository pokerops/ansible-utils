---
name: pokerops-ansible
description: >-
  Lint, molecule-test, build, and release a PokerOps Ansible collection or role through
  the devbox just wrappers. Load before running any lint, test, molecule, build,
  publish, or dependency command, and before editing galaxy.yml, meta/runtime.yml,
  requirements.yml, molecule scenarios, or .github/workflows, in any repo whose
  devbox.json includes pokerops/ansible-utils.
---

# PokerOps Ansible collection & role workflow

This file is installed by the `pokerops/ansible-utils` devbox plugin and is gitignored.
Do not edit it here — it is overwritten on every `just init`. Upstream source:
`devbox/molecule/config/skill.md` in `pokerops/ansible-utils`.

## Orient once, then stop guessing

| Marker          | Repo type  | Molecule scenarios live in        |
| --------------- | ---------- | --------------------------------- |
| `galaxy.yml`    | collection | `extensions/molecule/<scenario>/` |
| `meta/main.yml` | role       | `molecule/<scenario>/`            |

`just debug` prints every path the wrapper resolved (galaxy file, meta file,
requirements, role dir, venv, uv invocation). Run it once up front instead of
inferring paths from the tree; it is instant and authoritative.

`just --list`, or reading `$JUSTFILE`, is the authoritative target list. Read it rather
than guessing a target name and eating a failed run.

## How the toolchain is wired

`just` and `uv` fall back to plugin-owned files under `$VIRTENV` whenever the repo has
none of its own:

- recipes — `$JUSTFILE`
- python deps — `$PYPROJECT/pyproject.toml`, installed into `.venv/` by `uv`
- yamllint config — `$VIRTENV/.yamllint`, used unless the repo has its own `.yamllint`

`just` is a real wrapper script at `$VIRTENV/bin/just`, placed ahead of the raw binary
on `PATH`, so the fallback holds in every invocation path — `devbox shell`,
`devbox run`, nested `devbox run`, CI and scripts alike. `uv` is still a shell alias
and therefore only wrapped inside `devbox shell`; the recipes never rely on it, because
they pass `--project`/`--directory` themselves.

Two consequences that cost real time when missed:

1. **Everything runs inside the devbox environment.** From outside, use
   `devbox run -- just <target>`. Bare `molecule`, `ansible-lint`, `yamllint`, and
   `ansible-playbook` are not on `PATH` and will not resolve the right config.
2. **A root `justfile` must re-import the plugin's.** The wrapper falls back to the
   plugin copy _only_ while that file is absent, so a _standalone_ root justfile
   silently drops every target below. One that imports keeps them all — see
   [Extending the wrappers](#extending-the-wrappers).

Never export `JUST_JUSTFILE` to force the plugin copy. It outranks the repo's own
`justfile` rather than falling back to it, so it silently disables every root-justfile
override.

Ansible content is scoped to the repo too: `ANSIBLE_HOME` is `<repo>/.ansible`, so
`ansible-galaxy` installs and every collection lookup stay inside this project.
`~/.ansible` is out of the search path entirely — do not expect anything installed
there to be visible, and do not install there to make something visible here.

A root `pyproject.toml` is **not** covered by that rule and is not a workaround. The
fallback is per-file, and the justfile already branches on this one
(`UV_OPTION_PROJECT`) to point `uv` at the repo instead of the
virtenv. Creating one leaves every target working. See
[Adding a python dependency](#adding-a-python-dependency) — never turn down a package
on the grounds that it would require a root `pyproject.toml`.

### `make` is deprecated — migrate the repo on sight

A `$MAKEFILE` and a `make` alias still exist so unmigrated repos keep working. They
receive no new recipes and will be removed. Never write or document a new `make`
invocation.

If this repo still uses `make` anywhere, **migrate it before doing the work you came
for**, then carry on:

1. `grep -rn 'make ' .github/ *.md Makefile 2>/dev/null` to find every call site.
2. Rewrite each as the identical `just` recipe — the names match one-for-one, so
   `make install requirements test` becomes `just install requirements test`.
3. A root `Makefile` becomes a root `justfile` — see
   [Extending the wrappers](#extending-the-wrappers). Delete the `Makefile`; leaving
   both means the `make` alias keeps resolving to it.
4. Workflow files split two ways — see
   [CI workflows](#ci-workflows-generated-vs-repo-owned). The generated ones (`lint`,
   `build`, `version`, `release`) are fixed by `just overwrite`, **not `just init`**:
   `init` only fills in files that are missing, so it leaves a `make`-based workflow in
   place untouched. A repo-owned one — `molecule.yml` and its siblings — is a hand
   edit: rewrite its `run:` line and leave the rest of the job alone. `overwrite` would
   reset its matrix and everything else the repo has put there.

Mention the migration in your summary; it is a real change to the repo, not cleanup to
perform silently.

### `.github/dependabot.yml` — remove on sight

Renovate updates GitHub Actions now. Older plugin versions installed a
`.github/dependabot.yml` for that, and while it remains both bots open PRs for the same
lines. If this repo has one, run `just init` **before doing the work you came for**: it
installs `renovate.yml` if that is missing and deletes the old file if it is unmodified.
Then check for a root `renovate.json` with its own `enabledManagers`: that list replaces
the preset's, so add `github-actions` to it or nothing updates the actions.

`init` keeps a customised file and says so. Remove its `github-actions` entry by hand, and
the whole file if nothing else is left in `updates`. Never add Dependabot back for
actions. Mention the removal in your summary.

### Release workflow permission — fix on sight

**Collections only.** Skip this section if the repo has no `galaxy.yml`: a role gets no
GitHub release, so its `release.yml` keeps `contents: read`.

In a collection, `.github/workflows/release.yml` must grant `contents: write`, or pushing a version tag
fails to create the GitHub release that carries the built collection. Copies installed
by older plugin versions grant `contents: read`.

If the collection's `release.yml` calls
`pokerops/ansible-utils/.github/workflows/release.yml@master` and still says
`contents: read`, **change that one line to `contents: write` before doing the work you
came for**, then carry on:

```yaml
permissions:
  contents: write
```

Edit the line by hand. This is the one permitted edit to a generated workflow, and it
matches the current collection template, so `just overwrite` will not undo it. Do not run
`just overwrite` for this: it also replaces every other workflow it has a template for,
including any this repo has customised. Leave the permissions of other workflows alone.

Mention the change in your summary; it widens what the release token can do.

## Targets

| Target                                                                            | Does                                                                                                    | Cost                    |
| --------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------- | ----------------------- |
| `just debug`                                                                      | print resolved paths                                                                                    | free                    |
| `just sync` (`install`)                                                           | `uv sync --only-dev` into `.venv/`                                                                      | seconds after first run |
| `just pyproject`                                                                  | seed a repo-local `pyproject.toml`, then sync                                                           | seconds                 |
| `just lint`                                                                       | yamllint over the repo, then ansible-lint if `galaxy.yml` or `meta/main.yml` exists                     | seconds                 |
| `just requirements`                                                               | wipe `$ANSIBLE_HOME/{collections,roles}`, reinstall from `requirements.yml` / `roles.yml`               | slow, network           |
| `just create` / `converge` / `verify` / `idempotence` / `side-effect` / `destroy` | one molecule step                                                                                       | varies by driver        |
| `just test`                                                                       | full molecule sequence for the scenario                                                                 | slowest                 |
| `just login`                                                                      | shell into a running molecule instance                                                                  | —                       |
| `just molecule <cmd> [args]`                                                      | escape hatch for any molecule subcommand                                                                | —                       |
| `just build`                                                                      | `requirements`, then `ansible-galaxy collection build`                                                  | slow                    |
| `just init`                                                                       | install _missing_ `.github/workflows/*`; drop old `dependabot.yml`; refresh `.claude/skills/*`          | free                    |
| `just overwrite`                                                                  | same, but replace files that already exist — **including a customised `molecule.yml`**                  | free                    |
| `just version-check`                                                              | compare `galaxy.yml` version against the PR base                                                        | free                    |

## Working efficiently

- **Lint before you test.** `just lint` takes seconds and catches most of what fails
  CI; molecule takes minutes. Never open a molecule run to find a YAML typo.
- **Iterate on a live instance, do not re-run `just test`.** `just create` once, then
  `just converge` after each edit, `just verify` to check assertions, and
  `just destroy` when finished. `just test` re-runs the whole sequence including
  dependency resolution, and is for a final check or CI parity only.
- **Use `just idempotence`** for the real second-run check instead of eyeballing a
  repeated converge.
- **Leave `$ANSIBLE_HOME` alone unless requirements changed.** `just requirements`,
  `just clean`, `just destroy`, `just cleanup`, and `just reset` all delete
  `$ANSIBLE_HOME/collections` and `$ANSIBLE_HOME/roles`, forcing a full re-download.
  Only run `just requirements` after `requirements.yml` or `roles.yml` actually
  changed. The cost is confined to this repo — see below — but it is still minutes.
- **Select a scenario through the environment, not by editing files:**
  `MOLECULE_SCENARIO=<name> just converge`.
- **Add dependencies with `just pyproject` then `uv add --group dev <pkg>`** — see
  below. Never `pip install`, never hand-build a venv, never edit `.venv/`.
- **Check who owns a workflow file before editing it.** Some of
  `.github/workflows/` is generated upstream and must not be patched here; the molecule
  workflows are this repo's own and are meant to be edited. See
  [CI workflows](#ci-workflows-generated-vs-repo-owned) — guessing wrong either wastes
  an edit that `just overwrite` erases, or sends a repo-specific test matrix upstream.

## Adding a python dependency

Repository-specific packages — `bcrypt` for a molecule assertion, `netaddr` for a filter
plugin — are declared in a **repository-local `pyproject.toml`**. Create one; that is the
supported path, and it is the only place such a dependency can survive.

The trap is the reverse of how it looks. While the repo has no root `pyproject.toml` the
`uv` alias carries `--directory $PYPROJECT`, so a bare `uv add` edits the plugin's copy
inside the virtenv: the package is never committed, and devbox regenerates the file out
from under it on the next shell.

```bash
just pyproject             # seeds pyproject.toml from the plugin defaults, then syncs
uv add --group dev bcrypt  # now edits the repository's own file
```

`just pyproject` is a no-op when the file already exists. Run it as its own `just`
invocation — a single run resolves the uv project once, up front.

The seeded file carries the one entry that matters:

```toml
[dependency-groups]
dev = ["pokerops-ansible-utils@git+https://github.com/pokerops/ansible-utils@master"]
```

Every pinned tool — ansible, molecule, ansible-lint, yamllint, boto3, docker — resolves
transitively through that entry, at the versions CI uses. Add packages alongside it.
Never drop it, and never pin those tools locally; a local pin is how a repo drifts off
the shared toolchain.

`uv sync` writes a root `uv.lock`. Commit it, along with `pyproject.toml` — `just build`
refuses a dirty tree.

## CI workflows: generated vs. repo-owned

`.github/workflows/` mixes files this plugin owns with files the repository owns. The
job body tells them apart, not the filename:

| Job body                                                                    | Owner     | Editing it  |
| --------------------------------------------------------------------------- | --------- | ----------- |
| one `uses: pokerops/ansible-utils/.github/workflows/<name>.yml@master` line | upstream  | never       |
| `runs-on:` + `steps:` calling `uses: pokerops/ansible-utils@master`         | this repo | edit freely |

**Generated — `lint.yml`, `build.yml`, `version.yml`, `release.yml`, and
`renovate.yml`.** Each is a thin caller of a reusable workflow, so the
behaviour is not in this repo to change: a local edit fixes nothing real and is erased
by the next `just overwrite`. Change these in `pokerops/ansible-utils` instead. The one
exception is the [`release.yml` permission](#release-workflow-permission--fix-on-sight).
The schedule aside, what `renovate.yml` updates and how it groups PRs is a preset in
`pokerops/ansible-utils`, so a change there reaches every repo without touching this one.
It raises one weekly `Update github actions` PR, majors included, for every
version-tagged action in this repo's workflows. Refs on `@master` are left alone, and so
are `runs-on` images, service containers, and tool versions.
It also raises weekly role and collection tag PRs — see
[Role and collection dependencies](#role-and-collection-dependencies) — plus PRs for
devbox packages pinned to a version in `devbox.json` and for `==` pins in a
repository-local `pyproject.toml`. A devbox package left on `latest` is not touched;
it floats with `devbox.lock` as before. The `pokerops-ansible-utils` git entry is never
bumped. Renovate does not see python markers (`; python_full_version ...`); if this
repo pins one package once per python version, hold each line in a repository-local
`renovate.json` the way `pokerops/ansible-utils` does in its own.

**Repo-owned — `molecule.yml`, plus any further molecule workflow this repo adds.**
`just init` seeds a _role_ repo's `molecule.yml` with a one-scenario matrix; a
_collection_ gets no molecule workflow at all and writes its own. The seed is a
starting point, and growing away from it is the normal outcome, not drift to correct:
which scenarios exist, which of them are shared, what they need to run on, and what has
to happen after the test are things only this repository knows. Edit it directly and
commit it:

- the `scenario` matrix — every scenario CI should run, which is rarely just `default`
- an image matrix, threaded through `just --set MOLECULE_DOCKER_IMAGE` /
  `MOLECULE_DOCKER_COMMAND` / `MOLECULE_KVM_IMAGE` / `UBUNTU_RELEASE`
- `runs-on:` — a KVM scenario needs a libvirt runner, not `ubuntu-latest`
- `max-parallel`, `paths` / `paths-ignore`, job `env:`, secrets
- steps after the test step — log and artifact upload, cleanup
- a split into one workflow per scenario or scenario group, when their runners,
  secrets, or triggers differ

What must survive every edit is the step itself — `uses: pokerops/ansible-utils@master`
running a `just` command through `run:`. That step is what enters devbox; everything a
scenario needs is passed on its `run:` line or in the job `env:`:

```yaml
run: just --set MOLECULE_SCENARIO {{ "${{ matrix.scenario }}" }} test
```

**`just overwrite` ignores this split.** It replaces every workflow it has a template
for, repo-owned ones included, so it resets a real molecule workflow to the one-scenario
seed. Default to `just init`, which only fills in what is missing. When a generated
workflow genuinely changed upstream and `overwrite` is the way to pick it up, run it and
then restore the repo-owned files from git:

```bash
just overwrite
git diff --stat .github/                       # see what it flattened
git checkout -- .github/workflows/molecule.yml # molecule back; keep the generated updates
```

## Role and collection dependencies

Pin every role and collection to a **git tag**, never a bare Galaxy name. Galaxy is not
a dependable source of truth: a Galaxy outage stops a Galaxy-name entry from installing,
and Renovate has no `version` on it to update. A git pin both installs and updates from
the upstream repository:

```yaml
# requirements.yml
collections:
  - name: https://github.com/nephelaiio/ansible-collection-plugins.git
    type: git
    version: 0.1.7
# roles.yml
roles:
  - name: update
    src: https://github.com/robertdebock/ansible-role-update.git
    version: 3.7.0
```

**Exception: a collection that ships external roles.** When upstream has a `roles.yml` and
gitignores those roles, as `pokerops.rke2` does, a git pin installs without them and
fails at run time with a missing role. Pin the tarball attached to its GitHub release
instead, which includes them. It takes no `version:`; Renovate updates the URL:

```yaml
# requirements.yml
collections:
  - name: https://github.com/<owner>/<repo>/releases/download/<version>/<namespace>-<name>-<version>.tar.gz
    type: url
```

The upstream release must exist: check with `gh release view <version> -R <owner>/<repo>`.
This repo publishes the same artifact when a version tag is pushed, provided its
`release.yml` grants `contents: write` — see
[Release workflow permission](#release-workflow-permission--fix-on-sight).

Use the tag exactly as upstream spells it, `v` prefix included. The scheduled
`renovate.yml` workflow bumps these `version:` fields in `requirements.yml`,
`roles.yml`, and `galaxy.yml`. Minor and patch bumps from every ecosystem (roles and
collections, devbox, python; not GitHub Actions) arrive together as
one `Update dependencies` PR, and each
major bump gets a PR of its own, `Update dependency <name> to v<major>`. It skips
bare Galaxy names and `"*"` constraints, so a dependency left in that form is not
updated at all. To trigger a run right away, use the workflow's _Run workflow_ button.
Every Renovate PR in a collection repo also raises the patch version in `galaxy.yml`,
so it passes the `version-check` gate as is. Do not bump it a second time by hand.

Collections that ship in the pinned `ansible` pip package (`community.general`,
`ansible.posix`, `kubernetes.core`, …) are already on the path through the
toolchain. Add them to `requirements.yml` only when this repo needs a newer version
than the bundled one, and then as a git pin. A git pin installed into the project
always wins over the bundled copy: `ANSIBLE_HOME` puts `<repo>/.ansible/collections`
ahead of the venv on the search path.

`just requirements` installs with `--force`, which reuses dependencies already on the
path. A `"*"` dependency on a collection the `ansible` package does **not** bundle is
still looked up on Galaxy, even when this same file git-pins it. That dependency may be
declared in this repo's `galaxy.yml` or in an upstream collection's. Keep `galaxy.yml`
dependencies as `namespace.name` regardless, because Galaxy's importer rejects any
other key at publish. To install such a repo without Galaxy:

- Set `ANSIBLE_GALAXY_DISABLE` to `${ANSIBLE_GALAXY_DISABLE:-true}` in the `env` of
  `devbox.json`. `just requirements` then passes `--no-deps` and installs exactly what is
  listed. Do not write a literal `true`: devbox lets it replace the outer environment, so
  neither a shell nor the release workflow can override it. Change it when you find it.
  `REQUIREMENTS_NO_DEPS` is the deprecated name of the same setting. It still works
  when the new one is unset; rename it when you find it.
- Every other recipe follows the same setting, so nothing else needs configuring:
  - Every molecule recipe (`test`, `converge`, `destroy`, `reset`, `login`,
    `just molecule ...`) passes a base config that sets `prerun: false` and
    `dependency.options.no-deps: true`. The repo's own `.config/molecule/config.yml`
    is still loaded, and each scenario's `molecule.yml` still merges last. Remove
    any per-scenario copies of those two settings, because they are now redundant.
    Never set `prerun: true` in a scenario of a Galaxy-free repo.
  - `just lint` installs the listed collections and the collection itself with
    `--no-deps`, then runs `ansible-lint --offline`.
  - `just local` installs the collection with `--no-deps`.
  - `just publish` still builds, then skips the push to Galaxy and succeeds, so a
    version tag produces only the GitHub release. To resume publishing without a commit,
    set the GitHub repository or organization variable `ANSIBLE_GALAXY_DISABLE` to
    `false`; the release workflow reads it, other workflows do not. A tag whose
    `devbox.json` has a literal `true` ignores the variable and stays off Galaxy.
  - `just deploy` still resolves dependencies, and reaches Galaxy by design.
- With prerun off, nothing installs the collection under test for molecule. List it
  in `requirements.yml` as `source: .` with `type: dir`.
- List every collection the repo needs as a git or release pin, transitive ones included.
  Nothing is resolved for you any more, so a missing entry surfaces as an unknown
  module or filter at run time, not at install.

## Extending the wrappers

Repo-specific recipes are fine, and a root `justfile` is where they go. The requirement
is that it re-import the plugin's, because the wrapper fallback stops the moment that
file exists.

```just
import? '.devbox/virtenv/molecule/justfile'

my-recipe:
    @echo repo-specific
```

Details that bite:

- **Use the optional forms — `import?` and `-include`.** A plain `import` is a hard
  parse error whenever `.devbox/virtenv/` is absent (fresh clone, or any step running
  before `devbox install`), and that kills every recipe, not just the plugin's.
- **The path must be a literal.** Imports resolve before variables exist, so
  `import '$JUSTFILE'` fails; hardcode `.devbox/virtenv/molecule/justfile`.
- **Name the file exactly `justfile`.** The wrapper tests `[ -f justfile ]`, so a
  `Justfile` leaves it pointing at the virtenv copy and the repo's file is never
  read.
- **Do not repeat the plugin's settings.** The imported justfile already declares
  `set shell := ["bash", "-cu"]` and `set export := true`, and a root file repeating
  either is a hard error — "setting `shell` first set on line 3 is redefined". Opening
  a root justfile with `set shell` is the natural thing to write and the first thing
  that breaks; omit it and inherit both.
- **Reusing a plugin recipe name is a hard error** — "recipe `lint` ... is redefined".
  To override one on purpose, add `set allow-duplicate-recipes := true` at the top of
  the root justfile; the root definition then wins over the imported one.
- Recipes that are not repo-specific still belong upstream in `pokerops/ansible-utils`,
  so every consuming repo gets them.

## Rules that fail CI when broken

- **Collections must bump `version:` in `galaxy.yml` on every PR.** The `version`
  workflow compares against the base commit and requires a strictly greater semver
  `X.Y.Z`. Bump it as part of the change, not as an afterthought. It does not run at
  all on a PR that only touches `.github/**` or markdown files, so CI-only and
  docs-only changes need no bump.
- **Collections need `meta/runtime.yml` with a `requires_ansible` key** — `just lint`
  fails without it.
- **`just build` refuses to run on a dirty tree.** Commit first, or it exits with
  "Uncommitted build detected".
- yamllint runs with `line-length: max 160`, implicit and explicit octal values
  forbidden, and `truthy` disabled. Match that when writing YAML.

## Do not run these unprompted

`just publish` (pushes to Ansible Galaxy, needs `GALAXY_API_KEY`, skipped when
`ANSIBLE_GALAXY_DISABLE=true`), `just deploy` and
`just local` (overwrite the user's globally installed collections), `just clean` and
`just reset` (discard this repo's ansible cache, forcing a slow re-download).

## Environment knobs

`MOLECULE_SCENARIO` (default `default`), `MOLECULE_LOGDIR`, `MOLECULE_DOCKER_IMAGE`,
`MOLECULE_DOCKER_COMMAND`, `MOLECULE_KVM_IMAGE`, `UBUNTU_RELEASE` (default `noble`),
`GALAXY_PATH` (default `galaxy.yml`), `GALAXY_API_KEY`, `DEVBOX_PROJECT_ROOT`,
`BASE_SHA` / `HEAD_SHA` for `version-check`, `ANSIBLE_GALAXY_DISABLE` (default `false`;
`true` installs collections with `--no-deps` and skips publishing to Galaxy, see above).
