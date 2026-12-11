#!/usr/bin/env bash
# Pull all AutomatedAlchemy git repos, preserving local changes via --autostash.
#
# What this script guarantees, and what it assumes.
#
# A repo is pulled only if, before any fetch:
#   1. every value of remote.origin.url and the effective fetch URL
#      (`git ls-remote --get-url origin`, which applies insteadOf) is a plain
#      `https://` URL. This rejects ext::, file://, ssh://, scp-style
#      `git@host:path` and the like.
#   2. its own .git/config (read with `config --local --list --name-only`, names
#      only, values are never evaluated) has none of the keys that can run a
#      command or redirect the fetch: include.*/includeIf.*, url.*.insteadOf,
#      url.*.pushInsteadOf, filter.*, credential.*, gpg.*, merge.*.driver,
#      core.sshCommand, core.gitProxy, core.askPass, core.alternateRefsCommand,
#      remote.*.vcs/uploadpack/receivepack, extensions.worktreeConfig, or a
#      branch.*.remote other than origin. A repo with one of them is skipped.
# The pull then runs with transports, ssh command, credential helper, fsmonitor
# and hooks pinned on the command line (see GIT_PIN_FLAGS), without submodule
# recursion.
#
# The guarantee covers the repo-local config and hooks of a repo that arrived
# through Syncthing. It is a deny-list: a key git adds later that runs a command
# is not covered. It assumes the caller's environment (GIT_* variables), the
# user's global and system git config and the remote server are trusted.
# Tests: test-pull-all.sh.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

GIT_PIN_FLAGS=(
    -c core.sshCommand=ssh
    -c credential.helper=
    -c protocol.allow=never
    -c protocol.https.allow=always
    -c protocol.ext.allow=never
    -c protocol.file.allow=never
    -c core.fsmonitor=false
    -c core.hooksPath=/dev/null
)

# Test hook, off by default: lets test-pull-all.sh pull from a local bare repo.
ALLOW_FILE="${PULL_ALL_TEST_ALLOW_FILE:-0}"
if [ "$ALLOW_FILE" = "1" ]; then
    GIT_PIN_FLAGS+=(-c protocol.file.allow=always)
fi

is_safe_git_remote() {
    case "${1,,}" in
        https://*) return 0 ;;
        file:///*) [ "$ALLOW_FILE" = "1" ] && return 0 ;;
    esac
    return 1
}

# Prints why a repo must not be pulled and returns 1, or prints nothing and returns 0.
repo_refusal() {
    local repo="$1" names name lname rec val urls url eff

    if ! names="$(git "${GIT_PIN_FLAGS[@]}" -C "$repo" config --local --list --name-only 2>/dev/null)"; then
        echo "cannot read local config"
        return 1
    fi

    while IFS= read -r name; do
        lname="${name,,}"
        case "$lname" in
            include.*|includeif.*|filter.*|credential.*|gpg.*|\
            url.*.insteadof|url.*.pushinsteadof|merge.*.driver|\
            core.sshcommand|core.gitproxy|core.askpass|core.alternaterefscommand|\
            remote.*.vcs|remote.*.uploadpack|remote.*.receivepack|\
            extensions.worktreeconfig)
                echo "local config key '$name' can run a command or redirect the fetch"
                return 1
                ;;
        esac
    done <<< "$names"

    while IFS= read -r -d '' rec; do
        val="${rec#*$'\n'}"
        if [ "$val" != "origin" ]; then
            echo "branch remote '${rec%%$'\n'*}' is not origin"
            return 1
        fi
    done < <(git "${GIT_PIN_FLAGS[@]}" -C "$repo" config --local -z --get-regexp '^branch\..*\.remote$' 2>/dev/null)

    urls="$(git "${GIT_PIN_FLAGS[@]}" -C "$repo" config --get-all remote.origin.url 2>/dev/null || true)"
    if [ -z "$urls" ]; then
        echo "no origin"
        return 1
    fi
    while IFS= read -r url; do
        if ! is_safe_git_remote "$url"; then
            echo "unsafe remote: $url"
            return 1
        fi
    done <<< "$urls"

    eff="$(git "${GIT_PIN_FLAGS[@]}" -C "$repo" ls-remote --get-url origin 2>/dev/null || true)"
    if ! is_safe_git_remote "$eff"; then
        echo "unsafe effective remote: $eff"
        return 1
    fi
    return 0
}

failed=()
ok=()
skipped=()

for d in */; do
    repo="${d%/}"
    if [ ! -d "$repo/.git" ]; then
        skipped+=("$repo (not a git repo)")
        continue
    fi

    echo "=== $repo ==="
    if ! reason="$(repo_refusal "$repo")"; then
        skipped+=("$repo ($reason)")
        echo "  $reason, skipping"
        continue
    fi

    branch="$(git "${GIT_PIN_FLAGS[@]}" -C "$repo" symbolic-ref --short HEAD 2>/dev/null || echo DETACHED)"
    if [ "$branch" = "DETACHED" ]; then
        skipped+=("$repo (detached HEAD)")
        echo "  detached HEAD, skipping"
        continue
    fi

    if git "${GIT_PIN_FLAGS[@]}" -C "$repo" pull --ff-only --autostash --no-recurse-submodules; then
        ok+=("$repo")
    else
        failed+=("$repo")
        echo "  pull failed (or non-fast-forward) for $repo"
    fi
done

echo
echo "===== Summary ====="
printf 'Updated (%d):\n' "${#ok[@]}";        for r in "${ok[@]}";      do echo "  ✓ $r"; done
printf 'Skipped (%d):\n' "${#skipped[@]}";   for r in "${skipped[@]}"; do echo "  - $r"; done
printf 'Failed  (%d):\n' "${#failed[@]}";    for r in "${failed[@]}";  do echo "  ✗ $r"; done

[ "${#failed[@]}" -eq 0 ]
