#!/usr/bin/env bash
#
# The offline suite for helpers/audio-route.m: compiles the helper with the
# system clang and runs its --self-test, which exercises the routing policy
# and the device-set signature over fixture device lists. No audio device is
# read or changed. The nix build runs the same --self-test in its checkPhase.
#
#   bash test/audio-route/run-all.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

if ! /usr/bin/clang -Wall -Wextra -Werror -fobjc-arc -fblocks \
    -framework AppKit -framework CoreAudio -framework IOKit \
    helpers/audio-route.m -o "$work/audio-route"; then
  echo "RED  (compile failed)"
  exit 1
fi

if "$work/audio-route" --self-test > "$work/out" 2>&1; then
  printf 'GREEN  (%s)\n' "$(grep -c '^PASS' "$work/out") cases"
  exit 0
fi
echo "RED"
sed 's/^/    /' "$work/out"
exit 1
