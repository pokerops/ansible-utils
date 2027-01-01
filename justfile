set shell := ["bash", "-cu"]

GIT_REPO := env_var_or_default(
  "GIT_REPO",
  `git config --get remote.origin.url | sed -E 's#^git@github.com:##; s#\.git$##'`)
GIT_BRANCH := env_var_or_default(
  "GIT_BRANCH",
  `printenv GIT_BRANCH 2>/dev/null || git rev-parse --abbrev-ref HEAD`)

# Dependency names, one per line, environment markers and specifiers stripped
MAIN_DEPS := `tomlq -r '.project.dependencies[]' pyproject.toml | \
    grep -v '^git+' | \
    sed -E 's/[[:space:]]*;.*$//' | \
    sed -E 's/[<>=~!@].*$//' | \
    sed -E 's/[[:space:]]+$//' | \
    sort -u`
# Dependency specs pinned to minor version, one per line, markers preserved
PINNED_DEPS := `tomlq -r '.project.dependencies[]' pyproject.toml | \
    grep -v '^git+' | \
    sed -E 's/^([A-Za-z0-9._-]+)[<>=~!]=([0-9]+\.[0-9]+)[^ ;]*/\1~=\2/'`

# Entries may carry environment markers, which contain spaces, so they are always
# handed to uv NUL delimited; word splitting would break them apart
NUL_SPLIT := "tr '\\n' '\\0' | xargs -0 -r"

# Update all dependencies to latest versions
upgrade-deps:
    @echo "Updating dependencies to latest versions..."
    uv sync --upgrade
    uv lock --upgrade || true
    printf '%s\n' "{{MAIN_DEPS}}" | {{NUL_SPLIT}} uv remove || true
    printf '%s\n' "{{MAIN_DEPS}}" | {{NUL_SPLIT}} uv add

update-deps:
    @printf '%s\n' "{{PINNED_DEPS}}"
    @echo "Updating dependencies to latest versions..."
    printf '%s\n' "{{MAIN_DEPS}}" | {{NUL_SPLIT}} uv remove || true
    printf '%s\n' "{{PINNED_DEPS}}" | {{NUL_SPLIT}} uv add
    uv lock --upgrade || true

# Check for unpinned dependencies
check-deps:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "Checking for unpinned dependencies..."
    UNPINNED_DEPS=$(tomlq -r '.project.dependencies[]' pyproject.toml | \
        grep -v '^git+' | \
        grep -v '==' || true)
    if [ -n "${UNPINNED_DEPS}" ]; then
        echo "The following dependencies are unpinned:"
        echo "${UNPINNED_DEPS}"
        exit 1
    fi

# Regenerate the lock file
lock:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "Updating dependencies to latest versions..."
    DEPS_REGEX=$(printf '%s\n' "{{MAIN_DEPS}}" | paste -sd'|' -)
    echo "$DEPS_REGEX"
    VERSIONS=$(uv export --format requirements-txt --no-hashes | grep -E "^($DEPS_REGEX)==" | sort)
    if [ -n "$VERSIONS" ]; then
        echo "Found versions:"
        echo "$VERSIONS"
        echo ""
        echo "Updating pyproject.toml ..."
        VERSIONS_JSON=$(echo "$VERSIONS" | jq -R . | jq -s .)
        tomlq -t -i --argjson deps "$VERSIONS_JSON" '.project.dependencies = $deps' pyproject.toml
        echo "pyproject.toml updated successfully"
    else
        echo "No versions found to update"
    fi

update: update-deps lock
upgrade: upgrade-deps lock

# Update workflow config files to use current branch
configure:
    sed -i.bak \
        -e 's#"\(pokerops-ansible-utils@git+https://github.com\).*#"\1/{{GIT_REPO}}@{{GIT_BRANCH}}"#' \
        devbox/molecule/config/pyproject.toml
    rm -f devbox/molecule/config/pyproject.toml.bak

actionlint:
  actionlint

# Keep in step with renovate-version in .github/workflows/renovate.yml
RENOVATE_VERSION := "45.32.4"
# The image the scheduled workflow runs; unlike an npx install, its dependency tree is
# fixed at publish time, so an upstream npm release cannot break the test
RENOVATE_IMAGE := "ghcr.io/renovatebot/renovate:" + RENOVATE_VERSION
# docker when installed, else podman; either works rootless against a read-only mount
CONTAINER_RUNTIME := env_var_or_default("CONTAINER_RUNTIME", `command -v docker >/dev/null 2>&1 && echo docker || echo podman`)

# Dry-run renovate against tests/renovate; fail unless every stale pin resolves an update
# that respects the python split
renovate-test:
    #!/usr/bin/env bash
    set -euo pipefail
    # github.com collections are skipped as github-token-required without a token,
    # before the preset's git-tags override gets a chance to apply
    export GITHUB_COM_TOKEN="${GITHUB_COM_TOKEN:-${GH_TOKEN:-$(gh auth token)}}"
    WORKDIR=$(mktemp -d)
    trap 'rm -rf "${WORKDIR}"' EXIT
    # Renovate lists package files with git ls-files, so the fixture has to be
    # committed in a repository of its own; untracked files are invisible to it.
    # This repository's renovate.json rides along so the python split rules apply.
    mkdir -p "${WORKDIR}/repo"
    cp -a tests/renovate/. "${WORKDIR}/repo/"
    cp renovate.json "${WORKDIR}/repo/"
    git -C "${WORKDIR}/repo" init -q
    git -C "${WORKDIR}/repo" add -A
    git -C "${WORKDIR}/repo" -c user.name=renovate-test -c user.email=renovate-test@localhost commit -qm fixture
    # The image runs as its own uid, so git must be told to trust a repository owned by
    # another user; GIT_CONFIG_* sets that without touching any config file
    if ! {{CONTAINER_RUNTIME}} run --rm \
        --volume "${WORKDIR}/repo:/usr/src/app:ro" \
        --volume "{{justfile_directory()}}/renovate/ansible.json:/config/ansible.json:ro" \
        --env RENOVATE_CONFIG_FILE=/config/ansible.json \
        --env GITHUB_COM_TOKEN \
        --env LOG_LEVEL=debug --env LOG_FORMAT=json \
        --env GIT_CONFIG_COUNT=1 --env GIT_CONFIG_KEY_0=safe.directory --env 'GIT_CONFIG_VALUE_0=*' \
        "{{RENOVATE_IMAGE}}" \
        --platform=local --dry-run=lookup --onboarding=false --require-config=optional \
        > "${WORKDIR}/renovate.log" 2>&1; then
        tail -n 50 "${WORKDIR}/renovate.log"
        exit 1
    fi
    # One row per pinned dependency; dir collections, url collections as the ansible-galaxy
    # manager sees them (the regex manager reports those), devbox "latest" and
    # requires-python are skipped by design and must stay out of the count, and so are
    # actions on a branch ref; runners, services, and tool versions in a workflow are
    # disabled by the preset, and would break the count if that rule went missing
    RESULTS=$(grep '^{' "${WORKDIR}/renovate.log" | jq -r '
        select(.msg == "packageFiles with updates")
        | .config | to_entries[] | .key as $manager
        | .value[] | .packageFile as $file
        | .deps[]
        | select(.skipReason != "unsupported" and .skipReason != "disabled")
        | select(($manager == "github-actions" and .currentValue == "master") | not)
        | [$manager, $file, .depName, (.currentValue | rtrimstr(" ")),
           ((.updates // []) | map(.newValue) | join(",")), (.skipReason // "")]
        | @tsv')
    printf '%s\n' "${RESULTS}" | column -t -s $'\t'
    EXPECTED=$(( $(cat tests/renovate/*.yml | grep -cE '^[[:space:]]+version:|/releases/download/') \
        + $(jq '[.packages[] | select(. != "latest")] | length' tests/renovate/devbox/devbox.json) \
        + $(grep -cE '^[[:space:]]+"[^"]+==' tests/renovate/python/pyproject.toml) \
        + $(grep -cE 'uses: .+@v[0-9]' tests/renovate/.github/workflows/ci.yml) ))
    FOUND=$(printf '%s\n' "${RESULTS}" | grep -c . || true)
    if [ "${FOUND}" -ne "${EXPECTED}" ]; then
        echo "Renovate extracted ${FOUND} pinned dependencies, fixtures pin ${EXPECTED}"
        exit 1
    fi
    STALE=$(printf '%s\n' "${RESULTS}" | awk -F'\t' '$5 == ""' || true)
    if [ -n "${STALE}" ]; then
        echo "Renovate proposed no update for:"
        printf '%s\n' "${STALE}"
        exit 1
    fi
    # Each ansible line must stay on its own major, the newest its python marker
    # supports, and ansible-core must stay on 2.19, the last line supporting 3.11
    CROSSED=$(printf '%s\n' "${RESULTS}" | awk -F'\t' '
        $1 == "pep621" && $3 == "ansible" {
            split($4, cur, "."); n = split($5, new, ",")
            for (i = 1; i <= n; i++) { split(new[i], v, "."); if (v[1] != cur[1]) print }
        }
        $1 == "pep621" && $3 == "ansible-core" && $5 !~ /^==2\.19\./ { print }')
    if [ -n "${CROSSED}" ]; then
        echo "Renovate proposed an update outside its python line:"
        printf '%s\n' "${CROSSED}"
        exit 1
    fi
    # Action updates share one branch, majors included, apart from every other manager:
    # a token that cannot push workflows must only cost the actions PR
    BRANCHES=$(grep '^{' "${WORKDIR}/renovate.log" | jq -r '
        select(.msg == "packageFiles with updates")
        | .config | to_entries[] | (.key == "github-actions") as $actions
        | .value[].deps[] | .updates[]?
        | select((.branchName == "renovate/github-actions") != $actions)
        | [.branchName, .newValue] | @tsv')
    if [ -n "${BRANCHES}" ]; then
        echo "Renovate mixed action updates with other branches:"
        printf '%s\n' "${BRANCHES}"
        exit 1
    fi
    echo "All ${EXPECTED} pinned dependencies resolved an update within their python line"
