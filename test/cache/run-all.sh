#!/usr/bin/env bash
# The fleet binary cache (hosts/common/cache.nix, scripts/cache-push.sh),
# offline: no Cachix, no network but one narinfo HEAD to cache.nixos.org
# (substitute.sh, informational), no switch, nothing in the real home.
#   words.sh        the private words name real people and Macs, never stand-ins
#   push-filter.sh  what a push sends, keeps local and why; the stub cachix
#   substitute.sh   a signed local cache is substituted from, not built from
#   options.sh      what sc.cache renders on a declared host; the app wrapper
#   switch-step.sh  nix-switch's Cache step, numbered, only when turned on
set -u
D="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
rc=0
for t in words push-filter substitute options switch-step; do
  echo "######## $t"
  bash "$D/$t.sh" || rc=1
done
exit "$rc"
