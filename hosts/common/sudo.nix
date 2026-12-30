# sudo authentication: the PAM stack (the owner's phone, then Apple Watch, then
# Touch ID, then the password) and the root job that reaps Claude's session sudo grant at its
# deadline.
#
# The PAM stack is managed only where sc.features.sudoTouchId is on (2026-12-20;
# until then it was written on every host and the Watch module was built into
# every closure, whatever the toggles said, so a stranger's Mac had a root
# install check it had no way to switch off). With it off this file adds
# nothing to /etc/pam.d, builds no PAM module and names none; the session
# grant's reaper at the end is independent of it.
{ config, lib, pkgs, scriptsDir, owner, hostname, ... }:
let
  cfg = config.security.pam.services.sudo_local;
  touch = config.sc.features.sudoTouchId;
  watch = config.sc.features.watchIdSudo;
  phone = config.sc.features.phoneApproval;
  # Seconds a request waits for the phone before the next line decides.
  # helpers/pam_fleet_approve.m holds it to 10..120.
  phoneTimeout = 90;
  approveRule = "/etc/sudoers.d/zz-fleet-phone-approve";
  approveModule = "${pkgs.pam-fleet-approve}/lib/pam/pam_fleet_approve.so";
  # Removes directories any account can write in. rm stays on one volume (-x):
  # a user can mount a disk image on a folder of their own in there, and
  # rm -rf as root emptied it (reproduced 2026-12-28). Nothing here stops the
  # switch, which activation's set -e would otherwise do.
  approveRemove = names: ''
    # shellcheck disable=SC2043 # one name with the feature on, more with it off
    for d in ${names}; do
      p=/var/db/fleet-approve/$d
      [ -d "$p" ] || continue
      if ! { here="$(/usr/bin/stat -f %d "$p")" && above="$(/usr/bin/stat -f %d "$p/..")" && [ -n "$here" ] && [ -n "$above" ]; }; then
        printf >&2 'WARNING: phone approval: cannot tell which volume %s is on, so it is left as it is\n' "$p"
      elif [ "$here" != "$above" ]; then
        printf >&2 'WARNING: phone approval: %s is a mount point, so it is left as it is\n' "$p"
      else
        { /bin/chmod 0700 "$p" && /bin/rm -rfx "$p"; } \
          || printf >&2 'WARNING: phone approval: could not remove %s: see what is in it\n' "$p"
      fi
    done
  '';
  # Seconds an unanswered Watch prompt may hold sudo before the line gives up
  # and Touch ID, then the password, decide (issue #197: no hang). Read by
  # helpers/pam_watchid_local.m.
  watchTimeout = 30;
  watchModule = "${pkgs.pam-watchid-local}/lib/pam/pam_watchid_local.so";
  reattachModule = "${pkgs.pam-reattach}/lib/pam/pam_reattach.so";
  # The load check built beside the Watch module
  # (helpers/pam_watchid_local_load.c); the guard below runs it on every host
  # that manages sudo_local, the Watch line on or off, which is why the
  # Watch module's derivation is in such a host's closure even with
  # watchIdSudo off. Only sudoTouchId off leaves it out.
  loadCheck = "${pkgs.pam-watchid-local}/libexec/pam_watchid_local_load";
  sudoLocal = lib.concatLines (
    [ "auth       optional       ${reattachModule} ignore_ssh" ]
    # Before the Watch and Touch ID: an owner who is away must not sit behind
    # their timeouts, and with no phone listening it costs nothing.
    ++ lib.optional phone "auth       sufficient     ${approveModule} timeout=${toString phoneTimeout} host=${hostname}"
    ++ lib.optional watch "auth       sufficient     ${watchModule} timeout=${toString watchTimeout}"
    ++ [ "auth       sufficient     pam_tid.so" ]
  );
in
{
imports = [ ./launchd-names.nix ];   # names the grant reaper's daemon
config = lib.mkMerge [
(lib.mkIf touch {
  # /etc/pam.d/sudo is Apple's and includes sudo_local first, so this file
  # runs before pam_smartcard and the password (pam_opendirectory, `required`).
  # Every line here is `optional` or `sufficient`, so no module's ANSWER can
  # turn a correct password into a refusal. A module that will not LOAD can
  # (review round 3, M1): Apple's OpenPAM fails pam_start for the whole sudo
  # service when any line's module fails to load, whatever its control flag,
  # and sudo calls pam_start before it checks NOPASSWD, so every sudo fails
  # ("unable to initialize PAM"): the password, `nix-switch --gui-auth`'s
  # one-shot rule and Claude's grant alike. Three load tests keep that from
  # shipping: the overlay's install check, on the bytes that ship (a failure
  # fails the whole system build on the Mac that builds it, which keeps the
  # generation it has: the safe outcome; `sc.features.sudoTouchId = false`
  # for that host (with `watchIdSudo = false` where a role turns that on: it
  # requires this one) is the way through, since the load check the guard runs is
  # built with the Watch module and so stays with watchIdSudo off),
  # test/watch-auth against the store
  # build, and the activation guard below. If it happens anyway (a macOS
  # update after the switch), the way back does not go through sudo:
  #   osascript -e 'do shell script "/bin/rm -f /etc/pam.d/sudo_local" with administrator privileges'
  # An administrator dialog (SecurityAgent, not sudo's PAM service) removes
  # the file, which is the state the activation guard below leaves: OpenPAM
  # reads a missing included file as empty, and Apple's smartcard and
  # password lines run again. Then fix the module or set
  # `sc.features.sudoTouchId = false` together with `watchIdSudo = false`
  # (the Watch toggle requires the other) and switch; the switch writes
  # or drops the file accordingly. pam_reattach carries the same exposure, and is the more fragile
  # (it binds libxpc's undocumented xpc_pipe_* calls and nixpkgs' libpam at
  # load), so the suite and activation load it too (review round 4, L3).
  #
  #   pam_reattach ignore_ssh   puts a tmux or zellij pane's sudo back into
  #                             the user's GUI bootstrap namespace, so Touch ID
  #                             and the Watch can reach it. With ignore_ssh it
  #                             leaves sessions with SSH_* set alone, so a
  #                             remote sudo is never handed to the console's
  #                             LocalAuthentication.
  #   pam_watchid_local         (watchIdSudo hosts only) asks LocalAuthentication
  #                             for "Touch ID or Apple Watch" in one sheet,
  #                             behind a guard that answers PAM_IGNORE for any
  #                             session that is not local and graphical or has
  #                             no controlling terminal
  #                             (helpers/pam_watchid_local.m, which also names
  #                             the one remote case it cannot see: a phone client into
  #                             a tmux pane opened at the Mac). With the lid
  #                             shut and a Watch in range it is the Watch. With
  #                             no Watch in range, canEvaluatePolicy refuses at
  #                             once (measured 2026-10-21 on the work Mac,
  #                             docked, lid closed: code -11, "No companion
  #                             device was discovered") and nothing is shown.
  #                             A sheet nobody answers is taken down after
  #                             `timeout=` seconds and the next line decides.
  #                             It also stands aside for a PAM user who is not
  #                             the console's (targetpw, rootpw, `su` first).
  #   pam_fleet_approve         (phoneApproval hosts only) writes a one-time
  #                             request and waits for an enrolled phone to
  #                             sign it, only while that phone is listening;
  #                             every other path is PAM_IGNORE at once
  #                             (helpers/pam_fleet_approve.m,
  #                             docs/phone-approval.md). Unlike the Watch it
  #                             answers a remote or tty-less sudo too: the
  #                             approval is for the exact request, and it asks
  #                             nobody at this Mac.
  #   pam_tid                   Touch ID: the lid's sensor or a Magic Keyboard's.
  #                             It refuses without UI in a remote session
  #                             ("UI not available" in its own strings). With
  #                             a sensor in reach, cancelling the Watch sheet
  #                             (which offered Touch ID too) brings a second,
  #                             Touch-ID-only sheet from this line before the
  #                             password: the cost of keeping Touch ID on a
  #                             host whose Watch line is turned off.
  #
  # Why `text` and not the module's flags: nix-darwin writes them in a fixed
  # order, reattach then pam_tid then pam_watchid, and the owner asked for the
  # Watch first. With the flags left false the module contributes nothing, and
  # mkForce makes this the file's only definition. The assertion turns a flag
  # set later into an evaluation error rather than a silent no-op.
  #
  # NOT AT RISK of a hang, measured 2026-09-20: `sudo -n` never runs these
  # lines ("a password is required", exit 1), so nix-switch's checks,
  # install-apps' ensure_sudo and claude-sudo-session's probe cannot wait on
  # the Watch. It does still call pam_start, which loads every module named
  # here (the load failure above). The administrator dialogs of
  # `nix-switch --gui-auth` and the grant are SecurityAgent and never read
  # this file, but what each then installs is a sudoers rule that sudo
  # reaches only through pam_start.
  security.pam.services.sudo_local.text = lib.mkForce sudoLocal;

  # The activation guard (review round 3, M1; round 4, H1 and L3; round 5,
  # M1). The build's install check loads the Watch module on the Mac that
  # builds it, but a module built before a macOS update, or on another macOS,
  # gets no such check, and nothing at build time loads pam_reattach. So
  # before /etc/static moves, every store path that the sudo_local about to
  # be linked names is loaded the way OpenPAM loads it: the Watch module also
  # called (with SSH_CONNECTION set, which it answers PAM_IGNORE at once:
  # nothing is shown), pam_reattach only resolved (scripts/lib/pam-load.sh,
  # which `pending` shares). If any fails, /etc/pam.d/sudo_local is REMOVED
  # right after nix-darwin links it: both lines are in that one file, and
  # dropping only the broken one would mean a file of activation's own making
  # (below). A missing sudo_local is stock macOS (Apple ships only
  # sudo_local.template, and OpenPAM reads the missing include as empty), so
  # sudo asks for the password through Apple's own lines, the switch says so,
  # and `pending` lists it until a switch whose modules load links it again.
  #
  # Two callers run this text, so the modules are read at run time from
  # "$systemConfig/etc/pam.d/sudo_local", the file the etc step links, never
  # baked in from this generation (round 5, M1). `activate` sets systemConfig
  # to its own generation. nix-darwin's boot-time activate-system daemon runs
  # the same etc step at every boot with systemConfig read from the system
  # PROFILE, and nix-switch (like darwin-rebuild) sets the profile before
  # `activate` runs while the daemon is replaced only at activate's launchd
  # step. A switch that stops in between (the secrets gate, Ctrl-C, power
  # loss) leaves the old daemon linking the new generation's file at the next
  # boot: with baked-in paths it tested its own modules and linked the other
  # file untested. Reading the file it links, it tests exactly that. The
  # load check is this generation's; it dlopens whatever path it is given. A
  # side effect: when profile and daemon agree, the reboot a macOS update
  # ends with re-runs the guard, which removes a module that stopped loading
  # without the administrator-dialog repair (unless nix-darwin's etc check
  # stops first on an /etc file the update rewrote).
  #
  # Removed, not replaced (round 4, H1). Round 3 linked a Watch-less file
  # instead, recognised by its hash, but that file names this generation's
  # pam_reattach path, so no other generation's hash table knows it. The next
  # switch's etc-preflight (or an older generation's, on a rollback) found
  # unknown bytes, moved them aside and linked /etc/static's copy, which at
  # that moment is still the full file naming the module that failed, and
  # the very next line of activate runs sudo: every sudo locked out, NOPASSWD
  # included. A missing file is skipped by every generation's etc-preflight
  # and by nix-darwin's own check, and the next switch's etc step links it as
  # on a fresh Mac: after its own load test in a generation of this design,
  # untested in one from before #215, which has no guard and links its own
  # file as it always did. So when a module stops loading, fix forward: a
  # rollback to a generation from before #215 relinks its own pam_reattach,
  # which a macOS update that broke this one has broken too (round 5, L1).
  #
  # The link and the removal are in the same etc step and nothing between
  # them runs sudo (preActivation's `sudo -u` runs earlier, against the
  # previous generation's file; home-manager's later). Between the two, from
  # the moment /etc/static moves, sudo_local names the module that failed,
  # so an EXIT trap removes it if activate stops there instead (review round
  # 4, L1: a `set -e` failure in nix-darwin's linking loop, Ctrl-C, SIGTERM;
  # not SIGKILL or power loss, which the next boot's guard covers); activate
  # sets no other trap. test/watch-auth/generations.sh runs this etc step, as
  # evaluated, across generations and at boot, with the real etc-preflight.sh
  # against a scratch /etc (the marker comments and sudoLocalDir are for that).
  system.activationScripts.etc.text = lib.mkMerge [
    (lib.mkBefore ''
      # sudo_local load guard, before (hosts/common/sudo.nix)
      sudoLocalDir=/etc/pam.d
      sudoLocalLoads=1
      # shellcheck source=/dev/null
      . ${scriptsDir}/lib/pam-load.sh
      if ! pam_refused ${loadCheck} "$systemConfig/etc/pam.d/sudo_local" >/dev/null; then
        sudoLocalLoads=0
        trap 'rm -f "$sudoLocalDir/sudo_local"' EXIT
      fi
    '')
    (lib.mkAfter ''
      # sudo_local load guard, after (hosts/common/sudo.nix)
      if [ "$sudoLocalLoads" = 0 ]; then
        rm -f "$sudoLocalDir/sudo_local"
        trap - EXIT
        printf >&2 '%s\n' "WARNING: a module /etc/pam.d/sudo_local names does not load on this Mac (the load check named it above), so the file was removed: sudo asks for the password (Apple's own lines) until a switch whose modules load; fix forward, since a rollback to a generation from before #215 links its own pam_reattach unguarded; \`pending\` lists it"
      fi
    '')
  ];

  assertions = [{
    assertion = !(cfg.touchIdAuth || cfg.watchIdAuth || cfg.reattach);
    message = ''
      hosts/common/sudo.nix writes /etc/pam.d/sudo_local itself (the Watch must
      come before pam_tid), so security.pam.services.sudo_local.{touchIdAuth,
      watchIdAuth,reattach} would do nothing. Use sc.features.watchIdSudo to
      turn the Watch line on or off for a host, or turn sc.features.sudoTouchId
      off to leave sudo's PAM stack to those options.
    '';
  }];
})

# The state directory of the phone's approvals. Root owns all of it: the module
# writes requests/ for the invoking user to read, the user drops an answer in
# responses/ (sticky and writable, not listable) and a lock in listeners/, and
# only root writes approvers/, the keys that may approve.
#
# ONE APPROVAL IS ONE COMMAND: sudo's own memory of an authentication (five
# minutes, per terminal or parent process) would otherwise let whatever asks
# next ride on it, so `Defaults timestamp_timeout=0` goes in with the feature
# unless sc.phoneApproval.sudoRemembers says not. visudo reads the file under a
# name sudo skips before it takes the real one, and where it will not have it
# the listeners' directory goes, which leaves the phone unasked.
(lib.mkIf (touch && phone) {
  environment.systemPackages = [ pkgs.fleet-approver ];
  system.activationScripts.postActivation.text = lib.mkAfter (''
    # ── Phone approval of sudo (sc.features.phoneApproval) ──
    approveNew=0
    [ -d /var/db/fleet-approve/listeners ] || approveNew=1
    /bin/mkdir -p /var/db/fleet-approve/approvers /var/db/fleet-approve/requests \
      /var/db/fleet-approve/responses /var/db/fleet-approve/listeners
    /usr/sbin/chown root:wheel /var/db/fleet-approve /var/db/fleet-approve/approvers \
      /var/db/fleet-approve/requests /var/db/fleet-approve/responses /var/db/fleet-approve/listeners
    /bin/chmod 0755 /var/db/fleet-approve /var/db/fleet-approve/approvers /var/db/fleet-approve/requests
    /bin/chmod 1733 /var/db/fleet-approve/responses
    /bin/chmod 1777 /var/db/fleet-approve/listeners
  '' + (if config.sc.phoneApproval.sudoRemembers then ''
    /bin/rm -f ${approveRule}
  '' else ''
    /bin/mkdir -p /etc/sudoers.d
    printf '%s\n' '# fleet, sc.features.phoneApproval: every sudo authenticates anew.' \
      'Defaults timestamp_timeout=0' >/etc/sudoers.d/.zz-fleet-phone-approve.new
    /usr/sbin/chown root:wheel /etc/sudoers.d/.zz-fleet-phone-approve.new
    /bin/chmod 0440 /etc/sudoers.d/.zz-fleet-phone-approve.new
    if /usr/sbin/visudo -cqf /etc/sudoers.d/.zz-fleet-phone-approve.new; then
      /bin/mv -f /etc/sudoers.d/.zz-fleet-phone-approve.new ${approveRule}
    else
      /bin/rm -f /etc/sudoers.d/.zz-fleet-phone-approve.new
      printf >&2 '%s\n' "WARNING: visudo refused the rule that makes sudo ask every time, so phone approval is off until a switch can install it"
      ${approveRemove "listeners"}
    fi
  '') + ''
    if [ "$approveNew" = 1 ]; then
      for f in /var/db/fleet-approve/approvers/*.pub; do
        [ -f "$f" ] || continue
        name="''${f##*/}"
        printf >&2 'WARNING: phone approval is on again, and this key can approve sudo on this Mac: %s %s\n' \
          "''${name%.pub}" "$(/usr/bin/ssh-keygen -l -E sha256 -f "$f" 2>/dev/null | /usr/bin/awk '{ print $2 }')"
      done
    fi
    # ── end of phone approval ──
  '');
})

# Off: the rule goes, and so does everything in the state directory but the
# enrolled keys, so that nothing waits there for a module sudo no longer loads.
(lib.mkIf (!(touch && phone)) {
  system.activationScripts.postActivation.text = lib.mkAfter ''
    # ── Phone approval of sudo is off ──
    /bin/rm -f ${approveRule}
    ${approveRemove "requests responses listeners"}
    # ── end of phone approval ──
  '';
})

# nix-darwin manages sudo_local by default, writing an empty file when no
# flag is set, and edits /etc/pam.d/sudo to include it. Without sudoTouchId
# this flake leaves the file alone unless the host turns on one of
# nix-darwin's own flags (touchIdAuth, watchIdAuth, reattach), which then
# work as that module documents. A file an earlier generation linked is
# removed by the etc step's sweep of dangling /etc/static links.
(lib.mkIf (!touch) {
  security.pam.services.sudo_local.enable =
    lib.mkDefault (cfg.touchIdAuth || cfg.watchIdAuth || cfg.reattach);
})

{
  # Claude's session sudo grant (scripts/claude-sudo-session.sh) is the one
  # file in /etc/sudoers.d that the flake does not write: a hook installs it
  # after one administrator dialog. Its rule carries NOTAFTER=<deadline>, so
  # sudo itself stops honouring it at the deadline, through reboots and
  # whether or not any hook ever runs again (review F15). This job removes the
  # dead file. Being past its deadline, the grant can no longer remove itself
  # with `sudo -n rm`. The job also removes a grant written before the
  # deadline existed, once its mtime is older than the 1 h cap, and holds
  # every NOTAFTER to that same cap, the hook having chosen it. RunAtLoad
  # sweeps after every boot and switch; every 5 minutes after that.
  # The reaper of the grant claude-sudo-session writes, so Claude Code's.
  launchd.daemons.claude-sudo-expire = lib.mkIf (config.sc.features.claudeCode && config.sc.features.claudeSudoSession) {
    script = ''
      exec /bin/bash ${scriptsDir}/claude-sudo-expire.sh
    '';
    serviceConfig = {
      Label = "${owner.labelPrefix}.claude-sudo-expire";
      StartInterval = 300;
      RunAtLoad = true;
      ProcessType = "Background";
      LowPriorityIO = true;
      # /var/log exists before launchd loads this job on a fresh Mac, which
      # /Library/Logs/system-config does not (that directory is made in
      # postActivation, after the daemons are loaded). The script prints only
      # when it removes something or cannot, so the file stays small.
      StandardOutPath = "/var/log/claude-sudo-expire.log";
      StandardErrorPath = "/var/log/claude-sudo-expire.log";
    };
  };
}
];
}
