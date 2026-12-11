#!/usr/bin/env bash
# Tests for pull-all.sh. No network: throwaway repos in a temp dir, a local bare
# repo as origin for the allowed case. A repo with a bad local config must be
# skipped and the harmless marker command (a `touch` of a temp file) must not run.
# PULL_ALL=<path> tests another copy of the script (e.g. an older version).
set -u
export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS= SSH_ASKPASS= SSH_ASKPASS_REQUIRE=never GCM_INTERACTIVE=never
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
# Keys that git ignores and other tools set: the repo must still be pulled.
g -C "$TREE/good" config releasecheck.config /nonexistent/release.toml
g -C "$TREE/good" config branch.main.vscode-merge-base origin/main

# Only allowed keys in these two, so the URL checks are what refuse them.
new_repo two-urls "$BAD"
g -C "$TREE/two-urls" config --add remote.origin.url "$SSHBAD"

# The rewrite comes from the global config (GIT_CONFIG_GLOBAL during the run).
INSTEAD=https://insteadof-test.invalid/x.git
new_repo insteadof "$INSTEAD"
GLOBALCFG="$T/global.cfg"
g config --file "$GLOBALCFG" "url.$SSHBAD.insteadOf" "$INSTEAD"

new_repo localinsteadof "$BAD"
g -C "$TREE/localinsteadof" config "url.$SSHBAD.insteadOf" "$BAD"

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
g -C "$TREE/otherremote" config branch.main.remote "$SSHBAD"
new_repo extraremote "$BAD"
g -C "$TREE/extraremote" remote add evil "$SSHBAD"
new_repo gchook "$BAD"
g -C "$TREE/gchook" config gc.auto 1
g -C "$TREE/gchook" config gc.cruftPacks true
g -C "$TREE/gchook" config gc.recentObjectsHook "touch $MARKER"
new_repo pager "$BAD";       g -C "$TREE/pager" config pager.pull "touch $MARKER"
new_repo corepager "$BAD";   g -C "$TREE/corepager" config core.pager "touch $MARKER"
WTDIR="$T/elsewhere"; mkdir -p "$WTDIR"
new_repo worktree "$BAD";    g -C "$TREE/worktree" config core.worktree "$WTDIR"
new_repo httpproxy "$BAD";   g -C "$TREE/httpproxy" config http.proxy "http://127.0.0.1:9"
new_repo sshallow "$BAD";    g -C "$TREE/sshallow" config protocol.ssh.allow always
new_repo promisor "$BAD";    g -C "$TREE/promisor" config remote.origin.promisor true
new_repo barecore "$BAD";    g -C "$TREE/barecore" config core.bare true
new_repo sshurl "$SSHBAD"
new_repo scpurl "git@pull-all-test.invalid:x.git"
new_repo extur "ext::touch $MARKER"
new_repo noorigin "$BAD"; g -C "$TREE/noorigin" remote remove origin

# The tree itself is a repo one commit behind origin, and a child holds a gutted
# .git (only a benign config, no HEAD). git must not fall back to the tree's repo
# and pull it.
g clone -q "$T/origin.git" "$T/treeclone" 2>/dev/null
mv "$T/treeclone/.git" "$TREE/.git"
g -C "$TREE" reset -q --soft HEAD~1; g -C "$TREE" reset -q
g -C "$TREE" remote set-url origin "file://$T/origin.git"
mkdir -p "$TREE/gutted/.git"
printf '[remote "origin"]\n\turl = file://%s/origin.git\n' "$T" > "$TREE/gutted/.git/config"

out="$(cd "$TREE" && GIT_CONFIG_GLOBAL="$GLOBALCFG" PULL_ALL_TEST_ALLOW_FILE=1 bash ./pull-all.sh 2>&1)"
echo "$out" > "$T/out.txt"

fail=0
ok_() { echo "ok   $*"; }
bad_() { echo "FAIL $*"; }

for r in localinsteadof gchook pager corepager worktree httpproxy sshallow promisor barecore \
         extraremote pushinsteadof sshcommand gitproxy credhelper credurl gpgprog filterdrv \
         includepath includeif mergedrv vcs askpass wtconfig otherremote sshurl scpurl extur noorigin; do
    if grep -qF -- "- $r (" <<< "$out"; then ok_ "skipped: $r"; else bad_ "not skipped: $r"; fail=1; fi
done

# The URL checks must be what refused these two, not an unrelated config key.
if grep -qF -- "- two-urls (unsafe remote: $SSHBAD)" <<< "$out"; then ok_ "two-urls: unsafe remote"
else bad_ "two-urls: wrong reason"; fail=1; fi
if grep -qF -- "- insteadof (unsafe effective remote: $SSHBAD)" <<< "$out"; then ok_ "insteadof: unsafe effective remote"
else bad_ "insteadof: wrong reason"; fail=1; fi
if grep -qF -- "- otherremote (branch remote 'branch.main.remote' is not origin)" <<< "$out"; then ok_ "otherremote: refused by the branch remote check"
else bad_ "otherremote: wrong reason"; fail=1; fi
if grep -qF -- "- extraremote (local config key 'remote.evil.url'" <<< "$out"; then ok_ "extraremote: refused by the allow list"
else bad_ "extraremote: wrong reason"; fail=1; fi
for r in gchook pager corepager worktree httpproxy sshallow promisor localinsteadof; do
    if grep -qF -- "- $r (local config key" <<< "$out"; then ok_ "$r: refused by the allow list"
    else bad_ "$r: wrong reason"; fail=1; fi
done
if grep -qF -- "- gutted (" <<< "$out"; then ok_ "skipped: gutted .git"; else bad_ "not skipped: gutted .git"; fail=1; fi
if [ "$(git -C "$TREE" rev-parse HEAD)" = "$(git -C "$T/seed" rev-parse HEAD~1)" ]; then ok_ "the tree's own repo was not pulled"
else bad_ "the tree's own repo was pulled through the gutted child"; fail=1; fi
if [ -n "$(ls -A "$WTDIR")" ]; then bad_ "core.worktree repo wrote outside itself"; fail=1
else ok_ "nothing written outside the repo"; fi

if [ "$(git -C "$TREE/good" show -s --format=%s HEAD)" = two ]; then ok_ "allowed repo was pulled"
else bad_ "allowed repo was not pulled"; fail=1; fi
if grep -qF -- "- good (" <<< "$out"; then bad_ "allowed repo was skipped"; fail=1; fi

for r in two-urls insteadof gchook pager worktree; do
    if [ "$(git -C "$TREE/$r" show -s --format=%s HEAD)" = one ]; then :; else bad_ "$r advanced"; fail=1; fi
done

if [ -e "$MARKER" ]; then bad_ "marker command ran"; fail=1; else ok_ "marker command never ran"; fi

# The test hook must be off by default: a file:// origin is refused without it.
out2="$(cd "$TREE" && bash ./pull-all.sh 2>&1)"
if grep -qF -- "- good (unsafe remote" <<< "$out2"; then ok_ "file:// refused without the test hook"
else bad_ "file:// accepted without the test hook"; fail=1; fi

if [ "$fail" -eq 0 ]; then echo "ALL PASSED"; else echo "FAILED"; echo "$out" | tail -40; fi
exit "$fail"
