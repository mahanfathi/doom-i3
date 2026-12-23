#!/usr/bin/env bash
# test/entry.sh: entry point inside the spark-desktop-test container (run.sh starts it).
#
# usage: test/entry.sh lint|scenario [ARGS...]    run test/lint.sh or test/scenario.sh
#        test/entry.sh shell                       interactive shell (run.sh --shell)
#
# Docker creates the parents of the fonts mount (~/.local and ~/.local/share) owned by
# root, so the tester user could not create ~/.local/state, where every spark-* script
# logs. run.sh therefore starts this as root: it hands those two directories to tester,
# then drops to tester with setpriv (no PAM, so the image's environment stays exactly as
# a plain `docker run` would give it) and continues below as tester.
#
# tester is not the host user (uid 1999 in the image, so the tests never share the host
# user's per-uid limits or show up in its pgrep). The repo copy and /out belong to the
# host user, whose uid run.sh passes in SPARK_HOST_UID/SPARK_HOST_GID: for the run they
# are handed to tester, and afterwards back to the host user (run.sh does that itself
# when the container was killed first).

set -u
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
here="$(dirname "$self")"

if [ "$(id -u)" = 0 ]; then
  uid="$(id -u tester)" gid="$(id -g tester)"
  for d in /home/tester/.local /home/tester/.local/share; do
    if [ -d "$d" ] && [ "$(stat -c %u "$d")" = 0 ]; then chown "$uid:$gid" "$d"; fi
  done
  huid="${SPARK_HOST_UID:-}" hgid="${SPARK_HOST_GID:-}"
  if [[ "$huid" =~ ^[0-9]+$ && "$hgid" =~ ^[0-9]+$ ]] && [ "$huid:$hgid" != "$uid:$gid" ]; then
    repo="$(dirname "$here")"
    chown -R "$uid:$gid" "$repo" /out 2>/dev/null
    setpriv --reuid="$uid" --regid="$gid" --init-groups -- "$self" "$@"
    rc=$?
    chown -R "$huid:$hgid" "$repo" /out 2>/dev/null
    exit "$rc"
  fi
  exec setpriv --reuid="$uid" --regid="$gid" --init-groups -- "$self" "$@"
fi

SPARK="${SPARK_HOME:-$HOME/spark-desktop}"
# Dotfiles run.sh copied from the host (only ~/.tmux.conf, which holds no secrets).
if [ -d "$SPARK/.harness/home" ]; then
  cp -a "$SPARK/.harness/home/." "$HOME/"
fi
# Index the mounted Nerd Font once so every client sees it (the mount is read-only; the
# cache goes to ~/.cache/fontconfig).
fc-cache -f >/dev/null 2>&1 || true

case "${1:-}" in
  lint) shift; exec bash "$here/lint.sh" "$@" ;;
  scenario) shift; exec bash "$here/scenario.sh" "$@" ;;
  shell) cd "$SPARK" && exec bash -l ;;
  -h|--help) sed -n '4,5s/^# \{0,1\}//p' "$self"; exit 0 ;;
  *) sed -n '4,5s/^# \{0,1\}//p' "$self" >&2; exit 2 ;;
esac
