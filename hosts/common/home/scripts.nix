# Scripts deployed to ~/.local/bin (on systemPath) as executable <name> from
# scripts/<name>.sh (scriptsDir — the whole tree as one store path, from
# specialArgs), plus the AWS config that consumes one of them. The
# launchd-driven scripts (nix-housekeeping, claude-hive, resilience-backup) are
# deployed next to their agents in ./services.nix. Both hosts get the
# archive-conversation BINARY from here; which SessionEnd hook each registers
# is `sc.claude.archiveMode`, folded into claude.nix's settings merge.
#
# What each script DOES is the scripts table in CLAUDE.md, one row per file;
# only a reason that belongs to the deployment is a comment here.
{ lib, pkgs, userHome, scriptsDir, sideProjects, osConfig, ... }: let
  fleetBin = import ./fleet-bin.nix { inherit pkgs scriptsDir; };
  fleetOn = osConfig.sc.fleet.enable;
  # ios-setup names its interpreter and its device tools by store path, for
  # the reason fleet-bin.nix gives: it must find them under any PATH. A
  # variable already set wins, which is how the test suite points it at stubs.
  iosSetupBin = pkgs.writeTextFile {
    name = "ios-setup";
    destination = "/bin/ios-setup";
    executable = true;
    text = ''
      #!/bin/sh
      export IOS_SETUP_TOOL_PATH="''${IOS_SETUP_TOOL_PATH:-${lib.makeBinPath [ pkgs.ideviceinstaller pkgs.go-ios pkgs.ipatool pkgs.libusbmuxd ]}}"
      exec ${pkgs.python3}/bin/python3 ${scriptsDir}/ios-setup.py "$@"
    '';
  };

  # Which sc.features toggle (hosts/common/sc.nix) owns a deployed file; a
  # path not listed is core. Same shape as services.nix: the entries keep
  # their order and comments, and with every toggle on nothing changes.
  # claude-safari-bridge stays core because generate-mcp-config points the
  # MCP child at it whatever the hub agent does.
  on = osConfig.sc.features;
  fileGates = {
    ".local/bin/aws-credential-process" = on.cloudClis;
    ".aws/config" = on.cloudClis;
    ".local/bin/mail-mailboxes" = on.mailRules;
    # Its agent is services.nix's; the Terminal hook looks for it on PATH.
    ".local/bin/tmux-snapshot" = on.terminalTmux;
    ".local/bin/filing-system" = on.filing;
    ".local/bin/downloads-to-drive" = on.filing;
    # What the phone's app and its owner run (status, pair, keys, sessions):
    # there is nothing to report where the route is off.
    ".local/bin/remote-access" = on.remoteShell;
    ".local/bin/phone-access" = on.remoteShell;
    ".local/bin/claude-tab" = on.safariBridge;
    ".local/bin/safari-open" = on.safariBridge;
    ".local/bin/agent-screen" = on.safariBridge;
    # sc.features.claudeCode says "off, nothing of Claude Code is installed or
    # configured": these are its launcher, hooks, status line, login snapshot,
    # privacy-grant identity and conversation archive, each Claude-only by its
    # own header, and every caller that stays installed either sits inside the
    # claudeCode gate (claude.nix, claude-dev.nix, the router aliases) or checks
    # `command -v` first (bootstrap, claude-task, pending-erase). Kept for every
    # Mac: agent-progress, agent-board, agent-worktree-lifecycle (agy and Codex
    # sessions use them), tmux-gui-server (the Codex and agy phone sessions),
    # claude-safari-bridge (see above) and the archive-backfill link, which is
    # services.nix's under archiveMode. test/toggles holds the list.
    ".local/bin/claude-launch" = on.claudeCode;
    ".local/bin/claude-session" = on.claudeCode;
    ".local/bin/claude-resume-compact" = on.claudeCode;
    ".local/bin/claude-statusline" = on.claudeCode;
    ".local/bin/claude-session-start" = on.claudeCode;
    ".local/bin/claude-session-title" = on.claudeCode;
    ".local/bin/claude-hold-notice" = on.claudeCode;
    ".local/bin/claude-attention" = on.claudeCode;
    ".local/bin/claude-guard" = on.claudeCode;
    ".local/bin/claude-bypass-allow" = on.claudeCode;
    ".local/bin/claude-sudo-session" = on.claudeCode;
    ".local/bin/claude-sudo-why" = on.claudeCode && on.sudoTouchId && on.phoneApproval;
    ".local/bin/claude-delegation-guard" = on.claudeCode;
    ".local/bin/claude-tcc" = on.claudeCode;
    ".local/bin/claude-auth" = on.claudeCode;
    ".local/bin/archive-conversation" = on.claudeCode;
    ".local/bin/claude-sessions" = on.claudeCode;
    # The MCP launchers are what generate-mcp-config writes into the clients'
    # files, and activation runs it only under mcpConfigs (2026-12-20).
    ".local/bin/mcp-grafana-launcher" = on.mcpConfigs;
    ".local/bin/mcp-secret-launcher" = on.mcpConfigs;
    ".local/bin/mcp-google-photos-launcher" = on.mcpConfigs;
  };
in {
  home.file = lib.filterAttrs (name: _: fileGates.${name} or true) {
    ".local/bin/aws-credential-process" = { source = "${scriptsDir}/aws-credential-process.sh"; executable = true; };
    ".local/bin/generate-mcp-config"    = { source = "${scriptsDir}/generate-mcp-config.sh"; executable = true; };
    # The registry that generator reads when it is not handed one as $3
    # (mcp-remote-latest.sh, pending's command, a run by hand): this host's
    # folded registry, so such a run cannot drop the servers a layer adds.
    ".config/system-config/mcp-registry.json" = { source = osConfig.sc.mcp.registryFile; force = true; };
    ".local/bin/nix-switch"             = { source = "${scriptsDir}/nix-switch.sh"; executable = true; };
    ".local/bin/nix-check"              = { source = "${scriptsDir}/nix-check.sh"; executable = true; };
    # Deployed as well as run by nix-switch, so a human can see the decision
    # (relock-commit --dry-run) without running a switch to get it.
    ".local/bin/relock-commit"          = { source = "${scriptsDir}/relock-commit.sh"; executable = true; };
    ".local/bin/secrets-edit"           = { source = "${scriptsDir}/secrets-edit.sh"; executable = true; };
    ".local/bin/secrets-init"           = { source = "${scriptsDir}/secrets-init.sh"; executable = true; };
    ".local/bin/secrets-doctor"         = { source = "${scriptsDir}/secrets-doctor.sh"; executable = true; };
    ".local/bin/clone-repos"            = { source = "${scriptsDir}/clone-repos.sh"; executable = true; };
    # Deployed whether or not sc.features.flakeBundle is on: `--to FILE` makes
    # a bundle by hand, and with the toggle off a bare run says so and exits 0.
    # The pending line is the toggle's alone, since it reports on the copy
    # that toggle keeps.
    ".local/bin/flake-publish"          = { source = "${scriptsDir}/flake-publish.sh"; executable = true; };
    ".config/system-config/pending.d/flake-bundle" = lib.mkIf osConfig.sc.features.flakeBundle { source = "${scriptsDir}/pending-flake-bundle.sh"; executable = true; };
    # Run by its store path, not linked: fleet-init finds the starter template
    # and the flake it reads the catalogue from beside its own file, and a
    # link chain through home-manager's files could end at a copy.
    ".local/bin/fleet-init" = {
      executable = true;
      text = ''
        #!/bin/sh
        exec /bin/bash ${scriptsDir}/fleet-init.sh "$@"
      '';
    };
    ".local/bin/grant-fda"              = { source = "${scriptsDir}/grant-fda.sh"; executable = true; };
    ".local/bin/claude-tcc"             = { source = "${scriptsDir}/claude-tcc.sh"; executable = true; };
    ".local/bin/sync-ssh-keys"          = { source = "${scriptsDir}/sync-ssh-keys.sh"; executable = true; };
    ".local/bin/sync-credentials"       = { source = "${scriptsDir}/sync-credentials.sh"; executable = true; };
    ".local/bin/claude-auth"            = { source = "${scriptsDir}/claude-auth.sh"; executable = true; };
    ".local/bin/archive-conversation"   = { source = "${scriptsDir}/archive-conversation.sh"; executable = true; };
    ".local/bin/claude-sessions"        = { source = "${scriptsDir}/claude-sessions.sh"; executable = true; };
    # SCRIPTS rather than aliases (2026-09-20): a tmux command runs through no
    # interactive shell, so the Claude identity the `claude` alias sets has to
    # be passed explicitly.
    ".local/bin/codex-session"          = { source = "${scriptsDir}/codex-session.sh"; executable = true; };
    ".local/bin/claude-session"         = { source = "${scriptsDir}/claude-session.sh"; executable = true; };
    ".local/bin/tmux-gui-server"        = { source = "${scriptsDir}/tmux-gui-server.sh"; executable = true; };
    ".local/bin/remote-access"          = { source = "${scriptsDir}/remote-access.sh"; executable = true; };
    # The command's name until 2026-12-29, kept as the same file: an app
    # already on a phone runs ~/.local/bin/phone-access by that path
    # (docs/phone-approval.md, "For the app"), and a rename under it would
    # cut the phone off at the next switch.
    ".local/bin/phone-access"           = { source = "${scriptsDir}/remote-access.sh"; executable = true; };
    # sc.features.identities (docs/permissions.md): what the tmux-server agent
    # runs, the shim the scheduled jobs go through, the installer for a run by
    # hand, the `privacy` report and its `pending` item. The apps themselves
    # are installed by activation.nix.
    ".local/bin/tmux-server-start"      = lib.mkIf on.identities { source = "${scriptsDir}/tmux-server-start.sh"; executable = true; };
    ".local/bin/identity-run"           = lib.mkIf on.identities { source = "${scriptsDir}/identity-run.sh"; executable = true; };
    ".local/bin/identity-install"       = lib.mkIf on.identities { source = "${scriptsDir}/identity-install.sh"; executable = true; };
    ".local/bin/privacy"                = lib.mkIf on.identities { source = "${scriptsDir}/privacy.sh"; executable = true; };
    ".config/system-config/pending.d/identities" = lib.mkIf on.identities { source = "${scriptsDir}/pending-identities.sh"; executable = true; };
    # What a Terminal window's tmux session held, saved and built again after
    # the server has gone (terminal-tmux.zsh).
    ".local/bin/tmux-snapshot"          = { source = "${scriptsDir}/tmux-snapshot.sh"; executable = true; };
    # Which pane's Claude Code session is working, waiting or done: called by
    # hooks in claude-settings.base.json and by keys in tmux-panes.conf. Core,
    # not gated: those two follow different toggles, and a hook or a key whose
    # command is missing is an error on screen.
    ".local/bin/tmux-pane-state"        = { source = "${scriptsDir}/tmux-pane-state.sh"; executable = true; };
    ".local/bin/agy-session"            = { source = "${scriptsDir}/agy-session.sh"; executable = true; };
    ".local/bin/agy-session-run"        = { source = "${scriptsDir}/agy-session-run.sh"; executable = true; };
    ".local/bin/claude-statusline"      = { source = "${scriptsDir}/claude-statusline.sh"; executable = true; };
    # The plan/subagent reader behind claude-statusline, agy-statusline and
    # agent-board, deployed under its own name for Claude Code's
    # subagentStatusLine (claude-settings.base.json) and for debugging
    # (`agent-progress json claude <transcript>`).
    ".local/bin/agent-progress"         = { source = "${scriptsDir}/lib/agent-progress.py"; executable = true; };
    ".local/bin/agent-board"            = { source = "${scriptsDir}/agent-board.sh"; executable = true; };
    # agy's statusLine.command (agy-settings.base.json); it keeps Usage
    # Meter's agy-usage-statusline as its first part, because that command is
    # also the meter's quota bridge.
    ".local/bin/agy-statusline"         = lib.mkIf osConfig.sc.features.antigravityCli { source = "${scriptsDir}/agy-statusline.sh"; executable = true; };
    ".local/bin/claude-session-start"   = { source = "${scriptsDir}/claude-session-start.sh"; executable = true; };
    # Automatic session titles (UserPromptSubmit, SessionStart, SessionEnd hooks
    # in claude-settings.base.json and claude.nix). Self-contained on purpose: the
    # same file ships to teammates through another repository.
    ".local/bin/claude-session-title"   = { source = "${scriptsDir}/claude-session-title.sh"; executable = true; };
    # UserPromptSubmit notice that this session's login is on quota hold
    # (2026-12-01): reads the fleet's cached quota.json with one jq, no fleet
    # and no Python on the prompt path.
    ".local/bin/claude-hold-notice"     = { source = "${scriptsDir}/claude-hold-notice.sh"; executable = true; };
    ".local/bin/agent-worktree-lifecycle" = { source = "${scriptsDir}/agent-worktree-lifecycle.sh"; executable = true; };
    ".local/bin/claude-attention"       = { source = "${scriptsDir}/claude-attention.sh"; executable = true; };
    ".local/bin/claude-guard"           = { source = "${scriptsDir}/claude-guard.sh"; executable = true; };
    ".local/bin/claude-bypass-allow"    = { source = "${scriptsDir}/claude-bypass-allow.sh"; executable = true; };
    ".local/bin/claude-sudo-session"    = { source = "${scriptsDir}/claude-sudo-session.sh"; executable = true; };
    # What a session says a sudo is for, kept for the phone that approves it.
    ".local/bin/claude-sudo-why"        = { source = "${scriptsDir}/claude-sudo-why.pl"; executable = true; };
    # PostToolUse accountant + PreToolUse gate: the mechanism under the model
    # routing rule, so the flagship delegates instead of reading (2026-09-21).
    ".local/bin/claude-delegation-guard" = { source = "${scriptsDir}/claude-delegation-guard.sh"; executable = true; };
    ".local/bin/mcp-grafana-launcher"   = { source = "${scriptsDir}/mcp-grafana-launcher.sh"; executable = true; };
    # GitHub's and Prometheus's tokens are read at launch from secrets.env.age
    # and handed to the server through its environment; the generator names this
    # path for both in all four clients and reads no secret itself, so without
    # the link both servers are dead. Not gated on the fleet switch: the
    # generator needs it either way.
    ".local/bin/mcp-secret-launcher"    = { source = "${scriptsDir}/mcp-secret-launcher.sh"; executable = true; };
    # Start-time guard for the Google Photos server (registry id google-photos,
    # declared in the personal role's registry layer): refuses without the owner's
    # account file and a local 0700 session. Deployed on every host like the other
    # launchers; a host's own registry decides whether any client is told about it.
    ".local/bin/mcp-google-photos-launcher" = { source = "${scriptsDir}/mcp-google-photos-launcher.sh"; executable = true; };
    # The fleet routing feature (sc.fleet.enable, hosts/common/sc.nix). `fleet`
    # is a wrapper that names its interpreter by store path (fleet-bin.nix) so it
    # runs under home-manager's activation PATH, a launchd agent and a hook
    # alike. fleet-hook is the one script Claude Code runs before every Bash
    # call and at every session start, and stays a /bin/bash 3.2 script on
    # purpose: fleet-hook.sh decides in shell, with builtins, whether Python is
    # needed at all. fleet-session-end is the SessionEnd export.
    ".local/bin/fleet"                  = lib.mkIf fleetOn { source = "${fleetBin}/bin/fleet"; executable = true; };
    ".local/bin/ios-setup"              = lib.mkIf on.iosSetup { source = "${iosSetupBin}/bin/ios-setup"; executable = true; };
    ".local/bin/fleet-hook"             = lib.mkIf fleetOn { source = "${scriptsDir}/fleet-hook.sh"; executable = true; };
    ".local/bin/fleet-session-end"      = lib.mkIf fleetOn { source = "${scriptsDir}/fleet-session-end.sh"; executable = true; };
    # One agy account = agy started with HOME set to a folder of its own; the
    # `agy-<name>` aliases (shell.nix) all go through this.
    ".local/bin/agy-profile"            = lib.mkIf (fleetOn && osConfig.sc.features.antigravityCli) { source = "${scriptsDir}/agy-profile.sh"; executable = true; };
    ".local/bin/drive-offload"          = { source = "${scriptsDir}/drive-offload.sh"; executable = true; };
    # The same script the downloads-sweep agent runs (services.nix), under the
    # name a human types; dry run until --apply.
    ".local/bin/downloads-to-drive"     = { source = "${scriptsDir}/downloads-to-drive.sh"; executable = true; };
    # What an erase of this Mac would lose now (issue #210). The weekly
    # git-wip-backup agent (services.nix) refreshes the report `pending`
    # reads; this is the on-demand entry point.
    ".local/bin/erase-readiness"        = { source = "${scriptsDir}/erase-readiness.sh"; executable = true; };
    ".local/bin/health-snapshot"        = { source = "${scriptsDir}/health-snapshot.sh"; executable = true; };
    # Routes small classify/title/summarise/commit-message jobs to Apple's
    # on-device Foundation Models CLI (`fm`, /usr/bin/fm) instead of an
    # Anthropic model. See claude-rules/model-routing.md.
    ".local/bin/fm-task"                = { source = "${scriptsDir}/fm-task.sh"; executable = true; };
    # Shared on both hosts: it discovers which provider CLIs are actually
    # present, so a Mac without the Codex and agy toggles degrades to Claude/fm
    # without pretending those features exist (measured 2026-09-21).
    ".local/bin/agent-arm"              = { source = "${scriptsDir}/agent-arm.sh"; executable = true; };
    # Picks each CLI's brain from model-brain.json (the best-ranked model this
    # host can reach) and serves the delegate tiers; `model-brain show` says
    # what was chosen and why. See claude-rules/model-routing.md.
    ".local/bin/model-brain"            = { source = "${scriptsDir}/model-brain.sh"; executable = true; };
    # The one path in this repo neither real Mac can exercise: it boots a
    # throwaway macOS guest with tart and runs the bootstrap inside it.
    ".local/bin/fresh-mac-vm"           = { source = "${scriptsDir}/fresh-mac-vm.sh"; executable = true; };
    ".local/bin/mail-mailboxes"         = { source = "${scriptsDir}/mail-mailboxes.sh"; executable = true; };
    # Both Drive accounts are mounted on both hosts, so this belongs everywhere.
    ".local/bin/filing-system"          = { source = "${scriptsDir}/filing-system.sh"; executable = true; };
    # The Messages backup (2026-09-20). Gated with the feature rather than
    # deployed everywhere: its destination is the personal Drive's
    # `[01] Personal` area, which the work Drive does not have, and a command
    # that can only refuse on a host is worse than no command there.
    # `resilience-backup --messages` is the same run under the backup's name.
    ".local/bin/messages-backup"        = lib.mkIf osConfig.sc.features.messagesBackup { source = "${scriptsDir}/messages-backup.sh"; executable = true; };
    ".local/bin/artifact-url"           = { source = "${scriptsDir}/artifact-url.sh"; executable = true; };
    ".local/bin/artifact-publish"       = { source = "${scriptsDir}/artifact-publish.sh"; executable = true; };
    # The WHOLE of scripts/lib, never a subset. A script whose source is not
    # executable in Git is COPIED into home-manager-files rather than linked,
    # so its `readlink -f` stops at .local/bin and `$_LIBDIR` is this
    # directory; once it exists, the `[ -d "$_LIBDIR" ]` fallback to the
    # checkout never fires. Seven per-file entries (#196) broke every copied
    # script sourcing anything else (resilience-backup: lib/resilience.sh,
    # measured 2026-10-25 at generation 94). `recursive` links file by file,
    # keeping ~/.local/bin/lib the real directory older generations made, so
    # a switch adds links instead of hitting a directory-to-symlink collision.
    # checks.local-bin-libs fails the build if a deployed script references
    # a lib file missing here.
    ".local/bin/lib"                    = { source = "${scriptsDir}/lib"; recursive = true; };
    # The viewer-link .txt beside every .html in this host's own Drive; every
    # switch runs it (the --sidecars drive job, activation.nix), and by hand it is a dry
    # run until --apply.
    ".local/bin/html-sidecars"          = { source = "${scriptsDir}/html-sidecars.sh"; executable = true; };
    # Deployed on both hosts although each account's viewer is deployed once:
    # the script takes the account, so either Mac can do either one.
    ".local/bin/drive-viewer-deploy"    = { source = "${scriptsDir}/drive-viewer-deploy.sh"; executable = true; };
    # The signed-link keys (2026-09-27): generated once into secrets.env.age,
    # handed to the Apps Script editor through the clipboard, never printed.
    ".local/bin/drive-viewer-keys"      = { source = "${scriptsDir}/drive-viewer-keys.sh"; executable = true; };
    ".local/bin/claude-tab"             = { source = "${sideProjects.claudeSafari}/bin/claude-tab"; executable = true; };
    # claude-rules/safari-tabs.md; tab groups are not scriptable on Safari 27,
    # measured 2026-09-07.
    ".local/bin/safari-open"            = { source = "${scriptsDir}/safari-open.sh"; executable = true; };
    # Both hosts. The wrapper sets the fleet's defaults and execs the shim of
    # the owner's agentic-screens, which tools-update builds and installs
    # (scripts/agentic-screens-install.sh); it answers "unavailable" (exit 3)
    # until that has happened, so no host needs a toggle of its own.
    ".local/bin/agent-screen"           = { source = "${scriptsDir}/agent-screen.sh"; executable = true; };
    ".local/bin/claude-launch"          = { source = "${scriptsDir}/claude-launch.sh"; executable = true; };
    ".local/bin/claude-resume-compact"  = { source = "${scriptsDir}/claude-resume-compact.sh"; executable = true; };
    ".local/bin/artifacts-reconcile"    = { source = "${scriptsDir}/artifacts-reconcile.sh"; executable = true; };
    # Only where the root daemon exists (hosts/common/selective-vpn.nix).
    ".local/bin/selective-vpn"          = lib.mkIf (osConfig.sc.selectiveVpn.enable or false) { source = "${scriptsDir}/selective-vpn.sh"; executable = true; };
    # A stable name for a HUMAN to run (2026-09-12). The two machine consumers
    # deliberately do NOT go through this link: the hub agent names the store
    # path so its plist moves with the input, and generate-mcp-config.sh reads
    # SC_SRC_CLAUDE_SAFARI, so the MCP child is always the same rev as the hub
    # it attaches to.
    ".local/bin/claude-safari-bridge"   = { source = "${sideProjects.claudeSafari}/bridge/claude-safari-bridge.js"; executable = true; };
    # AWS config (credentials fetched from secrets.env.age via credential_process)
    ".aws/config".text = ''
      [default]
      region = us-east-1
      credential_process = ${userHome}/.local/bin/aws-credential-process
    '';
  };
}
