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
#      only, values are never evaluated) has only keys from this allow list.
#      Section and variable names are matched case-insensitively, the remote
#      and branch names exactly:
#        core.repositoryformatversion, core.filemode, core.logallrefupdates,
#        core.ignorecase, core.precomposeunicode, core.symlinks,
#        core.bare (value must be false),
#        extensions.objectformat (value must be sha1 or sha256),
#        remote.origin.url, remote.origin.fetch,
#        branch.<name>.remote (value must be origin), branch.<name>.merge,
#        user.name, user.email,
#        releasecheck.config and branch.<name>.vscode-merge-base (read only
#        by the release_check hook and by VS Code; git ignores both).
#      Any other key skips the repo, including include.*, url.*.insteadOf,
#      filter.*, credential.*, gc.*, pager.*, http.*, protocol.*, core.worktree,
#      core.sshCommand, core.hooksPath and remote.*.promisor.
# The pull then runs with --no-pager and with transports, ssh command,
# fsmonitor, hooks, auto-gc and auto-maintenance pinned on
# the command line (see GIT_PIN_FLAGS), without submodule recursion. Only https
# is allowed as a transport (file:// only with the test hook below). Every git
# call on a repo names its own `--git-dir` and `--work-tree` (see rgit), so a
# `.git` that is not a repository is skipped instead of sending git to a parent.
#
# The guarantee covers the repo-local config and hooks of a repo that arrived
# through Syncthing. Because it is an allow list, a key git adds later is
# refused until it is added here. It assumes the caller's environment (GIT_*
# variables), the user's global and system git config and the remote server are
# trusted. Tests: test-pull-all.sh.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

GIT_PIN_FLAGS=(
    --no-pager
    -c core.sshCommand=ssh
    -c protocol.allow=never
    -c protocol.https.allow=always
    -c protocol.http.allow=never
    -c protocol.ssh.allow=never
    -c protocol.git.allow=never
    -c protocol.ext.allow=never
    -c protocol.file.allow=never
    -c core.fsmonitor=false
    -c core.hooksPath=/dev/null
    -c gc.auto=0
    -c maintenance.auto=false
    -c safe.bareRepository=explicit
)

# git on one child: bound to its own .git, so git cannot pick another repository
# (a parent repo when .git is not a repo, a bare repo in the child's top directory).
rgit() {
    local top="$PWD/$1"
    shift
    git "${GIT_PIN_FLAGS[@]}" -C "$top" --git-dir="$top/.git" --work-tree="$top" "$@"
}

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
    local repo="$1" names name lname rest var rec val urls url eff

    if ! names="$(rgit "$repo" config --local --list --name-only 2>/dev/null)"; then
        echo "cannot read local config"
        return 1
    fi

    while IFS= read -r name; do
        # Lower-case the section and the variable, keep the subsection exact.
        if [[ "$name" == *.*.* ]]; then
            rest="${name#*.}"
            lname="${name%%.*}"
            lname="${lname,,}.${rest%.*}.${rest##*.}"
            var="${rest##*.}"
            lname="${lname%.*}.${var,,}"
        else
            lname="${name,,}"
        fi
        case "$lname" in
            remote.origin.url|remote.origin.fetch|branch.*.remote|branch.*.merge)
                ;;
            releasecheck.config|branch.*.vscode-merge-base)
                ;;
            core.repositoryformatversion|core.filemode|core.logallrefupdates|\
            core.ignorecase|core.precomposeunicode|core.symlinks|user.name|user.email)
                ;;
            core.bare)
                while IFS= read -r val; do
                    if [ "$val" != false ]; then
                        echo "local config core.bare is not false"
                        return 1
                    fi
                done < <(rgit "$repo" config --local --type=bool --get-all core.bare 2>/dev/null || echo bad)
                ;;
            extensions.objectformat)
                while IFS= read -r val; do
                    case "${val,,}" in
                        sha1|sha256) ;;
                        *) echo "local config extensions.objectformat '$val' is not sha1 or sha256"; return 1 ;;
                    esac
                done < <(rgit "$repo" config --local --get-all extensions.objectformat 2>/dev/null || echo bad)
                ;;
            *)
                echo "local config key '$name' is not on the allow list"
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
    done < <(rgit "$repo" config --local -z --get-regexp '^branch\..*\.remote$' 2>/dev/null)

    urls="$(rgit "$repo" config --get-all remote.origin.url 2>/dev/null || true)"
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

    eff="$(rgit "$repo" ls-remote --get-url origin 2>/dev/null || true)"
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

    branch="$(rgit "$repo" symbolic-ref --short HEAD 2>/dev/null || echo DETACHED)"
    if [ "$branch" = "DETACHED" ]; then
        skipped+=("$repo (detached HEAD)")
        echo "  detached HEAD, skipping"
        continue
    fi

    if rgit "$repo" pull --ff-only --autostash --no-recurse-submodules; then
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
