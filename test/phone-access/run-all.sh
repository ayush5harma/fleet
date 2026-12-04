#!/usr/bin/env bash
#
# The offline suites for the phone-access change (PR #28): Remote Login, the
# hardened sshd, the composed authorized_keys, the tmux session helpers and
# `claude-launch --remote`.
#
#   bash test/phone-access/run-all.sh
#
# Every suite builds its own world under `mktemp -d` and points the script it
# exercises at it through that script's own environment overrides, so nothing
# here needs root, an iCloud sign-in, a phone or the network, and no real
# sshd, firewall, tmux server or Claude profile is touched. They run from any
# clone or worktree: each resolves the checkout from its own path.
#
# All four ASSERT (count PASS/FAIL and exit non-zero on a failure); this
# runner's exit status is theirs.
#
#   authorized-keys.sh     the composition that makes key-only SSH usable at
#                          all: the fleet's own *.pub, the phone's key in
#                          authorized_keys.d/, idempotence, mode 0600, a
#                          revoked key disappearing, and an empty source never
#                          emptying a good file
#   activation-block.sh    the Remote Login block LIFTED out of the built
#                          generation's own postActivation text and run
#                          against a scratch root with stubbed launchctl /
#                          systemsetup / socketfilterfw: the fallback order,
#                          idempotence, and the firewall states including
#                          block-all and unreadable
#   remote-launch.sh       `claude-launch --remote` in every branch, including
#                          a directory name containing a space
#   tmux-gui-server.sh     over ssh with no tmux server, the login-session agent
#                          is kickstarted first (Keychain access for Claude Code)
#   tmux-sessions.py       codex-session / claude-session as attach-or-create,
#                          under a pty against a scratch tmux socket
#
# What is NOT here, because it cannot be: a real switch (so the launchctl
# WRITE is still unexecuted), a real login through the new sshd config, a real
# Remote Control session, the firewall branch against the real socketfilterfw,
# and anything needing the phone.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

# The suites call BSD tools by absolute path where it matters, but they also
# run plain tmux, ssh-keygen and nix: seed a PATH that has both the Nix
# profile and /usr/bin, the way a login shell here does. The DAEMON profile
# (`/nix/var/nix/profiles/default/bin`) is in there because `nix` itself lives
# only there under Determinate Nix -- without it activation-block.sh cannot
# evaluate the flake and SKIPs, which reads as green and proves nothing.
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin"

LOGDIR="$(mktemp -d)"
rc=0

for s in authorized-keys.sh activation-block.sh remote-launch.sh tmux-gui-server.sh; do
  printf '=== %-22s ' "$s"
  if bash "$s" > "$LOGDIR/$s.out" 2>&1; then
    printf 'GREEN  (%s)\n' "$(tail -1 "$LOGDIR/$s.out")"
  else
    rc=1; printf 'RED\n'; sed 's/^/    /' "$LOGDIR/$s.out"
  fi
done

printf '=== %-22s ' "tmux-sessions.py"
if python3 tmux-sessions.py > "$LOGDIR/tmux.out" 2>&1; then
  printf 'GREEN  (%s)\n' "$(tail -1 "$LOGDIR/tmux.out")"
else
  rc=1; printf 'RED\n'; sed 's/^/    /' "$LOGDIR/tmux.out"
fi

printf '\nfull output: %s\n' "$LOGDIR"
exit "$rc"
