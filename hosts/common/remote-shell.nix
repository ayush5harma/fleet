# Remote access to this Mac's coding sessions, the terminal half (2026-09-20).
#
# Claude Code can use Anthropic's Remote Control and the Claude iOS app; Claude,
# Codex, Antigravity and raw shells can also be reached over SSH or mosh across
# the NetBird mesh from any client, with tmux making those sessions durable.
#
# This module declares the second route: Apple's sshd and the firewall rule
# mosh-server needs. Pairing a phone stays manual.
#
# `sc.features.remoteShell` is off unless a host or its role turns it on
# (sc.nix, where the MDM caveat is recorded). Turned off again, the first
# switch turns Remote Login off as well (the last block of this file).
#
# WHAT THIS EXPOSES, stated plainly because the first draft of this header got
# it wrong ("the NetBird mesh is the only path in", in the same sentence as
# "sshd listens on every interface"). It is NOT the only path in. sshd's
# listener is launchd's, opened from `ssh.plist` on the sealed system volume,
# and it binds every interface: measured effective config with this drop-in in
# place is `ListenAddress 0.0.0.0:22` and `[::]:22`. The application firewall
# is OFF on this fleet. So turning this on declares a port-22 listener on every
# network either Mac joins -- a cafe's Wi-Fi, and on the work Mac a corporate
# LAN whose posture is not this repo's to decide. The intended route is the
# mesh; the mesh is not a boundary.
#
# What actually limits it is this module's own hardening: key-only auth
# (password AND keyboard-interactive off), no root login, and `AllowUsers` one
# account -- from the private network's addresses only, where one is chosen
# (below). That is a real improvement on what was there -- measured on the personal Mac
# before this branch, with Remote Login already on by hand, the effective
# policy was `PasswordAuthentication yes`, `KbdInteractiveAuthentication yes`,
# `PermitRootLogin prohibit-password`: a live password-over-network surface.
# Low risk, not nil: sshd 0-days, scan noise and policy all remain.
#
# The two levers, if that trade is not wanted on a given host: turn the macOS
# application firewall ON (the step below then allows mosh-server through it),
# or set `sc.features.remoteShell = false` there. `ListenAddress` is NOT a
# third lever -- the bind is launchd's, and a `ListenAddress` naming the
# NetBird utun address, which does not exist at boot, would stop sshd from
# starting at all.
#
# LOGINS FROM THE PRIVATE NETWORK ONLY (2026-12-28). With
# `sc.remoteShell.networks` naming one, `AllowUsers` carries `user@<range>`
# patterns, so sshd refuses a key from any other source address. It is not a
# firewall: port 22 still answers everywhere and what an unauthenticated peer
# can reach is unchanged. Measured that day with a scratch sshd (OpenSSH
# 10.6p1) on loopback: a range holding the source admitted the login, one that
# did not logged "not allowed because not listed in AllowUsers", and a range
# with host bits set ("10.1.2.3/24") made sshd refuse the WHOLE configuration
# ("invalid AllowUsers pattern"), which here would mean no login at all --
# hence the assertion below. The FileVault unlock over SSH before the first
# login is not affected: this file is on the data volume, which is still locked
# then (apple_ssh_and_filevault(7)).
#
# WHY ONE RANGE FOR BOTH MESHES. Tailscale and NetBird both hand out addresses
# inside the shared range 100.64.0.0/10 (RFC 6598): measured 2026-12-27,
# tailscaled routes all of it and NetBird a /16 inside it, on utun interfaces
# whose numbers are assigned at connect time. So the range, not an interface or
# one client's address, is what can be declared. Two consequences: choosing
# either name also admits the other's peers while both run, and a network that
# gives this Mac a carrier-grade NAT address (some hotspots do) has neighbours
# inside the range too. A key is still required in every case. Tailscale's
# IPv6 range is the route tailscaled installed, read the same day. NetBird's
# IPv6 overlay, where a server turns one on, is not listed: put its range in
# `sc.remoteShell.allowFrom`.
#
# WHY IT IS COMMON AND NOT PERSONAL-MAC-ONLY. Until this module existed the Remote
# Login assertion was a `lib.mkAfter` block in the personal host's default.nix, so
# the work Mac -- the one more likely to be left running a long Codex or
# Claude session overnight -- had no declared sshd at all, and the hardening
# below existed nowhere. The block moved here verbatim in intent (the
# launchctl-read-then-systemsetup-write shape is kept and explained below) and
# grew the fallback order, the sshd_config.d hardening and the firewall step.
{ pkgs, lib, config, username, scriptsDir, ... }: let
  cfg = config.sc;
  inherit (import ./activation-steps.nix { inherit lib; }) actRun;
  # mosh-server's real store path: the firewall rule below is keyed to it, and
  # `environment.systemPackages` already puts this same derivation on PATH
  # (hosts/common/packages.nix -- `mosh` and `tmux` are BOTH already declared
  # there, so this module adds no packages of its own; adding them again would
  # give the system profile two claims on one bin/ entry).
  moshServer = "${pkgs.mosh}/bin/mosh-server";

  # The private networks sshd can be limited to, and the ranges each uses.
  meshRanges = {
    tailscale = [ "100.64.0.0/10" "fd7a:115c:a1e0::/48" ];
    netbird = [ "100.64.0.0/10" ];
  };
  inherit (cfg.remoteShell) networks allowFrom;
  admitted = lib.unique (lib.concatMap (n: meshRanges.${n} or [ ]) networks
    ++ allowFrom ++ [ "127.0.0.0/8" "::1/128" ]);
  allowUsers =
    if networks == [ ] then "AllowUsers ${username}"
    else lib.concatStringsSep "\n" [
      "# Only from the private network (sc.remoteShell.networks), the ranges of"
      "# sc.remoteShell.allowFrom and this Mac itself. sshd still ANSWERS on every"
      "# address; a login from any other is what it refuses."
      "AllowUsers ${lib.concatMapStringsSep " " (r: "${username}@${r}") admitted}"
    ];

  # Is this a range sshd will accept in AllowUsers: an address, a prefix length
  # and no bit set beyond it.
  pow2 = n: lib.foldl' (a: _: a * 2) 1 (lib.range 1 n);
  clearBelow = bits: value: value - value / pow2 bits * pow2 bits == 0;
  ipv4Range = r: let
    m = builtins.match "([0-9]+)\\.([0-9]+)\\.([0-9]+)\\.([0-9]+)/([0-9]+)" r;
    n = map lib.toInt m;
    octets = lib.take 4 n;
    len = lib.elemAt n 4;
  in m != null && lib.all (s: builtins.match "0|[1-9][0-9]{0,2}" s != null) m
    && lib.all (o: o <= 255) octets && len <= 32
    && clearBelow (32 - len) (lib.foldl' (a: o: a * 256 + o) 0 octets);
  ipv6Range = r: let
    m = builtins.match "([0-9A-Fa-f:]+)/(0|[1-9][0-9]{0,2})" r;
    len = lib.toInt (lib.elemAt m 1);
    halves = lib.splitString "::" (lib.head m);
    groupsOf = s: if s == "" then [ ] else lib.splitString ":" s;
    left = groupsOf (lib.head halves);
    right = groupsOf (lib.elemAt halves 1);
    gap = 8 - lib.length left - lib.length right;
    groups = if lib.length halves == 1 then left else left ++ lib.genList (_: "0") gap ++ right;
  in m != null && len <= 128
    && (lib.length halves == 1 || (lib.length halves == 2 && gap >= 1))
    && lib.length groups == 8
    && lib.all (g: builtins.match "[0-9A-Fa-f]{1,4}" g != null) groups
    && lib.all lib.id (lib.imap0
      (i: g: clearBelow (lib.max 0 (lib.min 16 (16 * (i + 1) - len))) (lib.fromHexString g))
      groups);
  unknownNetworks = lib.filter (n: !(meshRanges ? ${n})) networks;
  badRanges = lib.filter (r: !(ipv4Range r || ipv6Range r)) allowFrom;
in {
  config = lib.mkMerge [ {
    # Checked whether or not remoteShell is on, so a typo is found when it is
    # written and not on the day the route is turned on.
    assertions = [
      {
        assertion = unknownNetworks == [ ];
        message = "sc.remoteShell.networks: ${lib.concatStringsSep ", " unknownNetworks} is not a network fleet knows (${lib.concatStringsSep ", " (lib.attrNames meshRanges)})";
      }
      {
        assertion = badRanges == [ ];
        message = "sc.remoteShell.allowFrom: ${lib.concatStringsSep ", " badRanges} is not an address range in CIDR form with no host bits set (192.0.2.0/24, 2001:db8::/32); sshd would refuse its whole configuration";
      }
    ];
    warnings = lib.optional (networks == [ ] && allowFrom != [ ])
      "sc.remoteShell.allowFrom does nothing while sc.remoteShell.networks is empty: sshd admits logins from any address.";
  } (lib.mkIf cfg.features.remoteShell {
    # mosh-server refuses to start without a UTF-8 locale (the sshd block
    # below has the measurement), and a client may forward none. A host that
    # names no locale of its own gets this one; sc.locale.lang on the host
    # wins (2026-12-13: the locale stopped being a literal in home/shell.nix).
    sc.locale.lang = lib.mkDefault "en_US.UTF-8";

    # ── sshd hardening ────────────────────────────────────────────────────────
    # /etc/ssh/sshd_config on macOS 27 ends with `Include /etc/ssh/sshd_config.d/*`
    # (verified by reading the file on the personal Mac, 2026-09-20), and that directory
    # already holds four entries: nix-darwin's 099-host-keys.conf and
    # 100-nix-darwin.conf, Apple's 100-macos.conf (`UsePAM yes`,
    # `AcceptEnv LANG LC_*`, the crypto include) and nix-darwin's
    # 101-authorized-keys.conf. Two consequences decide this file:
    #
    #   * sshd keeps the FIRST value set for a keyword, so a file sorting
    #     BEFORE this one wins. 100-system-config.conf sorts after
    #     100-macos.conf and 100-nix-darwin.conf, and neither of them sets any
    #     keyword below -- checked by reading both. If Apple ever adds
    #     `PasswordAuthentication yes` to its file, this one has to be
    #     renumbered below 100, not edited.
    #   * `UsePAM yes` means a password still gets in through the
    #     keyboard-interactive path even with PasswordAuthentication off, which
    #     is why KbdInteractiveAuthentication is turned off beside it rather
    #     than assumed.
    #
    # environment.etc renders this as a symlink into /etc/static; sshd reads
    # symlinked INCLUDE files happily (099-host-keys.conf and
    # 100-nix-darwin.conf are already symlinks and are in force). The symlink
    # aversion in 101-authorized-keys.conf is about the authorized_keys file,
    # not about config includes.
    environment.etc."ssh/sshd_config.d/100-system-config.conf".text = ''
      # Managed by hosts/common/remote-shell.nix -- edits here are overwritten.
      # sshd's listener is launchd's and binds EVERY interface, so the mesh is
      # the intended route, not a boundary. These three lines are what actually
      # limits an always-on sshd; the module header has the whole trade.

      # Keys only. Both are needed: UsePAM (Apple's 100-macos.conf) routes a
      # password through keyboard-interactive, which PasswordAuthentication
      # alone does not close.
      PasswordAuthentication no
      KbdInteractiveAuthentication no

      # Nothing logs in as root; the flake's own account is the only one that
      # has any business here, and every path this flake computes is built
      # from that name (see pending-setup's account check).
      PermitRootLogin no
      ${allowUsers}

      # mosh-server REFUSES to start without a UTF-8 locale -- measured on
      # the personal Mac 2026-09-20 with LANG and LC_ALL cleared: "mosh-server needs a
      # UTF-8 native locale to run ... the local environment (LC_ALL=)
      # specifies the character set US-ASCII". Two independent belts, because
      # an ssh command shell inherits neither the login session's locale nor
      # the terminal emulator's: the client may forward its own (this line,
      # which Apple's 100-macos.conf also carries -- AcceptEnv is a multivalue
      # keyword, so declaring it here makes it independent of Apple's file
      # rather than conflicting with it), and home/shell.nix exports sc.locale.lang
      # (set above unless the host names its own) as LANG into ~/.zshenv, so a
      # client that forwards nothing still lands in UTF-8.
      AcceptEnv LANG LC_*
    '' + lib.optionalString cfg.features.phoneApproval ''

      # A phone that drops off the network leaves its `approvals watch` running
      # and holding the lock, and a sudo then waits its whole timeout for it.
      # sshd asks every 15 s and closes after three unanswered, which frees
      # the lock within about a minute (sc.features.phoneApproval).
      ClientAliveInterval 15
      ClientAliveCountMax 3
    '';

    # ── Remote Login on, and the firewall out of mosh's way ───────────────────
    # mkAfter, like the host blocks (they merge at 1500, pending-setup at 1600),
    # so this prints inside the switch's own report rather than after the
    # closing summary.
    system.activationScripts.postActivation.text = lib.mkAfter ''
      # ── Remote Login (SSH) ────────────────────────────────────────────────
      # macOS has no declarative toggle for Apple's sshd, so assert it
      # idempotently and always report a state.
      #
      # TWO WRITE PATHS, tried in this order, and the order is the point.
      #
      #   1. launchd directly. Remote Login is the com.openssh.sshd system
      #      daemon, socket-activated from /System/Library/LaunchDaemons/ssh.plist
      #      (read on the personal Mac 2026-09-20: Label com.openssh.sshd, inetdCompatibility,
      #      a "ssh" Sockets listener, and `Disabled => true` in the plist
      #      itself). `launchctl enable system/<label>` writes launchd's
      #      override database, which outranks that Disabled key; `launchctl
      #      bootstrap system <plist>` then loads the job. Both need ROOT --
      #      which activation is -- and neither touches TCC-gated storage: the
      #      override database is root-owned launchd state, not a protected
      #      container. This is the path that works on a Mac whose terminal was
      #      never granted Full Disk Access. NOT EXECUTED HERE: this repo's
      #      sessions cannot run as root, so the claim rests on the plist, on
      #      launchctl's documented domain semantics and on the READ already
      #      being known to work without FDA (below); the first switch that
      #      lands this on a Mac with Remote Login off is what proves it, and
      #      `pending` names it if it did not take.
      #   2. `/usr/sbin/systemsetup -setremotelogin on`, which is FDA-gated --
      #      measured in the fresh-Mac VM harness, and the
      #      reason the VM harness provisions Remote Login through tart's
      #      options instead. Kept as the fallback because it is also what the
      #      Sharing pane itself drives, so it sets the state a human would
      #      recognise.
      #
      # The READ stays on launchctl in both cases. Reading through systemsetup
      # made this fall silent whenever FDA was missing, which looked like "did
      # nothing" -- the trap the personal Mac block this replaces already recorded.
      # The mark the off branch below acts on (act_remote_login_mark says why).
      # shellcheck source=/dev/null
      . ${scriptsDir}/lib/activation-root.sh
      act_remote_login_mark
      if /bin/launchctl print system/com.openssh.sshd >/dev/null 2>&1; then
        echo "  Remote Login (SSH): already on"
      else
        # `launchctl enable` on an already-enabled job is a successful no-op,
        # and the bootstrap is guarded by the print above, so a switch on a Mac
        # that already has Remote Login on does no work at all.
        /bin/launchctl enable system/com.openssh.sshd >/dev/null 2>&1 || true
        /bin/launchctl bootstrap system /System/Library/LaunchDaemons/ssh.plist >/dev/null 2>&1 || true
        if /bin/launchctl print system/com.openssh.sshd >/dev/null 2>&1; then
          echo "  Remote Login (SSH) enabled through launchd (no Full Disk Access needed)"
        elif /usr/sbin/systemsetup -setremotelogin on >/dev/null 2>&1; then
          echo "  Remote Login (SSH) enabled through systemsetup"
        else
          echo "  WARNING: could not enable Remote Login — the phone's mosh/tmux route cannot reach this Mac"
          echo "    (launchd refused and systemsetup is FDA-gated: grant Full Disk Access to your"
          echo "     terminal — grant-fda — and re-run nix-switch, or toggle System Settings >"
          echo "     General > Sharing > Remote Login). 'pending' will keep naming this."
        fi
      fi

      # ── Application firewall: let mosh-server bind its UDP port ───────────
      # mosh gives each session one UDP port from 60000-61000, chosen by
      # mosh-server and handed back to the client over the ssh channel. macOS's
      # application firewall filters by BINARY, not by port, so when it is on,
      # an unlisted mosh-server is silently blocked and the client hangs at
      # "mosh: Connecting...".
      #
      # READ IT THROUGH socketfilterfw, NOT through the plist (corrected
      # 2026-09-20 by the PR #28 review). /Library/Preferences/com.apple.alf
      # DOES NOT EXIST on macOS 27: `defaults read` answers "Domain
      # 'com.apple.alf' not found", rc 1, for the key AND for the whole domain.
      # The first version of this block read that key and treated a failed read
      # as "firewall off" -- which is right today by accident and wrong the
      # moment the user turns the firewall ON, because the domain would still
      # be absent, the allow rule would never be added, and mosh would hang at
      # exactly the point this block exists to prevent, with no diagnostic. The
      # supported query needs no root and parses cleanly (measured on the personal Mac:
      # "Firewall is disabled. (State = 0)", rc 0). A read that yields NO
      # number is UNKNOWN and says so -- never silently "off".
      # 0 = off, 1 = on for unsigned/unlisted, 2 = block all incoming.
      alf_state="$(/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate 2>/dev/null \
        | sed -n 's/.*State = \([0-9][0-9]*\).*/\1/p' | head -1 || true)"
      if [ -z "$alf_state" ]; then
        echo "  NOTE: could not read the application firewall state — if it is on, mosh-server needs an"
        echo "  NOTE: allow rule: /usr/libexec/ApplicationFirewall/socketfilterfw --add '${moshServer}' --unblockapp '${moshServer}'"
      fi
      case "$alf_state" in
        1|2)
          # Every read below ends in `|| true`: the real /run/current-system/
          # activate runs under `set -e` AND `set -o pipefail`, so one failing
          # socketfilterfw read would otherwise abort the whole activation,
          # possibly halfway through rewriting the rule.
          #
          # What the firewall list says about the CURRENT mosh-server, read
          # from `--listapps` ("N : <path> " then "(Allow incoming
          # connections)" on the next line) -- never from `--getappblocked`,
          # which answers "permitted" for ANY path, listed or not, existing or
          # not (measured on this Mac, 2026-10-07: a store jq, /nonexistent/foo
          # and the listed mosh-server all said permitted). The first match
          # wins, so a path listed twice still reads as one state.
          mosh_rule_awk='
            /^[0-9]+ : / { p = $0; sub(/^[0-9]+ : /, "", p); sub(/ +$/, "", p); hit = (p == want); next }
            hit { print ($0 ~ /Allow/ ? "allow" : "block"); exit }'
          mosh_rule_state() {
            { /usr/libexec/ApplicationFirewall/socketfilterfw --listapps 2>/dev/null || true; } \
              | awk -v want="${moshServer}" "$mosh_rule_awk" || true
          }
          # A firewall payload from MDM (Jamf on the work Mac, measured
          # 2026-10-26) makes socketfilterfw refuse EVERY write, root or not,
          # with "Firewall settings cannot be modified from command line on
          # managed Mac computers." and rc 0; the profile sync also drops every
          # entry it did not declare, which is how mosh-server's rule vanished.
          # Only the tool's own answer is trusted: when the payload goes away
          # the next switch adds the rule again with no change here.
          fw_managed=
          mosh_allow() {
            mosh_allow_out="$( { /usr/libexec/ApplicationFirewall/socketfilterfw --add "$1" 2>&1 || true
              /usr/libexec/ApplicationFirewall/socketfilterfw --unblockapp "$1" 2>&1 || true; } )"
            case "$mosh_allow_out" in *"managed Mac"*) fw_managed=1 ;; esac
          }
          # The daemon answers over XPC, so give the list a moment to settle:
          # up to three reads a second apart, no sleep after the last one.
          mosh_settle() {
            for try in 1 2 3; do
              mosh_rule="$(mosh_rule_state)"
              [ "$mosh_rule" = allow ] && return 0
              [ "$try" -lt 3 ] && /bin/sleep 1
            done
            return 1
          }
          # Rules left by an OLDER mosh store path (any /nix/store/<hash>-mosh-*).
          stale_rules="$({ /usr/libexec/ApplicationFirewall/socketfilterfw --listapps 2>/dev/null || true; } \
            | awk -v want="${moshServer}" '
              /^[0-9]+ : / { p = $0; sub(/^[0-9]+ : /, "", p); sub(/ +$/, "", p)
                if (p != want && p ~ /^\/nix\/store\/[^\/]+-mosh-[^\/]+\/bin\/mosh-server$/) print p }' || true)"
          # mosh starts its server as `ssh host -- mosh-server new ...`, so a
          # running session's command line is "mosh-server new ..." and never
          # carries the store path: match the process NAME, which is
          # conservative (any mosh-server counts) and right for one launched
          # by name. A stale rule is only removed while none runs, so a
          # `nix-switch` typed inside a phone's mosh session cannot pull the
          # rule from under the session carrying it.
          mosh_running=
          if /usr/bin/pgrep -x mosh-server >/dev/null 2>&1; then mosh_running=1; fi

          mosh_rule="$(mosh_rule_state)"
          if [ "$mosh_rule" != allow ]; then
            # Add first, and touch nothing else if that is enough.
            mosh_allow "${moshServer}"
            if [ -n "$fw_managed" ]; then
              # Nothing on this Mac can change it, so no WARNING and no hand
              # fix: `pending` names it, with the route that still works.
              echo "  Firewall: managed by an MDM profile, mosh-server cannot be allowed from this Mac (pending has the details)"
            else
              if ! mosh_settle && [ -n "$stale_rules" ] && [ -z "$mosh_running" ]; then
                # WHY A STALE RULE HAS TO GO. The firewall keys a bare executable
                # by its code-signing IDENTIFIER ("mosh-server", the same for
                # every store path), not by path. Measured 2026-10-07 in the
                # unified log (`log show --predicate 'process ==
                # "socketfilterfw"'`): after a nixpkgs bump moved mosh-server
                # from pdgm...-mosh-1.4.0 to mz9bc...-mosh-1.4.0 (different
                # cdhash, same identifier), every `--add <new path>` logged
                # "FilterMessageHandler updating existing app by bundle id {
                # bundleid = mosh-server; path = <the OLD path> }" and "update
                # success", and `--listapps` kept showing only the old path. The
                # add "worked" but the new path never appeared, so the old check
                # (grep the path in --listapps) failed on every switch and printed
                # the warning although nothing had errored. Whether the merged
                # entry covers the new cdhash no read-only call can show, so when
                # the plain add did not make the current path appear, the stale
                # entry is removed and the add repeated: the end state is one
                # entry whose path is the current binary, which can be read.
                removed=
                for old in $stale_rules; do
                  if /usr/libexec/ApplicationFirewall/socketfilterfw --remove "$old" >/dev/null 2>&1; then
                    removed="$removed $old"
                    echo "  Firewall: removed the stale mosh-server rule for $old"
                  fi
                done
                mosh_allow "${moshServer}"
                if ! mosh_settle; then
                  # Never leave mosh newly blocked: put back what was removed
                  # (while the old binary still exists) and report.
                  for old in $removed; do
                    if [ -e "$old" ]; then
                      mosh_allow "$old"
                      echo "  WARNING: restored the previous mosh-server rule for $old"
                    fi
                  done
                fi
              fi
              if [ "$mosh_rule" = allow ]; then
                # State 2 is "Block all incoming connections", which OVERRIDES the
                # per-application allow list, so the rule is recorded and ready
                # but mosh is still blocked. Saying "allowed" there would be a
                # lie the user only discovers as a hang.
                if [ "$alf_state" = 2 ]; then
                  echo "  Firewall: mosh-server allow rule recorded, but it has no effect yet"
                else
                  echo "  Firewall: mosh-server allowed (UDP 60000-61000, one port per session)"
                fi
              else
                # nix-switch's renderer shows an indented line only when it
                # carries WARNING, so every line the owner must act on does.
                # A running mosh-server holds the old rule in place, and that
                # merged rule likely still covers live sessions, so the headline
                # says what is known (not updated) rather than "will hang".
                if [ -n "$mosh_running" ] && [ -n "$stale_rules" ]; then
                  echo "  WARNING: mosh-server's firewall rule was not updated while a mosh session runs; new sessions may hang at 'Connecting...'"
                  echo "  WARNING: re-run nix-switch once it has ended (pkill -x mosh-server clears dead ones), or run:"
                else
                  echo "  WARNING: the firewall is on and mosh-server could not be allowed — mosh will hang at 'Connecting...'"
                  echo "  WARNING: to fix it by hand, run:"
                fi
                for old in $stale_rules; do
                  echo "  WARNING:   sudo /usr/libexec/ApplicationFirewall/socketfilterfw --remove '$old'"
                done
                echo "  WARNING:   sudo /usr/libexec/ApplicationFirewall/socketfilterfw --add '${moshServer}'"
                echo "  WARNING:   sudo /usr/libexec/ApplicationFirewall/socketfilterfw --unblockapp '${moshServer}'"
                echo "  WARNING: then check: /usr/libexec/ApplicationFirewall/socketfilterfw --listapps | grep -A1 '${moshServer}'  (expect Allow incoming connections)"
              fi
            fi
          elif [ -z "$mosh_running" ]; then
            # Listed and allowed: only a leftover from an older store path can
            # still need work, and it is cheap to drop while nothing runs it.
            for old in $stale_rules; do
              if /usr/libexec/ApplicationFirewall/socketfilterfw --remove "$old" >/dev/null 2>&1; then
                echo "  Firewall: removed the stale mosh-server rule for $old"
              fi
            done
          fi
          if [ "$alf_state" = 2 ]; then
            echo "  WARNING: the application firewall is in BLOCK-ALL mode, which overrides every allow rule —"
            echo "    the phone's mosh route cannot work until 'Block all incoming connections' is turned off"
            echo "    (System Settings > Network > Firewall > Options). Remote Control needs nothing of this."
          fi
          ;;
      esac
    '';
  })
  # ── The toggle turned off ────────────────────────────────────────────────────
  # Without this the drop-in above disappears and sshd stays: password login on
  # every network. act_remote_login_release (lib/activation-root.sh) turns
  # Remote Login off once, only on a Mac a switch with the toggle on has
  # marked, and warns on every switch while it cannot. A Mac that never had
  # the toggle on is not touched.
  (lib.mkIf (!cfg.features.remoteShell) {
    system.activationScripts.postActivation.text = lib.mkAfter ''
      # shellcheck source=/dev/null
      . ${scriptsDir}/lib/activation-root.sh
      ${actRun "remote-login-release"} act_remote_login_release
    '';
  }) ];
}
