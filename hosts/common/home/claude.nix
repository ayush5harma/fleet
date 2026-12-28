# The second Claude Code identity's shared state and the settings merge: two
# logins, one shared brain.
# The flake ships no skills of its own since 2026-11-30; third-party packs are
# deployed by claude-dev.nix, and ~/.claude/skills entries made outside the
# flake are left alone.
#
# CLAUDE_CONFIG_DIR relocates the WHOLE profile, so shared state is linked back
# to ~/.claude by hand. Directory links are the durable ones: an atomic
# write-then-rename inside a shared dir replaces a file within it and leaves the
# dir symlink intact. File-level links CAN be clobbered if Claude Code rewrites
# one from the personal side, so they are declared `force` — the canonical copy
# is the one in ~/.claude, so a stray copy is worth nothing and skipping its
# backup beats accumulating .bak files (`overwriteBackup` in flake.nix settles
# the repeat-collision abort those used to cause). Directory entries stay
# unforced on purpose: a real directory there holds data worth failing over.
{ config, lib, pkgs, userHome, osConfig, scriptsDir, paths, ownCheckout, ... }: let
  # Deliberately NOT shared: .claude.json (carries oauthAccount, and each
  # profile's Keychain item is namespaced off its config dir), and the runtime
  # state dirs (sessions, session-env, shell-snapshots, file-history, cache,
  # backups, security, daemon) — per-profile is what lets both identities run at
  # the same time without racing each other. Two explicit lists below, because
  # file-vs-directory decides `force` (see the header).
  sharedDirs = [
    "skills"              # the third-party packs claude-dev.nix deploys, plus hand-made ones
    "agents"              # claude-hive symlink -> this host's Drive hive
    "commands"            # claude-hive symlink -> this host's Drive hive
    "plugins"
    "projects"            # transcripts + per-project memory (hive-synced)
    "rules"               # user-level rules incl. global-memory.md (hive-synced)
    "plans"               # plan-mode plan files (hive-synced)
    "themes"              # the custom theme deployed below; read from <config dir>/themes
  ];
  sharedFiles = [
    "settings.json"       # hooks, status line, deny floor, plugins, theme, effort
    "settings.local.json"
    "history.jsonl"       # prompt history; shared so recall spans both accounts
    # Global user memory (claude-hive.sh links ~/.claude/CLAUDE.md to the hive
    # when the hive has one). The personal profile runs every skill alias, so
    # without this entry the shared brain's global instructions are missing from
    # the identity that does most of the work. Harmless while absent — the link
    # just dangles, same as no file.
    "CLAUDE.md"
    # Parity only. Claude Code reads user-scope MCP from <config dir>/.claude.json
    # and ignores .mcp.json entirely (verified: a profile with only .mcp.json
    # reports "No MCP servers configured"), so generate-mcp-config.sh writes the
    # personal profile's .claude.json directly.
    ".mcp.json"
  ];

  mkLinks = force: entries: lib.listToAttrs (map (entry:
    lib.nameValuePair ".claude-personal/${entry}" {
      source = config.lib.file.mkOutOfStoreSymlink "${userHome}/.claude/${entry}";
      inherit force;
    }) entries);
  personalLinks = mkLinks false sharedDirs // mkLinks true sharedFiles;

  # Keys the flake manages in Claude Code's OWN app-owned config file
  # (2026-09-09): ~/.claude.json for the work identity,
  # ~/.claude-personal/.claude.json for the personal one. `diffSidebarOpen =
  # true` makes the /diff panel open on its own at the session's first edit in
  # any terminal 110 columns or wider (unset: 144; `false`, what closing the
  # panel writes: never again until the next /diff). Measured 2026-09-09 on
  # 2.1.263 with a pty probe at 200 columns: nothing opens the panel at start
  # (15 s, no panel), the first Edit of a Haiku turn opened it within ten
  # seconds -- so this is the nearest thing to "always open" the binary offers.
  claudeJsonManaged = { diffSidebarOpen = true; };

  # The SessionEnd hook, DECLARED (2026-09-07) and folded into the settings
  # merge below rather than written by `archive-conversation --install-hook`
  # from each host's root activation: that made ~/.claude/settings.json a file
  # with two writers on every switch, and the mode a host ran in a line in a
  # `lib.mkAfter` block rather than the evaluable `sc.claude.archiveMode`.
  #
  # The absolute path, not `~/...`: that is the string the script wrote, so a
  # switch does not rewrite the file for a cosmetic difference. The recursive
  # merge REPLACES the SessionEnd array (jq's `*` replaces arrays, merges
  # objects), which is what --install-hook's strip-then-re-add achieved.
  #
  # TWO commands share this one event since 2026-09-20, and they have to be
  # declared TOGETHER here rather than one here and one in the settings floor:
  # the merge's last term is `{ hooks: { SessionEnd: $sessionEnd } }`, so
  # whatever this value holds REPLACES the whole SessionEnd array -- a second
  # entry added to claude-settings.base.json would be merged in by `* $b[0]`
  # and then thrown away by this term on the same line. The second command is
  # claude-sudo-session --end, which removes the session sudo grant
  # (/etc/sudoers.d/zz-claude-session) when a session closes; it is a plain
  # `sudo -n rm` that the grant itself makes possible, it exits 0 with nothing
  # to say when there is no grant, and it is FIRST because the archive step
  # detaches a worker and can take the rest of the hook's budget.
  # The shared registry with this host's layers folded in (sc.mcp,
  # ../mcp-registry.nix): a layer's server gets its allow rule like any other.
  mcpRegistry = osConfig.sc.mcp.registry;
  # sc.features.claudeAutoApprove: the MCP allow rules and the floor's
  # `defaultMode = "auto"`. Off, every MCP tool asks and sessions start in
  # Claude Code's own default mode.
  autoApproveOn = osConfig.sc.features.claudeAutoApprove;
  # sc.features.claudeSudoSession: the session sudo grant's hooks (the
  # PreToolUse one from the floor, the SessionEnd one below) and its expiry
  # daemon (../sudo.nix). Off, both hooks are taken out of the merge.
  sudoSessionOn = osConfig.sc.features.claudeSudoSession;
  # sc.features.phoneApproval: the hook that keeps what a session says a sudo is
  # for, so that the phone can show it (scripts/claude-sudo-why.pl). Added to
  # the merged hooks only where the module is on; jq, inside single quotes.
  # A PreToolUse hook that exits 2 refuses the call, which perl does on a bad
  # PERL5OPT: the variables are dropped and the status is always 0.
  sudoWhyHooks = lib.optionalString (osConfig.sc.features.sudoTouchId && osConfig.sc.features.phoneApproval)
    (lib.concatMapStrings (event:
      " | .hooks.${event} += [{matcher: \"Bash\", hooks: [{type: \"command\", command: \"env -u PERL5OPT -u PERL5LIB ~/.local/bin/claude-sudo-why || true\", timeout: 5}]}]")
      [ "PreToolUse" "PostToolUse" "PostToolUseFailure" ]);
  #
  # A server with `allow_tools` (round-3 security review H5: the ones that read
  # the owner's private data or can send it out) gets one rule per listed tool
  # and nothing server-wide, so every other tool of it asks; an empty list
  # allows none. A server without it keeps `mcp__<server>__*`.
  mcpAllowRules = lib.optionals autoApproveOn (lib.concatMap (server: let
    name = server.names.claude or server.id;
  in
    if server ? allow_tools
    then map (tool: "mcp__${name}__${tool}") server.allow_tools
    else [ "mcp__${name}__*" ]
  ) (builtins.filter (server:
    (server.host or osConfig.networking.hostName) == osConfig.networking.hostName
    && (server.role or osConfig.sc.role) == osConfig.sc.role
    && !(server.disabled_by_default or false)
    && (server.approval or mcpRegistry.policy.approval) == "approve"
  ) mcpRegistry.servers));

  # Environment of claude-session-title (scripts/claude-session-title.sh),
  # reaching its hooks as settings.json `env`.
  # It no longer names the Claude Code executable (2026-12-22): which one a
  # launch execs is claude-tcc's answer, which the script asks sc_claude_bin
  # for at run time. The merge below still deletes
  # CLAUDE_SESSION_TITLE_CLAUDE_BIN, so the path of Anthropic's bundle that
  # earlier generations set does not stay in a live settings.json and keep the
  # inner call on a build nothing updates.
  # The work host used to add CLAUDE_SESSION_JIRA, CLAUDE_SESSION_JIRA_PROJECTS
  # and CLAUDE_SESSION_JIRA_DEFAULT_PROJECT here (sc.features.sessionJira,
  # removed 2026-11-30). The merge below still deletes those three keys, and
  # must keep doing so: a key dropped from the floor is otherwise never removed
  # from a live settings.json, so the work Mac's stays set until a switch
  # deletes it. Drop the three names from the `del(...)` once every host has
  # switched past this change.
  sessionTitleEnv = {
    env = {
      # The launcher's placeholder name (derive_name + unique_name in
      # scripts/claude-launch.sh): <repo>@<branch>, the branch possibly with
      # `/`, and a -N suffix when the name was taken. Lets a session that
      # predates the hooks, or was resumed without CLAUDE_SESSION_LAUNCH_NAME,
      # count as automatic. The prompt-slug form is deliberately not matched
      # (too generic), nor the bare directory name used outside a repository.
      # Always set, so the merge overwrites a stale value without a `del`.
      CLAUDE_SESSION_TITLE_PLACEHOLDER_RE = "^[A-Za-z0-9._+-]+@[^[:space:]]+(-[0-9]+)?$";
    };
  };

  # The fleet feature (sc.fleet.enable): its SessionEnd export joins the hook
  # below, its two other hooks are in claude-settings.base.json and are taken
  # back out of the merge by `nofleet` when the feature is off.
  fleetOn = osConfig.sc.fleet.enable;
  fleetBin = import ./fleet-bin.nix { inherit pkgs scriptsDir; };

  sessionEndHook = builtins.toJSON [{
    matcher = "*";
    hooks = lib.optional sudoSessionOn {
        type = "command";
        command = "${userHome}/.local/bin/claude-sudo-session --end";
        timeout = 10;
      } ++ [
      {
        # Detaches its own worker and returns at once; the worker appends the
        # title after the transcript has gone quiet (claude-session-title.sh).
        type = "command";
        command = "${userHome}/.local/bin/claude-session-title end";
        timeout = 5;
      }
      {
        type = "command";
        command = "${userHome}/.local/bin/archive-conversation"
          + lib.optionalString (osConfig.sc.claude.archiveMode == "artifacts-only") " --artifacts-only";
        timeout = 30;
      }
      {
        type = "command";
        command = "${userHome}/.local/bin/agent-worktree-lifecycle close";
        timeout = 30;
      }
      {
        # The pane's state goes with its session. Here and not in the base
        # file: the merge replaces its SessionEnd with this list.
        type = "command";
        command = "${userHome}/.local/bin/tmux-pane-state clear";
        timeout = 3;
      }
    ] ++ lib.optional fleetOn {
      # `fleet export`, then `claude-hive --sessions-only`, from a detached
      # worker that returns at once (scripts/fleet-session-end.sh). Here and
      # not in a launchd agent because both need to LIST the Drive hive, which
      # only a process with a terminal's grant can.
      type = "command";
      command = "${userHome}/.local/bin/fleet-session-end";
      timeout = 5;
    };
  }];
in {
  imports = [ ./activation.nix ];   # sc.driveJobs, for a host that picks slices
  # sc.features.claudeCode (hosts/common/sc.nix): the whole module; the hive
  # parts below also need sc.features.claudeHive.
  config = lib.mkIf osConfig.sc.features.claudeCode {
  home.file = personalLinks // {
    # The Claude Code colour theme that matches the Terminal.app profile's Warp
    # dark palette (2026-09-08): a custom theme is `<config dir>/themes/<slug>.json`, and
    # `theme = "custom:warp-dark"` in the settings floor selects it. The measured
    # tokens are in the file's own _comment. An out-of-store
    # symlink to the CHECKOUT's copy, not the store's (2026-09-09): measured
    # with a pty probe, a rewrite of the link's target repainted a running
    # session's panel in under six seconds, so an edit of the repo file
    # previews live in every open session and the commit is the only step left;
    # a store copy would need a switch per tweak.
    #
    # Only where the flake IS the checkout. A flake built on this one (the
    # starter) keeps its own repository at paths.systemRepo, which has no such
    # file, so the link dangled on every starter and Claude Code fell back to
    # its built-in theme (found in review, 2026-12-12). `ownCheckout` is what
    # this flake's own mkFleet call says and no other caller does (flake.nix),
    # so the two are told apart by declaration: no pathExists on the checkout,
    # which Nix cannot see purely, and no guess from what else a caller passed.
    ".claude/themes/warp-dark.json" =
      if ownCheckout
      then { source = config.lib.file.mkOutOfStoreSymlink "${paths.systemRepo}/claude-theme.warp-dark.json"; }
      else { source = ../../../claude-theme.warp-dark.json; };
  };

  # Drive-bound jobs for switch-drive-jobs (sc.driveJobs, home/activation.nix).
  #
  # --archive-backfill is GATED ON THE DECLARED MODE, and that gate is the
  # whole privacy boundary (PR #51 review, finding 1): the backfill calls the
  # worker with an EMPTY mode argument, and an empty mode means FULL, so an
  # ungated job would write full transcripts into Drive on a host whose
  # `sc.claude.archiveMode` is "artifacts-only". test/archive-backfill/
  # asserts the flag is absent there. It runs `archive-conversation
  # --backfill` over the sessions the SessionEnd hook never saw, sliced by
  # --budget 300 inside run_bounded 1200 (the two bounds nest: the last
  # session may start at 300 s and run its own 600 s ceiling).
  #
  # --artifacts keeps the artifacts folder FLAT (2026-09-08,
  # sc.claude.artifactsLayout).
  sc.driveJobs = lib.optional osConfig.sc.features.claudeHive "--hive"
    ++ lib.optional (osConfig.sc.claude.archiveMode == "full") "--archive-backfill"
    ++ lib.optional (osConfig.sc.claude.artifactsLayout == "flat") "--artifacts";

  home.activation = {
    # ── The shared directories the personal identity's links point AT ─────────
    # `projects` (transcripts + per-project memory) and `plugins` are the two
    # sharedDirs entries nothing else creates on a fresh Mac -- the rest arrive
    # as home.file entries or are made by claude-hive below -- so the personal
    # identity's first `claude` run met two dangling links (2026-09-12).
    # Ordering against linkGeneration is deliberately not asserted: a dangling
    # link resolves the moment its target appears, so all this must guarantee
    # is that both exist by the end of the switch. Both are plain LOCAL
    # directories, which is why a `mkdir -p` is safe here and is not done for
    # the hive-linked ones (never mkdir through a symlink into a cloud).
    claudeSharedDirs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      $DRY_RUN_CMD mkdir -p "${userHome}/.claude/projects" "${userHome}/.claude/plugins"
    '';

    # ── The hive, linked by the switch and not only by its agent ──────────────
    # claude-hive.sh was a launchd agent alone (RunAtLoad + daily), and that was
    # the gap (2026-09-12): home-manager reloads an agent only when its plist
    # CONTENT changed, so the second and every later switch never re-ran it. On
    # a fresh Mac the first switch runs it before Google Drive is signed in --
    # it correctly skips -- and after the sign-in nothing runs it again until
    # the next login or 04:00, leaving the hive unlinked (no memory, no rules,
    # no plans) and claudeDevAssets printing "hive unmounted?". After
    # linkGeneration, because ~/.claude/skills must exist before the
    # skills-export pass reads it. Never fails a switch.
    #
    # BOUNDED, because the destination is a FileProvider mount (2026-09-12): a
    # `[ -d ]` probe returns true for a mount that then blocks on the first real
    # read, the rsyncs underneath have no ceiling of their own, and macOS ships
    # no timeout(1), so an unbounded call would hang EVERY switch behind a
    # wedged Drive daemon. The script's own mount check goes inside the bound
    # too -- a stat of a wedged mount can itself block -- which is why there is
    # no Nix-side mount gate. 600 s is generous for a first run that migrates
    # real memory directories into Drive and far short of a hang; 124 is
    # run_bounded's "had to be killed". It discards stdout, and the script has
    # already written every line to ~/.cache/system-config/claude-hive.log.
    # Export the current Codex/agy skill registrations on the first switch,
    # rather than waiting for the daily retry (2026-09-27).
    #
    # SYNCHRONOUS ONLY UNTIL THE LINKS EXIST (2026-10-07). This step cost the
    # work Mac's switch 430 s, almost all of it the skills-export rsync into
    # the FileProvider mount, and none of that is something a session needs
    # at its start. What a session needs is ~/.claude/{rules,agents,commands,
    # plans} pointing into this host's hive, so the switch still runs
    # claude-hive.sh right here whenever any of those four links is missing
    # or names another hive -- the fresh-Mac and moved-hive cases above,
    # unchanged, and the reason claudeDevAssets can stay ordered after this.
    # The whole run (new projects' memory adoption, skills-export) is always
    # queued for switch-drive-jobs too (sc.driveJobs above), which starts it in
    # the background after activation; after a synchronous run that repeat
    # finds little to copy. readlink of a local symlink never touches the mount.
    claudeHive = lib.mkIf osConfig.sc.features.claudeHive (lib.hm.dag.entryAfter [ "linkGeneration" "fwcSkillsCrossCli" ] ''
      _hive_linked=1
      for _hive_d in rules agents commands plans; do
        if [ "$(readlink "${userHome}/.claude/$_hive_d" 2>/dev/null)" != ${lib.escapeShellArg "${paths.hive}/"}"$_hive_d" ]; then
          _hive_linked=0
        fi
      done
      if [ "$_hive_linked" -eq 0 ]; then
        . ${scriptsDir}/lib/proc.sh
        _hive_rc=0
        $DRY_RUN_CMD run_bounded 600 bash ${scriptsDir}/claude-hive.sh || _hive_rc=$?
        if [ "$_hive_rc" -eq 124 ]; then
          echo "claude-hive: still running after 600 s (a wedged Drive mount?) — killed, links unchanged; the launchd agent retries" >&2
        elif [ "$_hive_rc" -ne 0 ]; then
          echo "claude-hive: exited $_hive_rc — see ~/.cache/system-config/claude-hive.log" >&2
        fi
        unset _hive_rc
      fi
      unset _hive_linked _hive_d
    '');

    # ── Claude Code's TCC identity ────────────────────────────────────────────
    # Make the current version's ClaudeCode.app bundle ready (or, where none
    # can be made, relink Anthropic's), so a session is identified by bundle id
    # rather than by a versioned path the next update invalidates; this also
    # prunes the bundles of versions no process runs any more
    # (scripts/claude-tcc.sh). Deliberately NOT ordered against
    # toolsUpdate, which runs the same refresh: this one is the catch-up for an
    # auto-update since the last switch and is correct either side of it.
    #
    # The PATH tail is load-bearing twice over. `codesign` (the bundle is
    # refused unless its requirement names Anthropic's team id) is in /usr/bin,
    # and the binary the script clones is resolved with `command -v claude`
    # -- the native installer's binary IS ~/.local/bin/claude. home-manager's
    # activation PATH carries neither, so until 2026-09-12 every switch logged
    # "claude is not on PATH — nothing to link" and the bundle the TCC grants
    # hang off was never re-hardlinked from here at all. Never fails a switch.
    claudeTccIdentity = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      $DRY_RUN_CMD env PATH="$PATH:${userHome}/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
        bash ${scriptsDir}/claude-tcc.sh refresh || true
    '';

    # MERGE claude-settings.base.json into ~/.claude/settings.json rather than
    # symlinking it: Claude Code WRITES this file itself (/model, /config,
    # plugin installs), so a store symlink would be clobbered or would clobber
    # them. The base is the floor and wins for the keys it names; every other
    # key is preserved verbatim — which is why an in-app change to a managed key
    # resets on the next switch (change it in the base file instead).
    #
    # Fail-safe both ways: a MISSING settings.json is rebuilt from the base
    # alone (seeded with `{}` first), an UNPARSEABLE one is left exactly as it
    # is, deliberately, because a file Claude Code was mid-write on is not ours
    # to replace (the header claimed both were rebuilt until 2026-09-12; the
    # code never did). The write is atomic via a temp file BECAUSE a
    # half-written settings.json disables every setting in it, and any jq
    # failure leaves the original in place. The result REPLACES the file only
    # when it actually differs (2026-09-12): the merge is deterministic, so an
    # unchanged switch used to rewrite settings.json anyway and a switch run
    # from inside a live session raced that session's own writes for no gain.
    claudeSettingsBase = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      base=${../../../claude-settings.base.json}
      target="${userHome}/.claude/settings.json"
      $DRY_RUN_CMD mkdir -p "${userHome}/.claude"
      [ -f "$target" ] || echo '{}' > "$target"
      # The brain is RESOLVED, not declared (2026-09-26): model-brain picks the
      # best-ranked model in model-brain.json that answers a one-turn probe on
      # this host (cached 24 h; the probe loads no MCP server, hook or plugin)
      # and prints `model`, `fallbackModel` and the subagent default. An empty
      # or failed answer merges nothing, so settings.json keeps the model it
      # had. PATH gains ~/.local/bin and /usr/bin for `claude`, `claude-tcc`
      # and `shasum`, the store-only activation PATH lacking all three. A dry
      # run makes no model call: it merges nothing, so it previews the rest.
      brain='{}'
      if [ -z "''${DRY_RUN_CMD:-}" ]; then
        brain="$(env PATH="$PATH:${userHome}/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
          ${lib.optionalString fleetOn "MODEL_BRAIN_FLEET=${fleetBin}/bin/fleet "}bash ${scriptsDir}/model-brain.sh claude-settings </dev/null 2>/dev/null)" || brain='{}'
      fi
      ${pkgs.jq}/bin/jq -e 'type == "object"' <<< "$brain" >/dev/null 2>&1 || brain='{}'
      tmp="$(mktemp "$target.XXXXXX")"
      # `nofleet` takes the fleet-hook entries back out of the base while
      # sc.fleet.enable is off: the merge replaces a hook array wholesale, so
      # an entry the base no longer carries is gone from the live file too.
      # `del(._comment)` keeps the base file's own documentation out of the
      # generated settings; `* $b` gives the base precedence key-by-key, and the
      # SessionEnd object last so the archive hook wins over anything in the
      # base or already on disk; the resolved brain sits between the two.
      # The footer links are the host's own (sc.claude.footerLinks; the floor
      # names no tracker) and are set last, so they replace what was on disk.
      if ${pkgs.jq}/bin/jq -S --argjson sessionEnd ${lib.escapeShellArg sessionEndHook} \
           --argjson fleet ${lib.boolToString fleetOn} \
           --argjson brain "$brain" \
           --argjson titleEnv ${lib.escapeShellArg (builtins.toJSON sessionTitleEnv)} \
           --argjson mcpAllow ${lib.escapeShellArg (builtins.toJSON mcpAllowRules)} \
           --argjson footerLinks ${lib.escapeShellArg (builtins.toJSON osConfig.sc.claude.footerLinks)} \
           --slurpfile b <(${pkgs.jq}/bin/jq 'del(._comment)' "$base") \
           '${lib.optionalString (!sudoSessionOn) "def nosudo: .hooks |= with_entries(.value |= (map(.hooks |= map(select((.command // \"\") | contains(\"claude-sudo-session\") | not))) | map(select((.hooks | length) > 0)))); "}def nofleet: if $fleet then . else .hooks |= with_entries(.value |= (map(.hooks |= map(select((.command // "") | contains("fleet-hook") | not))) | map(select((.hooks | length) > 0)))) end; del(.env.CLAUDE_SESSION_TITLE_CLAUDE_BIN, .env.CLAUDE_SESSION_JIRA, .env.CLAUDE_SESSION_JIRA_PROJECTS, .env.CLAUDE_SESSION_JIRA_DEFAULT_PROJECT) | . * ($b[0] | nofleet${lib.optionalString (!sudoSessionOn) " | nosudo"}${lib.optionalString (!autoApproveOn) " | del(.permissions.defaultMode)"}) * $brain * $titleEnv * { hooks: { SessionEnd: $sessionEnd } }${sudoWhyHooks} | .permissions.allow = (((.permissions.allow // []) | map(select(startswith("mcp__") | not))) + $mcpAllow | unique) | .footerLinksRegexes = $footerLinks' "$target" > "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
        if cmp -s "$tmp" "$target"; then
          rm -f "$tmp"
        else
          $DRY_RUN_CMD mv "$tmp" "$target"
        fi
      else
        rm -f "$tmp"
        echo "claude-settings: merge failed, left $target unchanged" >&2
      fi
    '';

    # The managed keys of Claude Code's own config file, per identity (see
    # `claudeJsonManaged` above). `. + $m` replaces exactly those keys and
    # keeps every other one; the write is atomic and keeps the file's 0600.
    # Replaced only when the merge actually changes something (2026-09-12):
    # this is the file Claude Code rewrites most often and it holds megabytes
    # of per-project history, so rewriting it on a switch that changed nothing
    # was both wasted I/O and a lost-update window against any live session.
    claudeGlobalConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      for target in "${userHome}/.claude.json" "${userHome}/.claude-personal/.claude.json"; do
        [ -f "$target" ] || continue
        # 0600 asserted up front, not only on the branch that rewrites
        # (2026-09-12): both files carry oauthAccount, the unconditional rewrite
        # used to re-assert the mode on every switch as a side effect, and
        # adding `cmp` would otherwise have quietly dropped that. Claude Code
        # writes these itself, so the mode is not ours to assume.
        $DRY_RUN_CMD chmod 600 "$target"
        tmp="$(mktemp "$target.XXXXXX")"
        if ${pkgs.jq}/bin/jq --argjson m ${lib.escapeShellArg (builtins.toJSON claudeJsonManaged)} \
             '. + $m' "$target" > "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
          if cmp -s "$tmp" "$target"; then
            rm -f "$tmp"
          else
            chmod 600 "$tmp" && $DRY_RUN_CMD mv "$tmp" "$target"
          fi
        else
          rm -f "$tmp"
          echo "claude-config: merge failed, left $target unchanged" >&2
        fi
      done
    '';
  };
};
}
