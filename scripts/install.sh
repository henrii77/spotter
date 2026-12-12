#!/bin/sh
# Builds Spotter.app, replaces the installed copy and restarts it. Safe to run repeatedly.
#   scripts/install.sh            install to ~/Applications (or $INSTALL_DIR)
# The installed copy is always a build of main ($INTEGRATION_BRANCH), so an install from one branch
# never removes the work of another. On another branch, in a worktree or not, the script first merges
# main into the branch, runs the tests if that brought changes, moves main forward to the branch and
# builds from the checkout of main. A conflict stops it with nothing installed: resolve it on the
# branch, commit, and run the script again. INSTALL_BRANCH=1 installs the branch as it is, with no merge.
# One install runs at a time; a second one waits for the first.
set -eu
cd "$(dirname "$0")/.."

die() { echo "install: $*" >&2; exit 1; }

# One install at a time across all worktrees. shlock takes over the lock of a process that is gone.
if [ -z "${INSTALL_LOCK_HELD:-}" ] && COMMON=$(git rev-parse --git-common-dir 2>/dev/null); then
  LOCK="$(cd "$COMMON" && pwd)/raymarch-install.lock"
  waited=0
  until shlock -f "$LOCK" -p $$; do
    [ "$waited" -eq 0 ] && echo "install: another install is running; waiting for it" >&2
    sleep 1
    waited=$((waited + 1))
  done
  trap 'rm -f "$LOCK"' EXIT
  trap 'exit 130' INT TERM
  export INSTALL_LOCK_HELD=1
fi

MAIN=${INTEGRATION_BRANCH:-main}
BRANCH=$(git symbolic-ref -q --short HEAD 2>/dev/null || true)
if [ -z "${INSTALL_BRANCH:-}" ] && [ "$BRANCH" != "$MAIN" ] && git rev-parse -q --verify "refs/heads/$MAIN" >/dev/null 2>&1; then
  [ -n "$BRANCH" ] || die "HEAD is not on a branch; check out a branch, or set INSTALL_BRANCH=1 to install this tree as it is"
  # What is not committed would not be in main, and so not in the installed copy.
  [ -z "$(git status --porcelain --ignore-submodules)" ] || die "$BRANCH has changes that are not committed; commit them and run make install again"
  before=$(git rev-parse HEAD)
  git merge --no-edit "$MAIN" >&2 || die "$MAIN does not merge into $BRANCH. Resolve the conflicts here, commit, and run make install again. Nothing was installed"
  if [ "$(git rev-parse HEAD)" != "$before" ]; then
    echo "install: merged $MAIN into $BRANCH; running the tests" >&2
    make test >&2 || die "the tests fail with $MAIN merged in. Fix them, commit, and run make install again. Nothing was installed"
  fi
  # The checkout that has main, if there is one: main moves forward there, and the build is made there.
  TREE=$(git worktree list --porcelain | awk -v b="refs/heads/$MAIN" '/^worktree /{w=substr($0,10)} $1=="branch" && $2==b {print w; exit}')
  if [ -n "$TREE" ]; then
    git -C "$TREE" merge --ff-only "$BRANCH" >&2 || die "$MAIN in $TREE can't move forward to $BRANCH (changes there that are not committed?). Nothing was installed"
    echo "install: $MAIN has $BRANCH; installing from $TREE" >&2
    "$TREE/scripts/install.sh"
    exit $?
  fi
  git branch -f "$MAIN" HEAD
  echo "install: $MAIN has $BRANCH" >&2
fi

DEST_DIR=${INSTALL_DIR:-$HOME/Applications}
DEST="$DEST_DIR/Spotter.app"
STAGE=.build/stage

# Stop here when the build fails: the installed copy stays in place and stays running.
BUILT=$(scripts/bundle.sh "$STAGE") || { echo "$BUILT" >&2; echo "install: the build failed; the installed copy is unchanged" >&2; exit 1; }
APP=$(echo "$BUILT" | tail -n 1)
mkdir -p "$DEST_DIR"

# Wait while the running copy is recording or transcribing (it leaves its PID in BUSY), so a
# restart never cuts that off; give up after BUSY_WAIT seconds (default 30 minutes).
BUSY="$HOME/Library/Caches/dev.raymarch.Raymarch/busy"
waited=0
while [ -f "$BUSY" ] && kill -0 "$(cat "$BUSY" 2>/dev/null || echo 0)" 2>/dev/null; do
  [ "$waited" -eq 0 ] && echo "install: Spotter is recording; waiting for it to finish"
  [ "$waited" -ge "${BUSY_WAIT:-1800}" ] && { echo "install: still recording after ${waited}s; restarting anyway"; break; }
  sleep 1
  waited=$((waited + 1))
done

# Quit the running copy (only the installed bundle, not one started with make run) and wait for it to exit.
if pgrep -f "$DEST/Contents/MacOS/spotter" >/dev/null; then
  pkill -f "$DEST/Contents/MacOS/spotter" || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -f "$DEST/Contents/MacOS/spotter" >/dev/null || break
    sleep 0.2
  done
fi

# Swap in the new bundle in one move so a half-copied app is never launched.
rm -rf "$DEST.old"
[ -d "$DEST" ] && mv "$DEST" "$DEST.old"
mv "$APP" "$DEST"
rm -rf "$DEST.old"
# Have Finder and Launch Services pick up a changed icon.
touch "$DEST"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" 2>/dev/null || true

open "$DEST"
echo "installed $DEST ($(defaults read "$DEST/Contents/Info" CFBundleShortVersionString))"
