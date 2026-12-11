#!/usr/bin/env bash
# Tests for pull-all.sh. No network: throwaway repos in a temp dir, a local bare
# repo as origin for the allowed case. A repo with a bad local config must be
# skipped and the harmless marker command (a `touch` of a temp file) must not run.
# PULL_ALL=<path> tests another copy of the script (e.g. an older version).
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${PULL_ALL:-$HERE/pull-all.sh}"

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"
MARKER="$T/marker-ran"
TREE="$T/tree"
mkdir -p "$TREE"
cp "$SCRIPT" "$TREE/pull-all.sh"

g() { git -c init.defaultBranch=main -c user.name=t -c user.email=t@example.invalid "$@"; }

# Bare origin with one commit, plus a clone that is one commit behind.
g init -q --bare "$T/origin.git"
g clone -q "$T/origin.git" "$T/seed" 2>/dev/null
echo one > "$T/seed/f"; g -C "$T/seed" add f; g -C "$T/seed" commit -q -m one
g -C "$T/seed" push -q origin HEAD:main
echo two > "$T/seed/f"; g -C "$T/seed" commit -q -am two
g -C "$T/seed" push -q origin HEAD:main

new_repo() { # name url
    g clone -q "$T/origin.git" "$TREE/$1" 2>/dev/null
    g -C "$TREE/$1" reset -q --hard HEAD~1
    g -C "$TREE/$1" remote set-url origin "$2"
}
BAD=https://pull-all-test.invalid/x.git
SSHBAD="ssh://pull-all-test.invalid/x.git"
SSHCMD="touch $MARKER; false"

new_repo good "file://$T/origin.git"

new_repo two-urls "$SSHBAD"
g -C "$TREE/two-urls" config --add remote.origin.url "$BAD"
g -C "$TREE/two-urls" config core.sshCommand "$SSHCMD"

new_repo insteadof "$BAD"
g -C "$TREE/insteadof" config "url.$SSHBAD.insteadOf" "$BAD"
g -C "$TREE/insteadof" config core.sshCommand "$SSHCMD"

new_repo pushinsteadof "$BAD"
g -C "$TREE/pushinsteadof" config "url.$SSHBAD.pushInsteadOf" "$BAD"

new_repo sshcommand "$BAD";  g -C "$TREE/sshcommand" config core.sshCommand "$SSHCMD"
new_repo gitproxy "$BAD";    g -C "$TREE/gitproxy" config core.gitProxy "touch $MARKER"
new_repo credhelper "$BAD";  g -C "$TREE/credhelper" config credential.helper "!touch $MARKER"
new_repo credurl "$BAD";     g -C "$TREE/credurl" config "credential.$BAD.helper" "!touch $MARKER"
new_repo gpgprog "$BAD";     g -C "$TREE/gpgprog" config gpg.program "touch $MARKER"
new_repo filterdrv "$BAD";   g -C "$TREE/filterdrv" config filter.x.smudge "touch $MARKER"
new_repo includepath "$BAD"; g -C "$TREE/includepath" config include.path "$T/extra.cfg"
new_repo includeif "$BAD";   g -C "$TREE/includeif" config "includeIf.gitdir:/**.path" "$T/extra.cfg"
new_repo mergedrv "$BAD";    g -C "$TREE/mergedrv" config merge.x.driver "touch $MARKER"
new_repo vcs "$BAD";         g -C "$TREE/vcs" config remote.origin.vcs "x"
new_repo askpass "$BAD";     g -C "$TREE/askpass" config core.askPass "touch $MARKER"
new_repo wtconfig "$BAD";    g -C "$TREE/wtconfig" config extensions.worktreeConfig true
new_repo otherremote "$BAD"
g -C "$TREE/otherremote" remote add evil "$SSHBAD"
g -C "$TREE/otherremote" config branch.main.remote evil
new_repo sshurl "$SSHBAD"
new_repo scpurl "git@pull-all-test.invalid:x.git"
new_repo extur "ext::touch $MARKER"
new_repo noorigin "$BAD"; g -C "$TREE/noorigin" remote remove origin

out="$(cd "$TREE" && PULL_ALL_TEST_ALLOW_FILE=1 bash ./pull-all.sh 2>&1)"
echo "$out" > "$T/out.txt"

fail=0
check() { if ! "$@"; then fail=1; fi; }
ok_() { echo "ok   $*"; }
bad_() { echo "FAIL $*"; }

for r in two-urls insteadof pushinsteadof sshcommand gitproxy credhelper credurl gpgprog filterdrv \
         includepath includeif mergedrv vcs askpass wtconfig otherremote sshurl scpurl extur noorigin; do
    if grep -qF -- "- $r (" <<< "$out"; then ok_ "skipped: $r"; else bad_ "not skipped: $r"; fail=1; fi
done

if [ "$(git -C "$TREE/good" show -s --format=%s HEAD)" = two ]; then ok_ "allowed repo was pulled"
else bad_ "allowed repo was not pulled"; fail=1; fi
if grep -qF -- "- good (" <<< "$out"; then bad_ "allowed repo was skipped"; fail=1; fi

for r in two-urls insteadof; do
    if [ "$(git -C "$TREE/$r" show -s --format=%s HEAD)" = one ]; then :; else bad_ "$r advanced"; fail=1; fi
done

if [ -e "$MARKER" ]; then bad_ "marker command ran"; fail=1; else ok_ "marker command never ran"; fi

# The test hook must be off by default: a file:// origin is refused without it.
out2="$(cd "$TREE" && bash ./pull-all.sh 2>&1)"
if grep -qF -- "- good (unsafe remote" <<< "$out2"; then ok_ "file:// refused without the test hook"
else bad_ "file:// accepted without the test hook"; fail=1; fi

if [ "$fail" -eq 0 ]; then echo "ALL PASSED"; else echo "FAILED"; echo "$out" | tail -40; fi
exit "$fail"
