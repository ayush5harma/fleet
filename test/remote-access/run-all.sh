#!/usr/bin/env bash
#
# The offline suites for the remote-access change (PR #28): Remote Login, the
# hardened sshd, the composed authorized_keys, the tmux session helpers and
# `claude-launch --remote`.
#
#   bash test/remote-access/run-all.sh
#
# Every suite builds its own world under `mktemp -d` and points the script it
# exercises at it through that script's own environment overrides, so nothing
# here needs root, an iCloud sign-in, a phone or the network, and no real
# sshd, firewall, tmux server or Claude profile is touched. They run from any
# clone or worktree: each resolves the checkout from its own path.
#
# All of them ASSERT (count PASS/FAIL and exit non-zero on a failure); this
# runner's exit status is theirs, except that a suite which could not run here
# (nix missing: it exits 77) is shown as SKIPPED, and the runner exits 77 unless
# something failed.
#
#   authorized-keys.sh     the composition that makes key-only SSH usable at
#                          all: the fleet's own *.pub, the phone's key in
#                          authorized_keys.d/, idempotence, mode 0600, a
#                          revoked key disappearing, and an empty source never
#                          emptying a good file
#   authorized-keys-lines.sh  what may land in authorized_keys from the cloud
#                          folder: only the key of a `<type> <base64>` line;
#                          option, cert-authority, @marker and certificate
#                          lines are refused by file name, authorized_keys2
#                          is not restored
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
#   sshd-networks.sh       sc.remoteShell.networks by evaluating the flake, and
#                          the rendered AllowUsers line against a scratch sshd
#                          on loopback: in range admitted, outside refused
#   mesh.sh                lib/mesh.sh against stub tailscale and netbird,
#                          including one that hangs
#   remote-access.sh        the command the app runs: the `sessions --json`
#                          contract, the pairing URL, the keys it enrols and
#                          what status says (and one scratch tmux socket)
#   keys.sh                the faults a key command must not have: a private key
#                          left for the shell, "removed" for a key still
#                          accepted, a key in a second file or line, weak RSA
#   pending.sh             `pending`'s items for a chosen network that is
#                          absent, signed out or offered no devices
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
rc=0 skipped=0

for s in authorized-keys.sh authorized-keys-lines.sh activation-block.sh remote-launch.sh tmux-gui-server.sh sshd-networks.sh mesh.sh remote-access.sh keys.sh pending.sh; do
  printf '=== %-22s ' "$s"
  bash "$s" > "$LOGDIR/$s.out" 2>&1; st=$?
  if [ "$st" -eq 0 ]; then
    printf 'GREEN  (%s)\n' "$(tail -1 "$LOGDIR/$s.out")"
  elif [ "$st" -eq 77 ]; then
    skipped=1; printf 'SKIPPED  (%s)\n' "$(grep -m1 SKIP "$LOGDIR/$s.out" | sed 's/^[[:space:]]*//')"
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
[ "$rc" -ne 0 ] || [ "$skipped" -eq 0 ] || rc=77
exit "$rc"
