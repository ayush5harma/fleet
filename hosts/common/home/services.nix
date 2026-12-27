# Background launchd agents and the scripts they run, declared together.
#
# Why System Settings shows a pile of identical "sh" login items: home-manager
# renders every agent as `/bin/sh -c "/bin/wait4path /nix/store && exec
# <script>"`, so a job firing early at boot waits for the store instead of
# dying on a missing path — and macOS's Background Task Management labels each
# login item by ProgramArguments[0], /bin/sh for all of them. Not duplicates,
# not a bug, and do NOT drop the wrapper for prettier names. `sudo sfltool
# dumpbtm` shows the real identifiers: these agents, nix-darwin's
# org.nixos.activate-system, Determinate's nix-installer.nix-hook, and
# network.nix's "sysctl" (same rule, different argv[0]).
{ config, userHome, repoSource, scriptsDir, sideProjects, paths, hostname, lib, pkgs, safariUserAgent, osConfig, owner, ... }: let
  # One shape for every agent: run ~/.local/bin/<name> on a schedule in the
  # throttled band. Name, binary and log file all share <name> so nothing can
  # drift apart; the label prefix matches the root daemons in
  # hosts/common/{network,nix-gc}.nix.
  #
  # Background + LowPriorityIO + Nice, because StartCalendarInterval jobs
  # missed while the Mac is asleep ALL fire together at wake: a Monday lid-open
  # can start the weekend's resilience-backup on top of the root GC. Staggering
  # the days does not help — a multi-day sleep collapses every pending job into
  # the same wake regardless — so priority is the only lever that holds.
  #
  # Stdout to /dev/null, stderr kept: each script owns a rotated
  # ~/.cache/system-config/<name>.log and writes every line there itself, so
  # capturing stdout too wrote a second copy into a file nothing rotates.
  # Stderr is where what the script cannot log about itself lands (wait4path
  # timeout, missing binary, a crash before logging is set up), and in normal
  # operation it stays empty.
  backgroundBand = {
    StandardOutPath = "/dev/null";
    ProcessType = "Background";
    LowPriorityIO = true;
    Nice = 5;
  };
  scLog = name: "${userHome}/.cache/system-config/${name}.launchd.log";
  fleetOn = osConfig.sc.fleet.enable;

  # Which sc.features toggle (hosts/common/sc.nix) owns each agent and each
  # deployed file below. A name not listed is core and always deployed. A
  # table rather than a mkIf per entry so the entries keep their order and
  # their comments, and a host with every toggle on renders exactly what it
  # did before the toggles existed.
  on = osConfig.sc.features;
  agentGates = {
    audio-route = on.audioRoute;
    disk-cleanup = on.diskCleanup;
    chrome-ua-update = on.safariSettings;
    downloads-sweep = on.downloadsSweep;
    mcp-auth-warm = on.mcpConfigs;
    filing-sweep = on.filing;
    resilience-backup = on.backups;
    git-wip-backup = on.backups;
    claude-hive = on.claudeHive;
    usage-meter = on.menubarApps;
    stay-awake = on.menubarApps;
    claude-safari-bridge = on.safariBridge;
    tmux-snapshot = on.terminalTmux;
  };
  fileGates = {
    ".local/bin/nix-housekeeping" = on.nixGc;
    ".local/bin/claude-hive" = on.claudeHive;
    ".local/bin/resilience-backup" = on.backups;
    ".local/bin/chrome-ua-update" = on.safariSettings;
    ".local/bin/downloads-sweep" = on.downloadsSweep;
    ".local/bin/mcp-auth-warm" = on.mcpConfigs;
    ".local/bin/filing-sweep" = on.filing;
    ".local/bin/git-wip-backup" = on.backups;
    ".local/bin/usage-meter-stats" = on.menubarApps;
    ".local/bin/claude-meter-stats" = on.menubarApps;
    ".local/bin/disk-cleanup" = on.diskCleanup;
  };
  gated = gates: lib.filterAttrs (name: _: gates.${name} or true);
  # The agents that read or write a folder macOS protects (the cloud Drive,
  # iCloud Drive, Downloads, the Desktop; scripts/lib/disk-access.sh has the
  # switch's own list): with sc.features.identities each runs inside the
  # `fleet` identity app, through scripts/identity-run.sh, so macOS lists them
  # as "Fleet" and not as `sh`, and one grant to that app covers them. Before
  # that every one of them answered to /bin/sh, which nothing can be granted
  # to by name: the nightly iCloud copy copied nothing for a week (measured
  # 2026-12-27). The shim is the plain command where the app is not installed,
  # and with the toggle off the arguments are the ones they always were.
  # Not here, because they read no protected folder: disk-cleanup,
  # chrome-ua-update, mcp-auth-warm, tmux-snapshot, installer-refresh and the
  # fleet jobs (which were written to stay out of the hive for this reason).
  # No root daemon reads one either (nix-gc, sysctl, the sudo reaper, the VPN).
  hostedAgents = [
    "downloads-sweep" "filing-sweep" "resilience-backup" "git-wip-backup"
    "claude-hive" "archive-backfill" "icloud-drive-mirror"
  ];
  # The script is named by its place in the store, not by ~/.local/bin: the
  # `fleet` app is restricted, and runs only store files it was built to run
  # (../identity-apps.nix reads these very arguments to make that list; a
  # name in the home folder is one anybody could put another file behind).
  hosted = name: on.identities && lib.elem name hostedAgents;
  mkAgent = name: args: schedule: {
    enable = true;
    config = {
      Label = "${owner.labelPrefix}.${name}";
      ProgramArguments = (if hosted name
        then [ "${userHome}/.local/bin/identity-run" "fleet" (toString config.home.file.".local/bin/${name}".source) ]
        else [ "${userHome}/.local/bin/${name}" ]) ++ args;
      StandardErrorPath = scLog name;
    } // backgroundBand // schedule;
  };

  # The fleet's jobs: `fleet <args>` on a schedule, in the same band, with the
  # agent PATH (the wrapper names its interpreter by store path, but `fleet
  # spare run` starts claude-task and `fleet quota collect` starts agy and
  # codex, which are looked up on PATH). ~/.local/bin comes FIRST: `fleet spare
  # run` starts claude-task by name, and the integration test found that a PATH
  # which reaches a stale copy of it elsewhere starts the old script. The binary
  # is ~/.local/bin/fleet for every one of them, so the name that is unique is
  # the Label and the log.
  mkFleetAgent = job: args: schedule: lib.recursiveUpdate (mkAgent "fleet" args schedule) {
    config = {
      Label = "${owner.labelPrefix}.fleet-${job}";
      StandardErrorPath = scLog "fleet-${job}";
      EnvironmentVariables.PATH = "${userHome}/.local/bin:${agentPath}";
    };
  };

  # Resident agents: Interactive rather than the Background band above, because
  # a person is looking at or typing in front of each of them and throttling one
  # like a nightly batch job makes it visibly stale.
  mkResident = label: errorPath: cfg: {
    enable = true;
    config = {
      Label = label;
      RunAtLoad = true;
      KeepAlive = true;
      ProcessType = "Interactive";
      StandardOutPath = "/dev/null";
      StandardErrorPath = errorPath;
    } // cfg;
  };

  # tools-update.sh builds each of these apps, and a missing binary under
  # KeepAlive is a respawn-every-10-s loop -- so wait for it (5-minute poll)
  # instead. Same shape as the inputs' own launchd/*.plist.template.
  appWrapper = bin: args: [ "${pkgs.bash}/bin/bash" "-c"
    ''app="${bin}"; while [ ! -x "$app" ]; do sleep 300; done; exec "$app"${args}'' ];
  agentPath = lib.concatStringsSep ":" [
    "/run/current-system/sw/bin"
    "/etc/profiles/per-user/${config.home.username}/bin"
    "/nix/var/nix/profiles/default/bin"
    "${userHome}/.local/bin"
    "/usr/bin" "/bin" "/usr/sbin" "/sbin"
  ];
in {
  home.file = gated fileGates ({
    ".local/bin/nix-housekeeping"   = { source = "${scriptsDir}/nix-housekeeping.sh"; executable = true; };
    ".local/bin/claude-hive"        = { source = "${scriptsDir}/claude-hive.sh"; executable = true; };
    ".local/bin/resilience-backup"  = { source = "${scriptsDir}/resilience-backup.sh"; executable = true; };
    # Deployed under the AGENT's name (precedent: nix-housekeeping from
    # nix-housekeeping.sh) so agent, binary, and the script's --log file all
    # agree on "installer-refresh"; the interactive entry point is the
    # `update-apps` alias, which invokes the store path directly.
    ".local/bin/installer-refresh"  = { source = "${scriptsDir}/fetch-installers.sh"; executable = true; };
    ".local/bin/mcp-auth-warm"      = { source = "${scriptsDir}/mcp-auth-warm.sh"; executable = true; };
    # Keeps the spoofed Chrome major current. It resolves the version (network,
    # no FDA needed) and caches it; the privileged write to Safari's sandboxed
    # prefs stays in safari-defaults.sh, which activation runs WITH Full Disk
    # Access — an agent has none, which is why this is split in two.
    ".local/bin/chrome-ua-update"   = { source = "${scriptsDir}/chrome-ua-update.sh"; executable = true; };
    # The Downloads inbox sweeper, deployed under the AGENT's name (precedent:
    # installer-refresh) so agent, binary and log agree; the interactive entry
    # point is `downloads-to-drive` (home/scripts.nix), the same script.
    ".local/bin/downloads-sweep"    = { source = "${scriptsDir}/downloads-to-drive.sh"; executable = true; };
    # The weekly filing sweep: agent, binary and log all "filing-sweep", so
    # this one name is also the interactive entry point (`filing-sweep
    # --dry-run` prints the plan).
    ".local/bin/filing-sweep"       = { source = "${scriptsDir}/filing-sweep.sh"; executable = true; };
    # The weekly snapshot of the git work no remote holds (issue #210): agent,
    # binary and log all "git-wip-backup", which is also the interactive entry
    # point (`git-wip-backup` previews, `--apply` runs once).
    ".local/bin/git-wip-backup"     = { source = "${scriptsDir}/git-wip-backup.sh"; executable = true; };
    # Printed at the end of every switch (activation.nix) and re-runnable as
    # `pending`. Deployed on BOTH hosts: its checks are self-gating.
    ".local/bin/pending-setup"      = { source = "${scriptsDir}/pending-setup.sh"; executable = true; };
    # The "Usage Meter" app's data source, from the usage-meter input rather
    # than from this repo since 2026-09-12 (docs/reference.md, "What comes
    # from where"). The app looks for exactly these paths, in this order (read
    # 2026-09-21 in the input's Sources/main.swift `collectorCandidates`):
    # $USAGE_METER_STATS,
    # $CLAUDE_METER_STATS, then ~/.local/bin, /usr/local/bin and
    # /opt/homebrew/bin, usage-meter-stats before claude-meter-stats in each.
    # Deployed on both hosts: reading the identities is universal.
    ".local/bin/usage-meter-stats" = { source = "${sideProjects.usageMeter}/bin/usage-meter-stats"; executable = true; };
    # The pre-rename path, kept for ONE release (2026-09-21). It is the
    # input's own compatibility SHIM, which execs usage-meter-stats through
    # its own REAL path, so a store symlink resolves into the store's bin
    # directory and finds its sibling there. Two readers justify carrying it:
    # an installed generation of this flake that has not taken this switch
    # yet, and the app itself, which still searches this name. Drop this line
    # in the release after the one that lands the rename.
    ".local/bin/claude-meter-stats" = { source = "${sideProjects.usageMeter}/bin/claude-meter-stats"; executable = true; };
    # Every agent's StandardErrorPath lives here. Declared, so the directory
    # exists before launchd bootstraps the agents on a fresh Mac's first
    # switch -- until now only activation and the scripts created it, in an
    # order nothing guaranteed.
    ".cache/system-config/.keep".text = "";
    ".local/bin/disk-cleanup" = { source = "${scriptsDir}/disk-cleanup.sh"; executable = true; };
  } // lib.optionalAttrs (osConfig.sc.claude.archiveMode == "full") {
    # The transcript backfill's agent, under the agent's name (precedent:
    # downloads-sweep); the same script as `archive-conversation`.
    ".local/bin/archive-backfill"   = { source = "${scriptsDir}/archive-conversation.sh"; executable = true; };
  } // lib.optionalAttrs osConfig.sc.features.antigravityCli {
    # agy's documented status-line stdin includes its quota. The bridge
    # writes the private snapshot that usage-meter-stats reads.
    ".local/bin/agy-usage-statusline" = { source = "${sideProjects.usageMeter}/bin/agy-usage-statusline"; executable = true; };
  } // lib.optionalAttrs osConfig.sc.features.icloudMirror {
    # Only where the toggle is on (sc.features.icloudMirror; it was the
    # personal role until 2026-12-03): icloud-drive-mirror copies the owner's
    # iCloud documents into their own Drive, so it must never exist on a
    # host whose Drive is a corporate account.
    #
    ".local/bin/icloud-drive-mirror" = { source = "${scriptsDir}/icloud-drive-mirror.sh"; executable = true; };
  });

  launchd.agents = gated agentGates ({
    # Clamshell audio routing (helpers/audio-route.m), on both hosts: a Mac
    # without a lid never reports AppleClamshellState, so there it only
    # listens and never routes. The store build directly, because setting a
    # default device needs no TCC grant. One stderr line per route change lands
    # in the log.
    audio-route = mkResident "${owner.labelPrefix}.audio-route" (scLog "audio-route") {
      ProgramArguments = [ "${pkgs.audio-route}/Applications/Audio Route.app/Contents/MacOS/audio-route" ];
    };
    disk-cleanup = mkAgent "disk-cleanup" [ "--apply" ] {
      EnvironmentVariables.PATH = agentPath;
      StartCalendarInterval = [{ Hour = 11; Minute = 0; }];
    };

    # NOTE: nix-housekeeping is NOT here. It has to run as root to retire
    # root-owned system generations, so it lives in hosts/common/nix-gc.nix as
    # a launchd daemon. The `nix-housekeeping` helper above stays on PATH for
    # manual runs.

    # NOTE: the weekly icloud-evict agent was removed 2026-08-22. It evicted
    # installers that install-apps.sh re-materialised on the very next switch —
    # two automations fighting over the same bytes. Native "Optimize Mac
    # Storage" is the one durable iCloud-offload lever now.

    # ── Spoofed Chrome major refresh (login + Sunday 06:15) ───────────────────
    # Chrome ships a major every ~4 weeks and a stale one fails SILENTLY: sites
    # start refusing the browser as too old. The script self-throttles to once
    # a day, so a missed-wake burst costs one request; RunAtLoad catches up a
    # machine that has been off for a month. See scripts/chrome-ua-update.sh.
    chrome-ua-update = mkAgent "chrome-ua-update" [ ] {
      RunAtLoad = true;
      StartCalendarInterval = [{ Weekday = 0; Hour = 6; Minute = 15; }];
      # The flake pin is the floor: the script refuses any resolved major below
      # it, so a garbled API answer can never downgrade the UA.
      EnvironmentVariables.SAFARI_USER_AGENT = safariUserAgent;
    };

    # ── Downloads inbox -> this host's Drive (on change + every 15 min) ──────
    # ~/Downloads is a real local folder again since 2026-09-06 (the 2026-09-05
    # symlink broke AirDrop and the Dock stack). WatchPaths fires on any change,
    # RunAtLoad clears a login backlog, and the 15-minute tick catches a file
    # that settled after the watcher's run gave up. See
    # scripts/downloads-to-drive.sh.
    #
    # Two more sources since 2026-09-19: the Desktop on both hosts (a file
    # moves once untouched for 60 minutes, so the 15-minute tick is what
    # usually takes it) and, with sc.features.icloudFiling, iCloud's Downloads/, where
    # the iPhone's Safari saves. Each is watched at its REAL folder: ~/Desktop
    # is a symlink into the cloud (finder-tree.nix), and a watch on the link
    # would see only the link.
    downloads-sweep = mkAgent "downloads-sweep" [ "--sweep" ] {
      RunAtLoad = true;
      WatchPaths = [ "${userHome}/Downloads" ]
        ++ lib.optional (osConfig.finderTree.enable or false) osConfig.finderTree.desktopTarget
        ++ lib.optional osConfig.sc.features.icloudFiling "${paths.icloud}/Downloads";
      StartInterval = 900;
      ThrottleInterval = 10;
    };

    # ── MCP disabled-state audit (login + daily 09:45) ────────────────────────
    # The registered OAuth integrations are disabled by default (2026-09-22),
    # so this agent asserts the dormant state and never starts an OAuth client.
    #
    # The hostname is passed EXPLICITLY (same reason as the mcp-refresh alias):
    # the script's own fallback reads scutil, and macOS renames LocalHostName on
    # a Bonjour collision, which would flip a host gate. The script names no
    # server today; if one is added, gate it the way generate-mcp-config.sh
    # does (the registry's `role` and `host`), because warming a
    # server that host's configs never reference just parks a live OAuth grant
    # on the wrong machine. See scripts/mcp-auth-warm.sh.
    mcp-auth-warm = mkAgent "mcp-auth-warm" [ hostname ] {
      RunAtLoad = true;
      StartCalendarInterval = [{ Hour = 9; Minute = 45; }];   # daily
    };

    # ── Terminal windows' tmux sessions (every minute) ───────────────────────
    # What `tmux-snapshot restore` builds a restored window from
    # (terminal-tmux.zsh), so a restart costs at most the last minute. No
    # RunAtLoad: at login there is no server to read yet. See
    # scripts/tmux-snapshot.sh, deployed in scripts.nix.
    # The XDG directories: where the shell's restore looks for the snapshots and
    # the opt-out. What only a shell exports, TMUX_TMPDIR too, it cannot see.
    tmux-snapshot = mkAgent "tmux-snapshot" [ "save" ] {
      EnvironmentVariables = {
        PATH = agentPath;
        XDG_STATE_HOME = config.xdg.stateHome;
        XDG_CONFIG_HOME = config.xdg.configHome;
      };
      StartInterval = 60;
    };

    # ── Weekly filing sweep (Sunday 05:30) ───────────────────────────────────
    # The half of the filing system that keeps itself tidy: every inbox item
    # past its age (sc.filing) is archived into that root's
    # `[99] Archive/[04] Download Dumps/`. Weekly rather than daily because an
    # inbox measured in months does not need a nightly pass, and 05:30 keeps
    # it clear of the 03:00 root GC and the 04:30 resilience snapshot -- a
    # multi-day sleep collapses every missed tick into one wake, so the
    # background band is what actually protects them from each other. No
    # RunAtLoad: an archive move is not something a login should start, and a
    # missed Sunday costs one week. See scripts/filing-sweep.sh.
    filing-sweep = mkAgent "filing-sweep" [ ] {
      StartCalendarInterval = [{ Weekday = 0; Hour = 5; Minute = 30; }];   # Sunday
    };

    # ── Weekly data-resilience snapshot (Sunday 04:30) ────────────────────────
    # A sync race or account problem must never hold the only copy of the Plans
    # repo's history (it has no remote) or of the Claude brain. See
    # scripts/resilience-backup.sh.
    resilience-backup = mkAgent "resilience-backup" [ ] {
      StartCalendarInterval = [{ Weekday = 0; Hour = 4; Minute = 30; }];   # Sunday
    };

    # ── Weekly git work-in-progress snapshot (Sunday 05:45), issue #210 ───────
    # Unpushed branches, stashes, uncommitted changes and untracked files under
    # ~/Github exist on no remote, so an erase loses them; the 2026-10-21 ops
    # run found 31 such artefacts by hand. After the filing sweep's 05:30, in
    # the same band. It writes only what changed since its last verified
    # snapshot, then refreshes the erase-readiness report `pending` reads. No
    # RunAtLoad: a login should not start a walk of every repo. agentPath for
    # the flake's git (the /usr/bin one is the Command Line Tools shim). See
    # scripts/git-wip-backup.sh.
    git-wip-backup = mkAgent "git-wip-backup" [ "--weekly" ] {
      EnvironmentVariables.PATH = agentPath;
      StartCalendarInterval = [{ Weekday = 0; Hour = 5; Minute = 45; }];   # Sunday
    };

    # ── Claude Code hive-mind (ONE BRAIN PER MACHINE, in that host's Drive) ───
    # NOT one shared brain since 2026-08-24: each Mac writes to its own
    # declared Google account, so personal memory never lands in the corporate
    # Drive or the reverse, and the script repoints WITHOUT merging any link it
    # finds into the other account's hive. Daily plus RunAtLoad, to adopt new
    # projects' memory dirs. See scripts/claude-hive.sh.
    #
    # `--links-only` while the fleet feature is on (2026-11-30): a launchd agent
    # can stat the Drive hive but not list it or read a file another process
    # wrote (22,943 `open: Operation not permitted` lines in one log), so the
    # daily and at-login run does the links and nothing that reads the hive's
    # contents. Without the flag the script still works but refuses with exit 3
    # every day. The skills copy and the Codex/agy/Claude exports are the
    # switch's drive job and the session end's (fleet-session-end).
    claude-hive = mkAgent "claude-hive" (lib.optional fleetOn "--links-only") {
      RunAtLoad = true;
      StartCalendarInterval = [{ Hour = 4; Minute = 0; }];   # daily 04:00
    };

    # ── Usage Meter (menubar, resident) ───────────────────────────────────────
    # "Claude Meter" until 2026-09-21, when the app upstream was renamed: it
    # reads codex and agy usage beside Claude's, on free and paid plans, so
    # the old name had stopped describing it. Label, bundle, executable,
    # collector, cache and config-dirs variable all moved together. Usage limits,
    # collected by ~/.local/bin/usage-meter-stats on a 30 s tick.
    #
    # The old agent (its label ended in claude-meter) and the old app are retired
    # by tools-update.sh, and only AFTER this one is built and loaded, so the
    # Mac is never left with neither. home-manager boots out an agent whose
    # attribute disappeared; the app is not its to remove.
    usage-meter = mkResident "${owner.labelPrefix}.usage-meter" (scLog "usage-meter") {
      ProgramArguments = appWrapper "/Applications/Usage Meter.app/Contents/MacOS/UsageMeter" "";
      # The collector's own discovery would name these two directories
      # `default` and `claude-personal` (it derives a name from the directory);
      # this fleet has called them work and personal everywhere since the two
      # identities were split, and the usage-history CSV it writes is keyed by
      # the label, so the names are DECLARED here. `label=path`,
      # colon-separated, is the input README's "Identities" section.
      #
      # USAGE_METER_CONFIG_DIRS since the rename. The collector still accepts
      # the CLAUDE_METER_ spelling as a fallback (its own `env()` helper tries
      # the new prefix first), so declaring both would only be two spellings
      # of one value -- the drift `paths` exists to prevent.
      EnvironmentVariables = {
        USAGE_METER_CONFIG_DIRS = "work=${userHome}/.claude:personal=${userHome}/.claude-personal";
      };
    };

    # ── Stay Awake (menubar, resident, both Macs) ────────────────────────────
    # The clamshell/KVM keep-awake toggle (2026-09-06), so the host whose
    # display was switched away keeps its jobs running and comes back unlocked.
    # Deliberately its own app and its own public repo (the `stay-awake` input)
    # -- nothing Claude about it; the NOPASSWD sudoers rule it needs stays in
    # hosts/common/default.nix, the one place allowed to write /etc/sudoers.d.
    stay-awake = mkResident "${owner.labelPrefix}.stay-awake" (scLog "stay-awake") {
      ProgramArguments = appWrapper "/Applications/Stay Awake.app/Contents/MacOS/StayAwake" "";
    };

    # The claude-safari hub is DECLARED rather than self-started: until
    # 2026-08-30 the bridge's stdio MCP mode brought it up via ensureHub() as a
    # side effect of the day's first session, and dropping that MCP
    # registration left the panel reporting "bridge unreachable" with no owner.
    claude-safari-bridge = mkResident "${owner.labelPrefix}.claude-safari-bridge" (scLog "claude-safari-bridge") {
      # Name the store node binary: the bridge's `#!/usr/bin/env node` shebang
      # finds nothing on launchd's PATH, and as ProgramArguments[0] the agent
      # died at once with "env: node: No such file or directory" (exit 127,
      # respawned forever). Found 2026-09-02 -- the panel's "bridge
      # unreachable" was this, not the extension.
      #
      # Named by STORE PATH rather than through ~/.local/bin: the plist then
      # changes whenever the input moves, so home-manager reloads the agent in
      # the same switch that installs the new rev. That matters at 981b5fa,
      # where the hub/extension protocol changed (`/pull` is POST-only) -- the
      # wrapper app is rebuilt in the same switch by tools-update, whose 24h
      # cache an input bump now bypasses (scripts/src-inputs-stamp.sh).
      ProgramArguments = [ "${pkgs.nodejs}/bin/node" "${sideProjects.claudeSafari}/bridge/claude-safari-bridge.js" "--serve" ];
      # What a CHAT TURN may do in the browser, declared rather than left to
      # the bridge's own default (which is `read` today and is not this repo's
      # to fix if it ever changes). `read` = tabs, read, screenshot. `all`
      # restores the panel's ability to click, fill and navigate -- and with it
      # the prompt-injection exposure that makes it a real decision: anything
      # on a page the model reads can then ask it to act in that page, as the
      # signed-in user. Raise it deliberately, not by accident.
      EnvironmentVariables = { BRIDGE_PANEL_TOOLS = "read"; }
        // lib.optionalAttrs osConfig.sc.features.codexCli { BRIDGE_CODEX_PANEL = "1"; };
    };

  } // lib.optionalAttrs osConfig.sc.features.appInstallers {
    # ── Weekly installer pre-fetch (Saturday) ─────────────────────────────────
    # A warm-up, not the only path: every switch runs the same fetch since
    # 2026-09-06. Downloads into the LOCAL, temporary cache only what is not
    # already installed from that upstream build (install-apps' records
    # decide). Xcode rides the authenticated `xcodes` session; without one it
    # fails that entry with a log nudge, never hangs. The closure manifest is
    # paired with its store-pinned script so a stale checkout cannot warm the
    # cache from another revision (measured 2026-09-22).
    installer-refresh = mkAgent "installer-refresh"
      [ "--auto" "--log" "${repoSource}/app-sources.json" paths.installersCache ]
      {
        StartCalendarInterval = [{
          Weekday = 6;   # Saturday
          Hour = osConfig.sc.installerRefreshHour;
          Minute = 0;
        }];
      };
  } // lib.optionalAttrs fleetOn {
    # ── Fleet routing (sc.fleet.enable) ───────────────────────────────────────
    # Nothing below reads or writes the hive: a launchd agent cannot list a
    # Drive folder or read a file another process wrote (measured 2026-11-30),
    # so what needs the hive is the switch's drive job
    # (fleet export, fleet doctor) and the end of a session (fleet-session-end).
    #
    # Quota readings, at load and every ten minutes. It reads two files for
    # Claude and Codex and runs `agy -p "/usage"` through `agy-profile` for
    # each AUTOMATIC agy account that passes `agy-profile check` (never the
    # by-hand one), up to 60 s each, so a ThrottleInterval of 300 keeps a slow run
    # from being started again on top of itself; launchd has no run-time
    # limit to tighten. One history line per account per run, about 100 KB a
    # day.
    fleet-quota = mkFleetAgent "quota" [ "quota" "collect" ] {
      RunAtLoad = true;
      StartInterval = 600;
      ThrottleInterval = 300;
    };
    # The spare queue: work for an account whose week would otherwise expire.
    # Every ten minutes with no RunAtLoad (a login is not the moment to start
    # automatic work). It does nothing while `fleet pause` is in force, when no
    # Claude account is in drain or catch-up, or when the heavy slots are full,
    # so a short interval costs one `fleet quota order` call.
    fleet-spare = mkFleetAgent "spare" [ "spare" "run" "--json" ] {
      StartInterval = 600;
    };
    # The model inventory (`agy models`, about 3 s, free, the package's only
    # network call; a route never makes it) at login and daily, and the
    # ranking folded from the run records a few minutes after. Two agents
    # because an agent is one command.
    fleet-inventory = mkFleetAgent "inventory" [ "inventory" "collect" ] {
      RunAtLoad = true;
      StartCalendarInterval = [{ Hour = 6; Minute = 20; }];
    };
    fleet-rank = mkFleetAgent "rank" [ "rank" "refresh" ] {
      StartCalendarInterval = [{ Hour = 6; Minute = 35; }];
    };
  } // lib.optionalAttrs (osConfig.sc.claude.archiveMode == "full") {
    # ── Transcript backfill (daily 13:15 + login), issue #210 ────────────────
    # The SessionEnd hook misses every session that does not close cleanly (a
    # hard kill, a crash, a reboot): 345 had piled up by 2026-10-21, archived
    # only by a hand-run `archive-conversation --backfill`. This is the same
    # backfill the switch queues, on its own clock: the ledger makes a run
    # with nothing to do one batched stat, --budget 900 bounds a run with
    # arrears (the rest waits for the next tick), and a session that
    # published artifacts waits for a run that can list the Drive, which a
    # launchd agent cannot (archive-conversation.sh, the defer probe). Midday
    # rather than with the 03:00-05:45 jobs because the worker titles each
    # session through `claude -p`, which wants the network. Full-archive
    # hosts only: on an artifacts-only host no transcript may leave.
    archive-backfill = mkAgent "archive-backfill" [ "--backfill" "--quiet" "--budget" "900" ] {
      EnvironmentVariables.PATH = agentPath;
      RunAtLoad = true;
      StartCalendarInterval = [{ Hour = 13; Minute = 15; }];   # daily
    };
  } // lib.optionalAttrs osConfig.sc.features.icloudMirror {
    # ── sc.features.icloudMirror: the iCloud -> Drive mirror ─────────────────
    # One-way copy of the small [01]-[03] filing folders from iCloud into the
    # PERSONAL Drive (never the corporate one: the script itself refuses
    # a Mac that does not declare the mirror, one an employer manages, the
    # declared work account, and a destination inside that account's mount). Daily, batch band.
    icloud-drive-mirror = mkAgent "icloud-drive-mirror" [ "--apply" ] {
      RunAtLoad = true;
      StartCalendarInterval = [{ Hour = 3; Minute = 30; }];
    };

  });
}
