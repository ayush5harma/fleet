# Activation script: runs as root on every `darwin-rebuild switch`.
#
# WHAT BELONGS HERE (2026-09-07). Only what genuinely needs root -- installer(8),
# `safaridriver --enable`, launchd kickstarts, /etc -- or the Full Disk Access
# grant the terminal running the switch carries (the FDA probe and the Safari
# preference writes behind it), plus pending-setup, whose whole point is to be
# the last thing on screen. Everything else that only needed the USER's context
# moved to home.activation: hosts/common/home/activation.nix holds the steps
# that belong to no other home module and explains the two rules those entries
# live by. A new step that only touches the user's home does NOT belong here.
#
# Inside ''...'' Nix strings, ${...} is interpolated by Nix at evaluation time;
# bash logic that needs runtime quoting is delegated to scripts/ files, which
# keeps the Nix strings unambiguous and the bash testable in isolation.
# `scriptsDir` (specialArgs, flake.nix) is the whole scripts/ tree as one store
# path, so those scripts can source siblings like lib/secrets.sh.
# `bootstrapScript` (flake.nix) is scripts/bootstrap.sh with its host list
# rendered from hosts/registry.nix: the copy published to iCloud below. That
# step is Nix-conditional on sc.features.bootstrapCopy (2026-12-13): the render
# refuses a registry whose hosts have different users, and a shell `false &&`
# still interpolated the script, so such a registry failed every host to
# evaluate whatever the toggle said. With the toggle off it is never forced.
#
# A step that can fail is `act_run <name> <command>`, written through
# activation-steps.nix so its name is checked against the step table at
# evaluation; scripts/lib/activation-steps.sh explains the classes, the record
# and the completion stamp. Never append `|| true` to one.
{ config, lib, pkgs, username, userHome, hostname, paths, repoSource, scriptsDir, bootstrapScript, sideProjects, ... }: let
  inherit (paths) icloud systemRepo secretsEnc ageKey installersCache;
  inherit (import ./activation-steps.nix { inherit lib; }) actRun actRunRequired requiredSteps;
  fleetBin = import ./home/fleet-bin.nix { inherit pkgs scriptsDir; };
  user = lib.escapeShellArg username;
  # act_root_env's arguments: the user, their home, root's state directory.
  rootEnv = lib.escapeShellArgs [ username userHome config.sc.maintStateDir ];
  # The secrets gate's override (see preActivation below).
  gateOffFile = lib.escapeShellArg "${config.sc.maintStateDir}/secrets-gate.off";
in {
  # A required step stops the switch, so it may run only while nothing has
  # changed: preActivation. actRun refuses a required name; this refuses an
  # actRunRequired written anywhere later, root block or home-manager (review
  # round 2, L6: that was test/activation-hardening/table.sh's alone).
  assertions = let
    later = config.system.activationScripts.postActivation.text
      + lib.concatMapStrings (u: lib.concatMapStrings (e: e.data) (lib.attrValues u.home.activation))
          (lib.attrValues config.home-manager.users);
  in map (name: {
    assertion = !lib.hasInfix "act_run ${name} " later;
    message = "activation step '${name}' is required; it runs only from preActivation";
  }) requiredSteps ++ [{
    assertion = !(paths.settingsFolder && config.sc.features.flakeBundle);
    message = "sc.features.flakeBundle publishes a git checkout's commits, and owner.nix cloud.config keeps the settings in iCloud as plain files already: turn flakeBundle off";
  }];

  # /etc preflight from INSIDE activation: preActivation runs before nix-darwin's
  # checks.text (which aborts on "Unexpected files in /etc"), so EVERY rebuild
  # path is guarded, bare `darwin-rebuild switch` included. $systemConfig, in
  # scope here, names the NEW generation, so the preflight reads the hash table
  # about to be enforced — covering files this generation manages for the first
  # time, which the wrappers' pre-switch run (old table) cannot see. It exits
  # 0 whatever it finds, so a failure is a crash: required.
  #
  # secrets-decrypt is the secrets gate, here for the same reason: nothing has
  # changed yet. `restore-secrets --check`, as the user, decrypts and writes
  # only its status record. A key not usable here yet (missing, not delivered
  # by iCloud, not openable) passes and is left to `pending`; only a key age
  # says does not match, or a key or file it cannot parse, stops the switch
  # (lib/secrets.sh, _secrets_age_failure). Fetch timeout 0: nothing is
  # requested from iCloud here, which a plain `sudo -u` from root cannot
  # reach (see mcp-config below); the readers later in the switch ask.
  # `pkgs.age` is the fallback behind the profiles restore-secrets puts on
  # PATH, for a fresh Mac's first switch. The key and the settings are named
  # here because /etc is linked later: paths.env is still the previous
  # generation's, and a switch that moves either would be gated on the old pair.
  #
  # Escape hatch: `activate` runs under `env -i`, so it is a root-owned file.
  # While /var/db/system-config/secrets-gate.off (sc.maintStateDir) exists a
  # failed decrypt only warns, so one bad key in iCloud cannot stop every
  # switch and every rollback on both Macs. Nothing is clobbered meanwhile:
  # the readers keep the kubeconfig and MCP configs they cannot regenerate.
  system.activationScripts.preActivation.text = ''
    # nix-darwin shellchecks the activate script, which cannot follow a store path.
    # shellcheck source=/dev/null
    . ${scriptsDir}/lib/activation-steps.sh
    act_root_env ${rootEnv}
    ${actRunRequired "etc-preflight"} env ETC_PREFLIGHT_ACTIVATE="$systemConfig/activate" /bin/bash ${scriptsDir}/etc-preflight.sh
    ${actRunRequired "secrets-decrypt"} sudo -H -u ${user} env PATH="${pkgs.age}/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
      SC_AGE_KEY=${lib.escapeShellArg ageKey} SC_SYSTEM_REPO=${lib.escapeShellArg systemRepo} \
      SECRETS_AGE_KEY_FETCH_TIMEOUT=0 SC_SECRETS_GATE_FILE=${gateOffFile} \
      SC_SECRETS_GATE="$(if [ -e ${gateOffFile} ]; then echo off; else echo on; fi)" \
      ${pkgs.bash}/bin/bash ${scriptsDir}/restore-secrets.sh --check
  '';

  # ORDER IS DECLARED, not inherited from module order (2026-09-07).
  # `postActivation.text` is a `types.lines`: every definition merges by its
  # order priority, and definitions sharing one priority keep the order the
  # modules happened to be evaluated in. Three groups write here and, until
  # this `mkOrder`, only ONE of the three boundaries was declared:
  #   1000  home-manager's own user activation (its darwin module, plain text)
  #   1000  this file  <- the tie; it lands after home-manager by module order
  #   1500  the `lib.mkAfter` blocks (safari.nix, finder-tree.nix,
  #         defaults.nix, each host's default.nix)
  # 1100 pins this block between the two, which is exactly where it runs
  # today (verified by diffing the generated `activate` for both hosts), so a
  # module added or reordered later cannot silently move it in front of the
  # user activation it depends on. The second definition, at 1600, is
  # pending-setup: it has to print after EVERYTHING, mkAfter blocks included.
  #
  # 900 is the one root step that must run BEFORE the user activation
  # (2026-12-01). With `nix-switch --no-update` it is home-manager's
  # toolsUpdate entry that runs tools-update, inside the user activation, so a
  # repair at 1100 came a minute too late: that day's switch printed
  # "pymobiledevice3 install failed ... Permission denied" and only then
  # "removed 50 bytecode cache entries", and the tool came back on a second
  # tools-update. The root record starts there now, since it has to exist
  # before the first act_run.
  system.activationScripts.postActivation.text = lib.mkMerge [
    (lib.mkOrder 900 ''
    # shellcheck source=/dev/null
    . ${scriptsDir}/lib/activation-steps.sh
    # A fresh root record; the late block (1600) hands it to the user's.
    act_root_begin ${rootEnv}

    # ── uv tool files a sudo run left to root ─────────────────────────────────
    # A `sudo pymobiledevice3 ...` writes __pycache__ into the user's uv tool
    # environment as root, and uv then cannot replace that environment
    # (2026-12-01: tools-update failed on every switch for nine days). The
    # user-side repair in tools-update needs a sudo ticket, which a switch
    # authenticated through the dialog does not have; this block is root on
    # every switch. It deletes the caches and never chowns: see the script for
    # the race a root chown in a user-writable tree allows.
    ${actRun "uv-tools-reclaim"} ${pkgs.bash}/bin/bash ${scriptsDir}/uv-tools-reclaim-root.sh ${user} "${userHome}"
    '')
    (lib.mkOrder 1100 ''
    # shellcheck source=/dev/null
    . ${scriptsDir}/lib/activation-steps.sh
    # shellcheck source=/dev/null
    . ${scriptsDir}/lib/activation-root.sh
    # The record was started at 900. The environment is set again because the
    # user activation ran in between; a broken state dir was already reported.
    act_root_env ${rootEnv}
    act_root_state_init 2>/dev/null || true

    # ── Create required directories ───────────────────────────────────────────
    # The two USER-owned ones (~/Pictures/Screenshots, the installer cache) are
    # created by home.activation's userDirs entry, which runs as the user and so
    # needs neither the root-mkdir fallback nor the chown repair those had.
    #
    # Unhide ~/Library (Jeff Su "First 18 Things"); chflags is idempotent.
    # -h: this runs as root on a path the user owns, so a ~/Library that is a
    # symbolic link has its own flag changed, never its target's (2026-12-20).
    ${actRun "unhide-library"} chflags -h nohidden "${userHome}/Library"

    # Silence Nix's "search path entry .../per-user/root/channels does not exist"
    # warning on `sudo darwin-rebuild switch`: a pure-flakes setup has no
    # channels, but Nix still lists root's channel profile in its search path, so
    # the empty dir makes the entry exist. Harmless; nothing is written to it.
    ${actRun "nix-channels-dir"} mkdir -p /nix/var/nix/profiles/per-user/root/channels

    # ── Bootstrap check: age key + encrypted secrets file ─────────────────────
    # TWO DIFFERENT FAULTS, and only one of them is secrets-init's (2026-09-12;
    # a single block pointed BOTH at secrets-init before). A missing KEY on a
    # Mac joining this fleet is an iCloud sync that has not finished, or a key
    # never copied from an existing Mac -- and secrets-init would MINT A NEW
    # ONE, which cannot read the committed ciphertext: every later secrets-edit
    # would then re-encrypt to a second, incompatible identity and the fleet's
    # real secrets would be unreachable from this Mac for good. Only a missing
    # CIPHERTEXT beside a present key is the fresh-repo case it exists for.
    # The shared iCloud key stays at the retired root until BOTH Macs have
    # switched (2026-09-21); secrets_load already accepts either location.
    # Checking only the declared path falsely warned on a working personal Mac.
    # A repository with no secrets.env.age keeps no secrets (a flake made
    # from template/starter/): say so, and how to start; `pending` repeats it.
    if [ ! -e "${secretsEnc}" ] && [ ! -f "${ageKey}" ] && [ ! -f "${icloud}/age-key.txt" ]; then
      echo "  secrets: no secrets.env.age in ${systemRepo} and no age key: this Mac has no secrets yet, and the switch needs none."
      echo "    To keep some, run secrets-init on the first Mac (it makes the key and the file), then secrets-edit."
      echo "    A later Mac takes the key from iCloud or an existing Mac: never a second secrets-init (a new key cannot read the file)."
    elif [ ! -f "${ageKey}" ] && [ ! -f "${icloud}/age-key.txt" ]; then
      echo ""
      echo "════════════════════════════════════════════════════════════════════"
      echo " SECRETS: no age key at"
      echo "   ${ageKey}"
      echo ""
      echo "   Nothing on this Mac can decrypt secrets.env.age until it is there."
      echo "   Wait for iCloud to deliver ${paths.ageKey}, or copy it from an existing"
      echo "   Mac — it lives in iCloud only, never in the repo or its remote."
      echo "   NEVER run secrets-init on a Mac that joins this fleet: it mints a"
      echo "   NEW key, and a new key cannot read the committed ciphertext."
      echo "════════════════════════════════════════════════════════════════════"
      echo ""
    elif [ ! -f "${secretsEnc}" ]; then
      echo ""
      echo "════════════════════════════════════════════════════════════════════"
      echo " SECRETS: the age key is here, but the encrypted file is missing"
      echo "   ${secretsEnc}"
      echo ""
      echo "   A fresh repo — seed the encrypted file from the key you have:"
      echo "     secrets-init"
      echo "════════════════════════════════════════════════════════════════════"
      echo ""
    fi

    # ── Determinate Nix health check ──────────────────────────────────────────
    # Silent on the healthy path (to update: sudo determinate-nixd upgrade).
    if [ ! -e /nix/receipt.json ]; then
      echo "WARNING: Determinate Nix missing (/nix/receipt.json not found)"
      echo "  Install: https://determinate.systems/posts/determinate-nix-installer"
    fi

    # ── Kickstart nix-daemon if any nix.conf changed ──────────────────────────
    # The daemon caches its merged config at startup, so a change to either file
    # it reads -- ~/.config/nix/nix.conf (home-manager, home.nix) and
    # /etc/nix/nix.custom.conf (Determinate's nix-darwin module, from
    # `determinateNix.customSettings`) -- is invisible until it is re-launched.
    # Hash both against the last applied digest; only a real change kickstarts.
    #
    # STAYS ROOT (2026-09-07). `launchctl kickstart system/...` is a system
    # domain and needs root, so unlike its neighbours this step does not move
    # to home.activation. Dropping the `sudo -H -u <user>` wrapper it used to
    # carry also drops the NESTED `sudo` that wrapper forced, whose failure
    # mode was real: under the boot-time org.nixos.activate-system daemon
    # there is no tty and no cached timestamp, so the kickstart failed and the
    # daemon kept its stale merged config until a later interactive switch.
    # Activation already is root; root reads both files and both users' state.
    # The step, its stamp and the legacy-stamp migration are
    # act_nixconf_kickstart in lib/activation-root.sh.
    ${actRun "nix-daemon-kickstart"} act_nixconf_kickstart


    # ── Full Disk Access ──────────────────────────────────────────────────────
    # FDA is a per-app TCC grant (Terminal / iTerm / IDE) several steps
    # below need, and macOS does NOT allow granting it programmatically (the
    # toggle is deliberate manual consent) — so detect it, pop the pane once on
    # the first miss in the user's GUI session, point at `grant-fda`, stay
    # non-interactive. The probe reads a TCC-GATED FILE, never the user's TCC
    # database, which macOS 27 moved out of ~/Library/Application Support/
    # com.apple.TCC into a SIP-protected container: the old
    # `head -c 1 "$tcc_db"` test is false on EVERY macOS 27 Mac and warned on
    # every single switch, including where the terminal demonstrably had FDA
    # (measured 2026-09-07 on the personal Mac, which could read ~/Library/Mail while
    # being told it could not). Files before directories, a read being
    # the stronger test than a listing; three states, not two: granted / denied /
    # UNKNOWN, and unknown (no probe path exists) must take NEITHER branch.
    # The probe, the three states and the once-only stamp are act_fda_check in
    # lib/activation-root.sh.
    ${actRun "fda-check"} act_fda_check

    # ── Publish the fresh-Mac bootstrapper to iCloud ──────────────────────────
    # The repo is PRIVATE, so a fresh machine cannot curl scripts/bootstrap.sh
    # from GitHub, while iCloud is signed in before anything else exists and
    # already carries the age key and SSH keys — the trusted channel for the
    # bootstrapper too, making day one: sign into iCloud, then
    #   bash "<iCloud>/Documents/[03] Reference Docs/bootstrap.sh"
    # (paths.bootstrapCopy; <iCloud>/Configuration until 2026-09-19, when that
    # folder was retired and this was the one thing it still held). As the
    # USER (root-owned files in a FileProvider mount confuse sync), and
    # never fail the switch over it. `install -m 0644`, not `cp`: the source is a
    # Nix store file (mode 444), cp gave the first copy that mode, every later cp
    # then failed with EACCES and the published bootstrapper silently froze at
    # its 2026-08-31 version (found by the 2026-09-05 review).
    ${lib.optionalString config.sc.features.bootstrapCopy ''
    if [ -d "${icloud}" ]; then
      ${actRun "bootstrap-publish"} act_publish_bootstrap "${paths.bootstrapCopy}" "${bootstrapScript}"
    fi''}

    # `launchctl asuser`: this script reads the age key, and an evicted key is
    # requested from iCloud's per-user XPC services (cloud_fetch_bytes,
    # scripts/lib/fs.sh), which a plain `sudo -u` from root's switch context
    # does not reach; same precedent as the wallpaper call in defaults.nix.
    # Applied by precedent: not yet seen from a real switch.
    ${lib.optionalString config.sc.features.mcpConfigs ''echo "Generating MCP configs..."''}
    #
    # MODEL_BRAIN_FLEET names the `fleet` wrapper by store path: the generator
    # asks model-brain for Codex's and agy's models, model-brain asks `fleet
    # rank`, and this PATH has no python3 and no ~/.local/bin to find it on.
    ${lib.optionalString (!config.sc.features.mcpConfigs) "# sc.features.mcpConfigs is off: "}${actRun "mcp-config"} launchctl asuser "$(id -u ${user})" sudo -H -u ${user} ${lib.optionalString config.sc.fleet.enable "env MODEL_BRAIN_FLEET=${fleetBin}/bin/fleet "}bash ${scriptsDir}/generate-mcp-config.sh "${hostname}" "${config.sc.role}" "${config.sc.mcp.registryFile}"

    # sc.features.appInstallers (off unless a role or host turns it on; both
    # shipped roles do, and the `everything` preset): the vendor
    # apps of app-sources.json, with the Xcode sign-in offer and the App Store.
    ${lib.optionalString config.sc.features.appInstallers ''
    # ── App installers: fetched from upstream, installed, deleted ─────────────
    # Every switch fetches them from upstream into a temporary local cache and
    # deletes each once installed; the manifest decides what exists (2026-09-06).
    # Bounded here: a
    # reachability probe skips the whole fetch when offline, every request has
    # connect/transfer limits, `--no-manual` never prompts inside a switch, and
    # no outcome fails the switch. The manifest comes from THIS closure's
    # source, not the human-open checkout, so a worktree switch cannot combine
    # new scripts with an older manifest (measured 2026-09-22).
    if sudo -H -u ${user} curl -fsS --max-time 5 -o /dev/null https://www.apple.com/library/test/success.html 2>/dev/null; then
      echo "Fetching app installers from upstream (only builds not already installed)..."
      # Evicted `Custom Apps` sources are requested from iCloud and waited for
      # (cloud_fetch_bytes): through `launchctl asuser`, the user's own XPC
      # context, by the defaults.nix precedent, and with a 180 s ceiling per
      # file instead of the 600 s default (the measured downloads took 2-17 s;
      # a switch should not sit on a stalled iCloud). Heartbeats reach this
      # output live on fd 3 of fetch-installers.
      ${actRun "fetch-installers"} launchctl asuser "$(id -u ${user})" sudo -H -u ${user} env CLOUD_FETCH_TIMEOUT=180 \
        ${pkgs.bash}/bin/bash ${scriptsDir}/fetch-installers.sh --auto --no-manual --host ${hostname} \
        "${repoSource}/app-sources.json" "${installersCache}"
    else
      echo "  NOTE: no network — app installers not fetched this switch (cached downloads still install)"
    fi

    # ── Xcode: offer the Apple sign-in, but only when it is the blocker ───────
    # xcodes authenticates only during a download, so there is no cheaper moment
    # to establish the session, and until one exists the Xcode entry stays broken
    # forever while every other app quietly installs. The gates are the script's
    # — silent unless the fetch above hit Apple's gate for want of a session, or
    # Apple asked it for a two-factor code it could not type (xcode-session.2fa);
    # asked at the controlling terminal when there is one (a 60 s wait), and
    # otherwise in a dialog that opens a Terminal window for the sign-in, but
    # only when this user owns the console, so the boot-time
    # org.nixos.activate-system daemon stays silent; every wait bounded and
    # only an EXPLICIT answer recorded (a timeout asks again next rebuild); 7
    # days before a declined prompt returns; always exit 0, because a rebuild
    # must never block on a human or on Apple (the Apple sign-in for Xcode
    # cannot be automated). Not under `launchctl asuser`: a switch's root block
    # is started from the user's own login session, and wrapping this step
    # would change which terminal its tty prompt sees; if the dialog cannot be
    # shown the step says so and moves on (measured 2026-12-11 on the work Mac:
    # the dialog came up from a switch that had no terminal, and the sign-in
    # it led to fetched Xcode for the same switch). AS THE USER: xcodes writes to the login keychain,
    # which root cannot reach. A STORE bash, for the same reason install-apps
    # below takes one: the activation PATH resolves a bare `bash` to /bin/bash
    # 3.2, and this script's own re-exec into a 4+ bash probes
    # /run/current-system, the per-user profile and the default profile, none
    # of which holds a bash 4 on the first switch of a fresh Mac -- so it
    # printed "requires bash 4+" and `|| true` hid it, meaning the one step
    # that can establish the Apple session never ran on day one (measured
    # 2026-09-12).
    ${actRun "xcode-signin"} sudo -H -u ${user} ${pkgs.bash}/bin/bash ${scriptsDir}/xcode-signin.sh --activation \
      "${repoSource}/app-sources.json" "${installersCache}"

    # ── Install what the cache holds, reconcile against the manifest ──────────
    # HOME override so the script finds the user's home (the Trash, the user's
    # own records it imports); since 2026-12-05 a root run keeps its records
    # in /var/db/nix-app-installer, root's, never chowned to the user (security
    # review r3, H1). A STORE bash, not `bash`:
    # the activation PATH resolves bare `bash` to /bin/bash 3.2, and the script's
    # own re-exec into a 4+ bash probes /run/current-system/sw/bin/bash, which
    # does not exist yet on the very first switch of a fresh Mac (it is linked
    # after postActivation) -- so it exited 1 and set -e aborted day one. Never
    # fails the switch either way: the script reports its own failures, and
    # pending-setup must still run. MAS_BIN is the store path of `mas` for the
    # manifest's App Store entries (2026-09-08): /run/current-system/sw/bin is
    # still the OLD generation while postActivation runs, so the switch that
    # first adds mas would not find it there. Essential: a failure warns, the
    # switch goes on, and activation.complete is withheld (review L5). Moving
    # it out of activation (review F5) waits for #199/#200. IPA_INSTALL_BIN is
    # the pinned ipa-install-on-mac for the manifest's .ipa entries, a store
    # path for the same reason as MAS_BIN (2026-11-11).
    ${actRun "install-apps"} env HOME="${userHome}" MAS_BIN="${pkgs.mas}/bin/mas" \
      IPA_INSTALL_BIN="${sideProjects.ipaInstall}/bin/ipa-install-on-mac" \
      ${pkgs.bash}/bin/bash ${scriptsDir}/install-apps.sh \
      --manifest "${repoSource}/app-sources.json" --host "${hostname}" "${installersCache}"
    ''}

    # ── Logi Options+ leftovers (root-owned) ──────────────────────────────────
    # AFTER install-apps, which trashes the app; the script acts only when
    # /Applications/logioptionsplus.app is absent and is silent otherwise. It
    # removes the root updater daemon and plist, the LaunchAgents plist and the
    # support folder; the user's agent and grants are retired by
    # retire-removed-tools.sh. Never the RightSight product.
    ${lib.optionalString (!config.sc.features.migrations) "# sc.features.migrations is off: "}${actRun "retire-logi"} ${pkgs.bash}/bin/bash ${scriptsDir}/retire-logi-root.sh
    '')

    # ── What still needs a human ─────────────────────────────────────────────
    # See CLAUDE.md, "Every `nix-switch` ends by listing what still needs a
    # HUMAN". LAST means last, which is why this is a SECOND definition at
    # mkOrder 1600 rather than the closing lines of the block above: everything
    # written with `lib.mkAfter` merges at 1500, so until 2026-09-07 four blocks
    # printed AFTER the checklist -- each host's own post-activation, the stock
    # animation cleanup, the Finder filing tree and the Safari settings -- and
    # anything added at mkAfter later would have queued up behind it too.
    #
    # STAYS A ROOT `sudo -H -u` CALL, unlike the user-context steps that moved
    # to home.activation on the same day: home-manager's whole user activation
    # runs BEFORE this postActivation script, so even its last entry prints
    # ahead of install-apps, the Finder tree and Safari. Position is the entire
    # point of this step, and only the root block can hold the last position.
    #
    # As the USER because every check reads user state (login keychain,
    # ~/.config, the emulator) that root cannot see meaningfully. The root
    # record is published before it, so `pending` lists the root-side
    # failures, and again after, so a failed pending-report is counted.
    (lib.mkOrder 1600 ''
      # shellcheck source=/dev/null
      . ${scriptsDir}/lib/activation-steps.sh
      # shellcheck source=/dev/null
      . ${scriptsDir}/lib/activation-root.sh
      act_root_env ${rootEnv}
      act_publish_root
      ${actRun "pending-report"} sudo -H -u ${user} bash ${scriptsDir}/pending-setup.sh
      act_publish_root

      # ── The activation completion stamp ────────────────────────────────────
      # THE LAST THING A SWITCH DOES, which is the whole point: it is the only
      # honest answer to "did a switch ever run to the end on this Mac", and
      # scripts/bootstrap.sh's `managed` reads it to decide whether the first
      # switch is done or must be resumed. /run/current-system was the wrong
      # test and is why this exists: the activate script links it as its own
      # last line, but the path is ALSO published by nix-darwin's
      # org.nixos.activate-system daemon -- asynchronously, during a first
      # switch's own `launchctl load -w` of that plist (RunAtLoad), and again
      # at every boot -- so it can exist on a machine whose activation never
      # finished, and an interrupted first switch could look done. (It is also
      # why the user-side scripts cannot rely on it for `age` and `xcodes`:
      # hosts/common/home.nix, audit 2026-09-07.) $systemConfig
      # is in scope here and names the generation, so the stamp also says WHICH
      # one last completed. As the USER: bootstrap runs as the user and reads
      # it from $HOME, and root must not own a directory in the user's cache.
      # Its two lines, and when it is withheld: lib/activation-steps.sh.
      ${actRun "activation-stamp"} act_write_stamp "$systemConfig"
    '')
  ];
}
