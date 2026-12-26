# The development-task workflow for Claude Code, on both hosts: the claude-task
# launcher (a background session in its own worktree), the user-level agents
# and rules it leans on (dev-workflow.md and model-routing.md), claude-team,
# and the third-party skill packs the stages draw on.
# The flake ships no skills of its own since 2026-11-30 (the dev-task skill
# went; claude-task now points the session at dev-workflow.md). The practices
# come from Addy Osmani's writing on AI-assisted engineering; the rule file
# names the sources.
#
# Skill packs are loaded as PLUGINS, not copied skill by skill: Claude Code
# auto-loads any folder under ~/.claude/skills that carries a
# .claude-plugin/plugin.json as the plugin <name>@skills-dir -- no
# marketplace, no `claude plugin install`, no mutable plugin cache. So each
# pack is one pinned `flake = false` input linked as ONE store path, and its
# skills, commands, agents and hooks load as a unit. Adding a pack: one input
# in flake.nix, one entry in `packs`. Measured 2026-09-05 with agent-skills
# 0.6.8 on Claude Code 2.1.261: the bare skill name
# (`spec-driven-development`) still invokes a plugin skill while nothing else
# claims it.
#
# ~/.claude/agents and ~/.claude/rules are hive LINKS into this host's Drive
# account (claude-hive.sh), so the files below are COPIED into them on every
# switch rather than symlinked: a store symlink inside a Drive folder syncs as
# a stub, and the other Mac would receive a dangling link. The flake is the
# source of truth and the copy is a floor. Skipped, with a line on stderr, when
# the hive is unmounted (a dangling link is not a directory), so an offline
# Drive never fails a rebuild.
{ lib, pkgs, inputs, userHome, scriptsDir, hostDir, osConfig, ... }: let
  inherit (import ../activation-steps.nix { inherit lib; }) actRun;
  # Pinned skill packs, each a checkout shaped as a Claude Code plugin.
  packs = [ inputs.agentSkills eccPlugin ];

  # ECC loads WHOLE as far as skills, agents and commands go, but never as the
  # raw checkout (owner's choice, 2026-10-02: "whole pack, hooks off"). Its
  # hooks/hooks.json, picked up by convention, wires about 25 node hooks into
  # every session: gateguard refuses each Edit/Write until Claude has listed
  # importers and schema facts, Stop runs formatters and typecheckers with a
  # 300 s timeout, an observe hook writes on every tool call, and its
  # PreToolUse/PostToolUse/PreCompact entries overlap claude-delegation-guard
  # and claude-precompact. Its .mcp.json starts chrome-devtools-mcp through
  # npx in every session. So the plugin is a KEEP-LIST copy of the top-level
  # entries Claude Code loads or the skills link into (7 skills and commands
  # reach into rules/ and scripts/); anything upstream adds at the top level,
  # a new hook file included, stays out until it is named here. It also keeps
  # the hive's skills export (claude-hive.sh, `rsync -aL` of ~/.claude/skills
  # into Drive) at about 11 MB instead of the checkout's 64 MB and 4,211
  # files. Symlinks are dropped too: both rsyncs that read this tree follow
  # them (-L), so an absolute one upstream would copy a local file into Drive.
  #
  # A file filter cannot see code that runs from INSIDE kept files, and the
  # input follows main, so two checks fail evaluation instead of loading it:
  # the manifest may carry only the keys it carries today (Claude Code 2.1.287
  # also accepts hooks, monitors -- unsandboxed watch scripts -- settings,
  # binaries, channels, mcpServers and lspServers there, inline or as paths),
  # and no skill, command or agent may declare `hooks:`/`mcpServers:`
  # frontmatter or a `!`cmd`` / ```! block, which runs shell on invocation.
  # None of either on the day this landed (ECC 2.2.3, ef648e0).
  #
  # Its skills reach codex and agy through the crosscli call below like every
  # other pack (the owner's 2026-09-27 default); the 14 skill files that link
  # `../../` or `${CLAUDE_PLUGIN_ROOT}` into the pack resolve only in Claude.
  eccKeep = [ ".claude-plugin" "agents" "commands" "rules" "scripts" "skills" "LICENSE" "README.md" "package.json" ];

  # Second filter, on USAGE (2026-11-30): of the 328 skills, 99 commands and 72
  # agents the pack ships, a 30-day scan of the personal Mac's transcripts found none
  # invoked, and every one of them sits in the skill listing and the agent
  # roster of every session (432 skills and about 90 agent types were installed
  # that day), on codex and agy too, which read the same copy. The supported
  # switch is not available for them: `skillOverrides` (code.claude.com/docs/en/
  # skills, "Override skill visibility from settings"; shape: an object of
  # skill name to "on", "name-only", "user-invocable-only" or "off") is
  # documented as not applying to plugin skills, and there is no equivalent
  # for a plugin's agents. The flake's own plain skills are six and all are on
  # the list, so no skillOverrides object is rendered. So this is the same
  # mechanism as eccKeep: what is not named stays out of the deployed copy.
  # The names come from two files: the shared claude-skills-keep.json (a
  # hand-edited `always`) and this host's own usage,
  # hosts/<host>/claude-skills-keep.json, written there by `fleet skills-used
  # --write-keep-list` (names and counts only; under `hosts` in the shared
  # file until 2026-12-03).
  #
  # PER HOST, and only for a host that has measured itself: the filter applies
  # when this host's folder (`hostDir`: hosts/<registry key>/, in the caller's
  # hostsDir for a flake built on this one) has that
  # file, and then keeps its names plus `always` and NOTHING another host
  # measured. A host
  # with no file keeps the whole pack exactly as before this filter existed, so
  # a Mac nobody has measured yet never loses skills because another Mac did not
  # use them. A name keeps an ECC skill, command or agent when it is bare or
  # carries the `ecc:` prefix; another plugin's prefix never does. Skills and
  # commands share one set because a command is typed (`/ecc:x`) or reached
  # through the Skill tool. To bring one back: add its name to `always` and
  # switch.
  skillsKeep = builtins.fromJSON (builtins.readFile ../../../claude-skills-keep.json);
  ownKeepFile = hostDir + "/claude-skills-keep.json";
  eccFiltered = builtins.pathExists ownKeepFile;
  ownUsage = if eccFiltered then builtins.fromJSON (builtins.readFile ownKeepFile) else { };
  keepNames = kind:
    lib.attrNames (ownUsage.${kind} or { })
    ++ ((skillsKeep.always or { }).${kind} or [ ]);
  eccNameOf = n:
    if lib.hasPrefix "ecc:" n then lib.removePrefix "ecc:" n
    else if lib.hasInfix ":" n then null
    else n;
  eccKeepNames = kinds: lib.unique (lib.filter (n: n != null) (map eccNameOf (lib.concatMap keepNames kinds)));
  eccKeepSkills = eccKeepNames [ "skills" "slash" ];
  eccKeepAgents = eccKeepNames [ "agents" ];
  eccManifestKeys = [ "name" "version" "description" "author" "homepage" "repository" "license" "keywords" "userConfig" "skills" "commands" "agents" "mcpServers" ];
  eccManifest = builtins.fromJSON (builtins.readFile "${inputs.ecc}/.claude-plugin/plugin.json");
  eccDirFiles = dir: pick: map (n: "${inputs.ecc}/${dir}/${pick n}") (lib.attrNames (builtins.readDir "${inputs.ecc}/${dir}"));
  eccMarkdown = lib.filter (f: lib.hasSuffix ".md" f && builtins.pathExists f)
    (eccDirFiles "skills" (n: "${n}/SKILL.md") ++ eccDirFiles "commands" lib.id ++ eccDirFiles "agents" lib.id);
  eccRunsCode = f: let
    text = builtins.readFile f;
    front = if lib.hasPrefix "---\n" text then lib.head (builtins.split "\n---" (lib.removePrefix "---\n" text)) else "";
    frontKey = lib.any (l: lib.hasPrefix "hooks:" l || lib.hasPrefix "mcpServers:" l) (lib.splitString "\n" front);
    bang = lib.any (l: lib.hasPrefix "!`" l || lib.hasInfix " !`" l || lib.hasInfix "\t!`" l || lib.hasInfix "```!" l) (lib.splitString "\n" text);
  in frontKey || bang;
  eccCodeFiles = map (lib.removePrefix "${inputs.ecc}/") (lib.filter eccRunsCode eccMarkdown);
  eccPlugin =
    assert lib.assertMsg (lib.subtractLists eccManifestKeys (lib.attrNames eccManifest) == [ ] && (eccManifest.mcpServers or { }) == { })
      "claude-dev: ECC's plugin.json now has keys outside eccManifestKeys (${toString (lib.subtractLists eccManifestKeys (lib.attrNames eccManifest))}) or MCP servers; the hooks-off copy may not cover them";
    assert lib.assertMsg (eccCodeFiles == [ ])
      "claude-dev: ECC files now run code on their own (hooks/mcpServers frontmatter or a !`cmd` block): ${toString eccCodeFiles}";
    lib.cleanSourceWith {
      name = "ecc-plugin";
      src = inputs.ecc;
      filter = path: type: let
        parts = lib.splitString "/" (lib.removePrefix "${inputs.ecc}/" (toString path));
        top = lib.head parts;
        entry = lib.removeSuffix ".md" (lib.elemAt parts 1);
      in type != "symlink" && lib.elem top eccKeep
        && (if !eccFiltered || lib.length parts < 2 then true
            else if top == "skills" || top == "commands" then lib.elem entry eccKeepSkills
            else if top == "agents" then lib.elem entry eccKeepAgents
            else true);
    };
  # Owner's choice, 2026-10-02: common plus the fleet's languages; on 2026-11-30
  # `common` went, because it loaded in every session (19.9 KB of the roughly
  # 85 KB measured that day at session start) and contradicted the fleet's own
  # rules in places (Haiku for code generation, agents to run unprompted, never
  # bypass mode, allowedTools in ~/.claude.json, commit attribution). What stays
  # are the language packs, each a SUBDIRECTORY of ~/.claude/rules/ecc because
  # file names repeat across packs (coding-style.md, testing.md, ...), which is
  # also how ECC's README installs them. They carry `paths:` frontmatter and
  # load only beside matching files. Their "extends common/..." lines now point
  # at a folder that is not there; they are plain text, not imports, so nothing
  # breaks. The removal reaches a Mac that already has ecc/common without any
  # extra step: the rsync in claudeDevAssets runs with --delete over a tree the
  # flake wholly owns, and `common` is simply no longer in the source.
  eccRulePacks = [ "python" "swift" "typescript" "web" ];
  eccPrecedence = pkgs.writeText "ecc-precedence.md" ''
    # ECC rules: precedence

    The rule packs beside this file come from ECC (affaan-m/ECC), installed by
    the system-config flake, and load only beside the language they cover. Take
    their coding conventions, patterns and test advice. Where one of them says
    anything about which model to use, which agents run unprompted, permission
    mode or settings, or commit attribution, the fleet's rules win: model-routing.md
    and dev-workflow.md in ~/.claude/rules, any CLAUDE.md, and the session's own
    attribution lines. ECC's common pack is not installed, so a "see common/..."
    pointer in a pack leads nowhere.
  '';
  eccRules =
    assert lib.assertMsg (lib.all (n: builtins.pathExists "${inputs.ecc}/rules/${n}") eccRulePacks)
      "claude-dev: an ECC rule pack in eccRulePacks is gone upstream (${toString eccRulePacks})";
    pkgs.linkFarm "ecc-rules" (map (n: { name = n; path = "${eccPlugin}/rules/${n}"; }) eccRulePacks
      ++ [ { name = "PRECEDENCE.md"; path = eccPrecedence; } ]);

  packName = src: let manifest = "${src}/.claude-plugin/plugin.json"; in
    if builtins.pathExists manifest
    then (builtins.fromJSON (builtins.readFile manifest)).name
    else throw "claude-dev: ${src} has no .claude-plugin/plugin.json, so it cannot load from ~/.claude/skills as a plugin";
  packNames = map packName packs;
  packFiles =
    assert lib.assertMsg (lib.unique packNames == packNames) "claude-dev: two skill packs share a plugin name (${toString packNames})";
    lib.listToAttrs (lib.zipListsWith (n: src: lib.nameValuePair ".claude/skills/${n}" { source = "${src}"; }) packNames packs);

  # A pack with NO .claude-plugin/plugin.json of its own cannot load through
  # `packs` above (`packName` throws on it, confirmed by trying it against
  # FWC SwiftUI Skills, 2026-09-21): it ships in the plain Agent-Skills
  # format, just `skills/<name>/SKILL.md` folders. Claude Code does not need
  # a manifest for that shape either -- a bare `~/.claude/skills/<name>/
  # SKILL.md` loads exactly like any plugin-less skill -- so each skill in the pack is deployed individually instead of as one
  # plugin unit. `fwcSkillNames` is read from the checkout rather than typed,
  # so a skill the upstream repo adds later needs no Nix change here.
  # The rules every agent CLI shares, rendered once (agent-rules/default.nix);
  # claude/ is copied into ~/.claude/rules beside claude-rules/ below.
  agentRules = import ../../../agent-rules { inherit pkgs scriptsDir; };

  # agentSkills (above) is a full manifest-carrying plugin, deployed to Claude
  # Code as ONE unit -- but codex and agy do not read ~/.claude/skills, so
  # reaching them needs the plain-Agent-Skills-format mechanism below (the
  # same one the manifest-less FWC pack uses), pointed at the SAME checkout's
  # `skills/` directory. Owner asked 2026-09-27 that everything the flake
  # installs stay active in every agent by default; this had been Claude-only
  # with nothing recording that as a decision. Only the skills cross over --
  # the pack's slash commands, persona agents and SessionStart hook have no
  # Codex/agy analogue and stay Claude-only.
  agentSkillsSkillsDir = "${inputs.agentSkills}/skills";

  fwcSkillsDir = "${inputs.fwcSwiftuiSkills}/skills";
  fwcSkillNames = lib.attrNames (lib.filterAttrs (_n: t: t == "directory") (builtins.readDir fwcSkillsDir));
  fwcClashes = lib.intersectLists fwcSkillNames packNames;
  fwcSkillFiles =
    assert lib.assertMsg (fwcClashes == [ ]) "claude-dev: fwc-swiftui-skills skill ${toString fwcClashes} collides with an existing skill/pack name";
    lib.listToAttrs (map (n: lib.nameValuePair ".claude/skills/${n}" { source = "${fwcSkillsDir}/${n}"; }) fwcSkillNames);

  # A small on-demand selection adds review and web UI guidance
  # without loading upstream startup hooks or rewriting settings (reviewed
  # 2026-09-21).
  curatedSkills = {
    chisle-review = "${inputs.chisleSkills}/skills/chisle-review";
    fixing-accessibility = "${inputs.uiSkills}/skills/fixing-accessibility";
    fixing-motion-performance = "${inputs.uiSkills}/skills/fixing-motion-performance";
  };
  curatedSkillsDir = pkgs.linkFarm "fleet-curated-skills" (lib.mapAttrsToList
    (name: path: { inherit name path; }) curatedSkills);
  curatedSkillFiles = lib.mapAttrs' (name: source:
    lib.nameValuePair ".claude/skills/${name}" { inherit source; }) curatedSkills;

  # MARKETPLACE plugins (2026-09-21), a second and genuinely different kind
  # from the skills-dir `packs` above -- see scripts/claude-plugins-ensure.sh
  # for the full reasoning. A skills-dir plugin is a folder under ~/.claude/skills with its
  # own .claude-plugin/plugin.json, auto-loaded with no marketplace, no
  # `claude plugin install` and no mutable cache -- which is exactly why
  # `packName` above throws when that manifest is missing. Some plugins have
  # NO manifest of their own at all: an LSP-server plugin like clangd-lsp is
  # defined entirely as an entry (with an `lspServers` block) inside its
  # MARKETPLACE's own .claude-plugin/marketplace.json, so it cannot be pinned
  # as a `packs` entry -- confirmed by trying (throws on the missing
  # manifest) and by `claude plugin list`, which prints it under a heading
  # ("Installed plugins:") separate from "Skills-directory plugins (.claude/
  # skills/*):". Installing one means driving Claude Code's OWN `claude
  # plugin` CLI (scripts/claude-plugins-ensure.sh, called from
  # home.activation below) rather than writing
  # ~/.claude/plugins/{known_marketplaces,installed_plugins}.json or the
  # marketplace's live git clone directly -- those are Claude Code's own
  # state, rewritten by its CLI (schema version, gitCommitSha, its own
  # 120s-bounded clone), and editing them from Nix would be the same
  # two-writers hazard this repo refuses everywhere else it could arise
  # (secrets.env.age, the ~/.claude.json "one writer" merge, the hive's
  # cross-account merge refusal).
  #
  # The repo behind every marketplace slug a declared plugin names.
  marketplaces = {
    "claude-plugins-official" = "anthropics/claude-plugins-official";
  };
  # Plugin ids exactly as `claude plugin list` prints them (name@marketplace).
  # ONE declaration reaches both identities: `plugins` is a `sharedDirs` entry
  # in claude.nix, so ~/.claude-personal/plugins is a directory symlink onto
  # this same ~/.claude/plugins tree -- there is no per-identity install to
  # decide between, the same reason `packs` above is declared once.
  #
  # USER SCOPE ONLY: scripts/claude-plugins-ensure.sh always passes
  # `--scope user`. This Mac's plugin also carries a PROJECT-scope entry
  # (installed by hand into ~), which the flake deliberately does not touch --
  # project scope is that repo's own .claude/settings.json's business.
  marketplacePlugins = [
    "clangd-lsp@claude-plugins-official"
    "pyright-lsp@claude-plugins-official"
    "ruby-lsp@claude-plugins-official"
    "swift-lsp@claude-plugins-official"
    "typescript-lsp@claude-plugins-official"
  ];
  # Plugins the flake no longer wants. claude-plugins-ensure.sh never uninstalls
  # a plugin that merely left the list above, so removal is declared here:
  # each installed one is uninstalled at user scope and its marketplace removed
  # once nothing else uses it. warp@claude-code-warp (hand-installed 2026-08-24
  # for a terminal since replaced; the flake declared it until 2026-11-30).
  # Delete an id once every Mac has switched past this change.
  absentMarketplacePlugins = [
    "warp@claude-code-warp"
  ];
in {
  # sc.features.claudeCode (hosts/common/sc.nix).
  config = lib.mkIf osConfig.sc.features.claudeCode {
  home = {
    # The skill packs are sc.features.skillPacks; the rest is claudeCode's.
    file = lib.optionalAttrs osConfig.sc.features.skillPacks (packFiles // fwcSkillFiles // curatedSkillFiles) // {
      ".local/bin/claude-task" = { source = "${scriptsDir}/claude-task.sh"; executable = true; };
      ".local/bin/claude-team" = { source = "${scriptsDir}/claude-team.sh"; executable = true; };
      ".local/bin/claude-precompact" = { source = "${scriptsDir}/claude-precompact.sh"; executable = true; };
      ".claude/compaction.md".source = ../../../claude-compaction.md;
    };

    activation = {
      # After `claudeHive` (hosts/common/home/claude.nix), which is what MAKES
      # ~/.claude/agents and ~/.claude/rules the hive links this writes into
      # (2026-09-12). Before that ordering this entry ran ahead of linkGeneration
      # and of any hive run, so on the switch that first mounted the Drive it still
      # printed "hive unmounted?" and copied nothing, and the agents and rules
      # arrived only after the next login re-ran the launchd agent.
      # Only with the hive: these are the maintainer's agents and working rules, and
      # without it ~/.claude/agents and rules are the user's own folders, where a
      # file of the same name would be overwritten (review, 2026-12-26).
      claudeDevAssets = lib.hm.dag.entryAfter [ "writeBoundary" "claudeHive" ] (lib.optionalString osConfig.sc.features.claudeHive ''
        for pair in "${../../../agents}:${userHome}/.claude/agents" "${../../../claude-rules}:${userHome}/.claude/rules" "${agentRules}/claude:${userHome}/.claude/rules"; do
          src="''${pair%%:*}"; dst="''${pair#*:}"
          if [ -d "$dst" ]; then
            for f in "$src"/*.md; do
              # -C: compare and skip an identical file, so a switch that changes
              # nothing leaves mtimes alone and Drive does not re-upload the hive.
              #
              # Never fatal (2026-09-12): the destination is a Drive FileProvider
              # mount, so a copy can fail for reasons that have nothing to do with
              # this configuration -- a stalled mount, a file the daemon is
              # materialising -- and with `set -e` in home-manager's activate script
              # that one failure aborted the whole USER activation, taking every
              # entry after it (the hive, claude-tcc, the settings merges, the Finder
              # defaults, tools-update) with it. A warning and the next file instead.
              $DRY_RUN_CMD install -C -m 0644 "$f" "$dst/$(basename "$f")" \
                || echo "claude-dev: WARNING: could not copy $(basename "$f") into $dst (cloud mount busy?) — left as it was" >&2
            done
          else
            echo "claude-dev: $dst is not a directory (hive unmounted?) — agents/rules not copied" >&2
          fi
        done
      '' + ''
        # ECC's rule packs (eccRulePacks). ~/.claude/rules/ecc is wholly the
        # flake's, so --delete drops a file upstream removes or a pack taken off
        # the list; -c leaves an unchanged file alone, the reason for install -C
        # above. Never fatal, same as the copies above.
        rules="${userHome}/.claude/rules"
        if [ -d "$rules" ]; then
          { $DRY_RUN_CMD mkdir -p "$rules/ecc" \
              && $DRY_RUN_CMD ${pkgs.rsync}/bin/rsync -rcL --delete --chmod=D755,F644 ${eccRules}/ "$rules/ecc/"; } \
            || echo "claude-dev: WARNING: could not sync ECC rules into $rules/ecc (cloud mount busy?) — left as they were" >&2
        fi
      '');

      # After `claudeSharedDirs` (claude.nix), which is what makes
      # ~/.claude/plugins a real directory on a fresh Mac (it is one of the two
      # sharedDirs entries nothing else creates -- see that entry's comment).
      # PATH is extended the same way claudeTccIdentity's entry is: home-manager's
      # activation PATH is store-only (no ~/.local/bin, no /usr/bin), and
      # sc_claude_bin (scripts/lib/claude-bin.sh, sourced inside the script) needs
      # both `claude` and `codesign` reachable, with `~/.local/bin/claude-tcc` and
      # its own checked-out sibling script as its two PATH-free fallbacks (PR #64).
      # Never fails the switch: the script itself always exits 0 and prints one
      # line per plugin it could not install, and this entry adds nothing on top.
      claudeMarketplacePlugins = lib.mkIf osConfig.sc.features.skillPacks (lib.hm.dag.entryAfter [ "writeBoundary" "claudeSharedDirs" ] ''
        $DRY_RUN_CMD env PATH="$PATH:${userHome}/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
          bash ${scriptsDir}/claude-plugins-ensure.sh \
            ${lib.escapeShellArg (builtins.toJSON marketplaces)} \
            ${lib.concatMapStringsSep " " lib.escapeShellArg marketplacePlugins} \
            --absent ${lib.concatMapStringsSep " " lib.escapeShellArg absentMarketplacePlugins}
      '');

      # Codex and agy do not read ~/.claude/skills, so a plain-Agent-Skills
      # pack above reaches them only if something LINKS it there too -- see
      # scripts/agent-skills-crosscli.sh for the two mechanisms (a fixed
      # directory for codex, a JSON manifest entry for agy), why each is what
      # it is, and (2026-09-27) the extra $CODEX_HOME/references symlink a
      # pack whose skills share files outside their own folder needs. Gated
      # inside the script itself on SC_CODEX_CLI / SC_ANTIGRAVITY_CLI from
      # paths.env, the same flags generate-mcp-config.sh and pending-setup.sh
      # read, so this entry is a no-op on a host that declares neither.
      # Discovery directories are created on eligible fresh hosts, so no
      # second switch is needed after first launch. agent-skills reaches
      # Claude Code as the whole `packs` plugin above (commands, personas and
      # its SessionStart hook included) and reaches codex/agy through this
      # same call as every other pack here -- SKILLS ONLY, the one shape both
      # mechanisms can carry. One guarded step (lib/activation-steps.sh): the
      # script exits non-zero without jq or on a bad pack id, which bare under
      # home-manager's `set -e` ended the whole switch. Every pack is tried and
      # the step fails if any did, so a later success cannot clear an earlier
      # failure's record.
      fwcSkillsCrossCli = lib.mkIf osConfig.sc.features.skillPacks (lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        . ${scriptsDir}/lib/activation-steps.sh
        _crosscli() {
          local rc=0
          $DRY_RUN_CMD bash ${scriptsDir}/agent-skills-crosscli.sh ${lib.escapeShellArg agentSkillsSkillsDir} agent-skills || rc=$?
          $DRY_RUN_CMD bash ${scriptsDir}/agent-skills-crosscli.sh ${lib.escapeShellArg fwcSkillsDir} fwc-swiftui || rc=$?
          $DRY_RUN_CMD bash ${scriptsDir}/agent-skills-crosscli.sh ${curatedSkillsDir} fleet-curated || rc=$?
          $DRY_RUN_CMD bash ${scriptsDir}/agent-skills-crosscli.sh ${lib.escapeShellArg "${eccPlugin}/skills"} ecc || rc=$?
          # The flake's own skills are gone (2026-11-30); drop the one pack it
          # used to register by hand for codex and agy. No-op once retired.
          $DRY_RUN_CMD bash ${scriptsDir}/agent-skills-crosscli.sh --retire apple-data-recovery || rc=$?
          return "$rc"
        }
        ${actRun "skills-crosscli"} _crosscli
        unset -f _crosscli
      '');
    };
  };
};
}
