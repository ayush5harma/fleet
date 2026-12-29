# The declared host role and the feature toggles a role's module may turn on
# (2026-09-07). Until now the two Macs differed through
# `hostname == "<name>"` branches inside COMMON modules, which read as
# "one host is special" rather than "this host has this role", could not be
# evaluated (`nix eval .#darwinConfigurations.<host>.config.sc`) or
# overridden per host, and were asymmetric: the personal-only pipelines
# (the rooted photo AVD, the iCloud -> Drive mirror) were gated, while the
# work-only ones ran on both Macs. A string flip
# in one of those branches had already made a feature vanish silently once
# (the mcp-auth-warm comment records it).
#
# Home-manager modules read these through `osConfig` (home-manager passes the
# nix-darwin configuration into every home module); scripts outside Nix read
# `SC_ROLE` from /etc/system-config/paths.env.
#
# The role is a label of the user's own (2026-12-03; it was one of two names
# built in here). What a label turns on is its module, hosts/roles/<role>.nix,
# which sets these options as defaults; no option here takes its default from
# a label, and a toggle nobody turns on is off. A host may still set any of
# them explicitly in its own folder. The git-owner sides further down are
# keyed by label too: repos.json's `sides` says which scopes make up which.
# `reposFile`, when the caller passes it, is the repository manifest this
# evaluation reads (2026-12-13): flake.nix passes the caller's own (mkFleet's
# `reposFile`), so a flake built on this one is not tied to the file beside
# the fleet's tree. Read off the argument set rather than declared with a
# default, because a module argument's default is not used by the module
# system; catalogue.nix, which evaluates this module alone, gets the default.
{ lib, config, ... }@args: let
  reposFile = args.reposFile or ../../repos.json;
  # The owner's label prefix, for an identity's default bundle id. Read off the
  # argument set like reposFile: catalogue.nix evaluates this module alone,
  # with no owner, and reads no identity there.
  labelPrefix = (args.owner or { }).labelPrefix or null;
  cfg = config.sc;
  toggle = default: description: lib.mkOption {
    type = lib.types.bool;
    inherit default description;
  };
  # A path under the home folder and nowhere else: relative, no empty, "."
  # or ".." component, and only letters, digits, ".", "_", "-", space and
  # "/". The rendered credential table splits on "|" and newline, and
  # scripts/lib/git-wip.sh pastes the path into an extglob and an ERE, where
  # one unbalanced "(" or "[" emptied the whole deny list.
  homePath = lib.types.addCheck (lib.types.strMatching "[A-Za-z0-9._ /-]+")
    (p: !(lib.any (c: c == "" || c == "." || c == "..") (lib.splitString "/" p)));
  # The secret a credential's name becomes (scripts/lib/credential-files.sh
  # cred_secret_name), without its CRED_ and _B64 ends.
  credSecret = n: lib.toUpper (lib.replaceStrings [ "." "-" ] [ "_" "_" ] n);

  # The GitHub owners on each side, derived from repos.json rather than kept
  # as a second list (see eraseReady.gitOwners). An owner's side is the side
  # whose scopes (repos.json `sides`) declare its repositories.
  # Which Macs CLONE a scope is a separate setting (repos.json's
  # cloneEveryScope: every Mac clones every side's scopes since 2026-10-25,
  # and clone-repos reads the same `sides` to know which those are); the
  # side decides only which Drive a repository's unpushed work may go to.
  # A scope no side names is not read: a host's own repository says nothing
  # about its owner's side.
  repoManifest = lib.importJSON reposFile;
  repoScopes = repoManifest.repos;
  # Which scopes make up which side: repos.json's own `sides`, a side's label
  # to the scopes whose repositories are that side's. Nothing is derived from
  # a scope's name: a scope may be one host's, and the shared scope belongs
  # to whichever side the owner says. No `sides`, no side: every repository
  # is then "owner unknown" and named, never guessed into a Drive.
  repoSides = repoManifest.sides or { };
  # The remote URL forms, from the ONE table scripts/lib/git-wip.sh reads for
  # the live remotes too (scripts/lib/git-remote-forms.tsv; PR #222 review
  # round 2, L2: this parser took neither git:// nor https://user@, which the
  # shell one did, so such an entry would have dropped its owner silently).
  # The URL is lowercased first: builtins.match has no case-insensitive mode.
  remoteForms = lib.listToAttrs (map
    (l: let m = builtins.match "([a-z]+)\t(.*)" l; in lib.nameValuePair (builtins.elemAt m 0) (builtins.elemAt m 1))
    (lib.filter (l: builtins.match "[a-z]+\t.*" l != null)
      (lib.splitString "\n" (builtins.readFile ../../scripts/lib/git-remote-forms.tsv))));
  githubHosts = lib.splitString " " remoteForms.hosts;
  githubOwner = url: let
    u = lib.toLower url;
    viaUrl = builtins.match remoteForms.url u;
    viaScp = if lib.hasInfix "://" u then null else builtins.match remoteForms.scp u;
    hostPath =
      if viaUrl != null then { host = builtins.elemAt viaUrl 2; path = builtins.elemAt viaUrl 4; }
      else if viaScp != null then { host = builtins.elemAt viaScp 1; path = builtins.elemAt viaScp 2; }
      else null;
    owner = if hostPath == null || !(lib.elem hostPath.host githubHosts) then null
      else builtins.match remoteForms.owner hostPath.path;
  in if owner == null then null else builtins.head owner;
  allRepoUrls = lib.concatMap lib.attrValues (lib.attrValues repoScopes);
  ownersIn = scopes: lib.unique (lib.filter (o: o != null)
    (lib.concatMap (scope: map githubOwner (lib.attrValues (repoScopes.${scope} or { }))) scopes));
  sideOwnersRaw = lib.mapAttrs (_: ownersIn) repoSides;
  # An owner declared on more than one side is on none: the snapshot never
  # guesses.
  onSeveralSides = table: lib.unique (lib.filter
    (o: lib.count (side: lib.elem o table.${side}) (lib.attrNames table) > 1)
    (lib.concatLists (lib.attrValues table)));
  ambiguousOwners = onSeveralSides sideOwnersRaw;
  # Words that already mean an answer where a side is read
  # (scripts/lib/git-wip.sh _gw_is_side; flake.nix refuses them as a role).
  sideWords = [ "common" "none" "unknown" "failed" "other" "both" "unreadable" ];
  isSideLabel = s: builtins.match "[a-z][a-z0-9-]*" s != null && !(lib.elem s sideWords);
  # A gitSides key is a path relative to ~/Github, rendered into paths.env as
  # "side:path" joined by "|" inside single quotes.
  gitSidesKey = k: k != "" && builtins.match "[^|'\t\n]+" k != null
    && !(lib.hasPrefix "/" k) && !(lib.elem ".." (lib.splitString "/" k));
  # ... spelled one way (review round 2, L6): "./x", "x/" and "x" are the
  # same path, and the scripts compare it as a string, so a key with a
  # leading "./" or a trailing "/" used to match nothing, silently.
  normSidesKey = k: let m = builtins.match "(\\./)*(.*[^/])/*" k; in
    if m == null then "." else builtins.elemAt m 1;
in {
  # Two more sc options are declared beside the code that uses them:
  # sc.safariWebApps, in ./defaults.nix, and sc.mcp, in ./mcp-registry.nix.
  options.sc = {
    role = lib.mkOption {
      # The registry refuses the same words (flake.nix); the type holds for a
      # host folder that sets the role itself. A role equal to one of the
      # snapshot's answers would make every owner-unknown repository its own.
      type = lib.types.addCheck (lib.types.strMatching "[a-z][a-z0-9-]*") (r: !(lib.elem r sideWords));
      description = ''
        What this Mac is for: a label of your own (lowercase letters, digits
        and hyphens). It is set from hosts/registry.nix. A host imports
        hosts/roles/<role>.nix when that file exists, and the label gates
        what names it elsewhere (an MCP server's `role`, a repos.json scope).
      '';
    };
    acceptShippedRole = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Set to true only after reading the role module this flake ships under
        the label your host carries (hosts/roles/personal.nix or work.nix).
        Those two files describe the maintainer's own Macs, not a sensible
        starting point: each turns on dozens of toggles as defaults, among
        them passwordless sudo for an hour after one dialog, auto-approval of
        agent actions, Remote Login, root installs of apps, and a push of
        this Mac's builds to the maintainer's binary cache. While this is
        false a host with such a label does not build, and the error says so.
        It changes nothing else. The ways to settle it are to read the file
        and set this, or to copy the file under a label of your own (and
        delete its `assertions`), which is the better start. A label with no
        role module here is only a label and never warns.
      '';
    };
    agenticScreens = {
      repo = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9._-]+");
        default = null;
        example = "your-name/agentic-screens";
        description = ''
          The GitHub repository Agentic Screens is built from, as owner/name.
          Unset, the owner is taken from the owner file's repoUrl; settings
          kept as plain files in a cloud folder have no repoUrl, and such a
          Mac then never builds or updates the app (measured 2026-12-28: the
          update had been skipped on every run since the settings left git).
        '';
      };
    };
    iosSetup = {
      dir = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          Folder holding the owner's ios-setup manifest (manifest.json, the
          layout files). Unset, it is "iOS Setup" in the machine-owned area of
          iCloud Drive. It names what a person has on their phone, so it is
          never a path inside this repository.
        '';
      };
      backupDir = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          Folder `ios-setup backup` packs encrypted device backups into.
          Unset, it is this host's Drive's Backups area, and nothing at all on
          a host whose Drive is the work account's.
        '';
      };
    };
    features = {
      icloudFiling = toggle false ''
        iCloud Drive is part of this Mac's filing: its Documents tree is a
        filing root every switch reconciles beside this Mac's own Drive, and
        its Downloads folder (where an iPhone's Safari saves) is swept like
        ~/Downloads. For a Mac signed in to the owner's own iCloud. Rendered
        as `SC_ICLOUD_FILING`, which the filing scripts' declared roots and
        the Downloads sweep read. It was the personal role until 2026-12-03.
      '';
      safariIosExport = toggle false ''
        This Mac hands the Claude for Safari iOS build over: paths.env carries
        `SC_SAFARI_EXTENSIONS_DIR`, the iCloud folder the export is written
        to, and the export script and its `tools-update` step run where that
        variable is set.
      '';
      devenvCache = toggle false ''
        The devenv binary cache as a substituter of the Nix daemon.
        Nothing in this repository uses devenv; a Mac whose own repositories
        do (hosts/common/cache.nix says which and why) turns it on.
        Off, every path no cache has costs one narinfo round fewer.
      '';
      nixTrustedUser = toggle false ''
        The primary user is a trusted user of the Nix daemon, so a flake's own
        `nixConfig` caches and per-command `--option` settings are honoured
        for them (devenv and some repositories' dev shells ask for it). Nix
        documents this as equivalent to root access: any program running as
        that user can have the daemon run a command as root, with no password
        and no prompt. Off, the daemon takes its settings from this flake
        alone, and nothing in this flake needs more.
      '';
      icloudMirror = toggle false
        "The one-way iCloud -> Drive document mirror: its command and its daily agent. Only for a Mac whose Drive is the owner's own: it must never write into a corporate Drive. It needs a `workAccount` in the owner file (the work account it must never write into is what its refusals compare with; with none declared the build fails). Rendered as `SC_ICLOUD_MIRROR`, the first of the script's refusals (scripts/icloud-drive-mirror.sh); the others hold whatever this says: a Mac that declares `mdmEnrollment` (the two together also fail the build), the declared work account, and the account of the mount the destination is in.";
      mdmEnrollment = toggle false ''
        This Mac is meant to be enrolled in device management: paths.env
        carries `SC_MDM_PROFILE`, the enrolment profile's place in iCloud, and
        `pending` names the file while the Mac is not enrolled. Off, a Mac
        that merely sees the file through a shared iCloud is not asked by
        `pending`, and the bootstrap offers the profile's step only where
        this is on (`host_has mdm`). It also marks the Mac as one an employer
        manages: the iCloud mirror refuses it, and `icloudMirror` beside it
        fails the build.
      '';
      messagesBackup = toggle false ''
        The Messages backup (scripts/messages-backup.sh): a dated copy of
        chat.db and the non-media attachments into this host's own Drive on
        every switch, plus an incremental imessage-exporter transcript beside
        it.

        Turned on by the personal role's module for two reasons, and both would
        have to be answered before a Mac an employer manages turns it on. The destination is the
        personal Drive's `[01] Personal/[05] Media & Chats` area, which the
        corporate Drive does not have and which `filing-system` is forbidden to
        create there. And a Mac's Messages database holds whatever the human
        said on it, so copying one into a corporate Drive is a decision about
        that material, not about this flake's plumbing.

        Rendered to paths.env as SC_MESSAGES_BACKUP, the same shape as
        SC_REMOTE_SHELL, so the script and `pending` gate on exactly what this
        declares rather than each deciding for itself.
      '';
      codexCli = toggle false ''
        OpenAI's Codex CLI (`codex`): the tools-update install of its
        upstream release, the declared ~/.codex/config.toml floor, its MCP
        block, the `codex-session` tmux route, and the Codex panel of the
        Claude for Safari bridge (`BRIDGE_CODEX_PANEL`), through which pages
        open in the signed-in browser reach Codex.

        Turned on by the personal role's module, and the reason is the history
        this reverses.
        Codex was dropped fleet-wide on 2026-08-22 -- not because the tool
        was judged bad, but because it had been installed from npm and then
        left with no update step, so a credential-holding network CLI sat
        frozen at its last build on systemPath with nothing updating or
        removing it. It came back from nixpkgs on 2026-09-20 and moved to its
        own upstream release on 2026-09-21, because nixpkgs is structurally a
        packaging cycle behind (measured: upstream 0.155.1 on 2026-09-18,
        nixpkgs-unstable still 0.154.0 two days later) and the owner's
        standing instruction is that these tools are always latest. The
        August objection stays answered either way, and by the part that
        actually mattered: scripts/tools-update.sh IS the update step, with
        one source, a vendor checksum and a version that can only move at a
        switch.

        A Mac an employer manages stays off until two things are answered that
        are about that Mac rather than about this flake. Codex signs in against ONE account per
        $CODEX_HOME and has no second-identity mechanism of its own, so it
        cannot do what `claude` / `claude-extended` do here; and a personal
        ChatGPT plan pointed at a company repository puts that source under
        consumer data-handling terms rather than any org agreement. Turning it
        on for such a host is one line in its default.nix once both have an
        answer.
      '';
      antigravityCli = toggle false ''
        Google's Antigravity CLI (`agy`): the tools-update install and its
        MCP config. NOT its ~/.gemini/antigravity-cli/settings.json floor,
        which is deliberately still unrendered -- that file is also where the
        tool writes its own interactive settings, so it needs a merge rather
        than a wholesale write, and until then agy's telemetry
        (`enableTelemetry`) is ON at the vendor default.

        Turned on by the personal role's module for the same identity reason as codexCli -- one
        Google account per install, and this fleet already declares which
        account owns which Mac -- and because `agy` is NOT in nixpkgs (2026-09-20:
        `antigravity` there is the IDE, meta.mainProgram = "antigravity-ide"),
        so it arrives through tools-update.sh like gcloud and the AWS CLI.
        Be exact about what that buys, because the phrase "this flake decides
        the version" would be a lie (PR #65 review): the manifest supplies
        both the version and the sha512, so nothing here is PINNED and the
        checksum is integrity against a corrupt transfer rather than against
        the vendor moving the build. What it does buy is that the version can
        only move at a SWITCH, which is the opposite of the tool's own
        background updater and is why AGY_CLI_DISABLE_AUTO_UPDATE is set.

        This is NOT the Antigravity that was retired fleet-wide on 2026-08-30:
        that was the IDE plus a pair of ~/.gemini MCP configs that had inlined
        GH_TOKEN and a Prometheus password into a world-readable file. The IDE
        is still not installed, and the MCP config this writes is 0600 --
        which is the one thing the tool's own `agy mcp add` does not do
        (measured 2026-09-20: it writes 0644).
      '';
      sudoTouchId = toggle false ''
        This flake manages sudo's PAM stack (hosts/common/sudo.nix): it writes
        /etc/pam.d/sudo_local with Touch ID (`pam_tid`) and `pam_reattach`
        (which puts a tmux or zellij pane's sudo back into the login session,
        so Touch ID can reach it), and a check at every switch refuses to link
        the file when one of its modules does not load. Off, nothing here
        touches sudo: no sudo_local, no PAM module built or named, and sudo
        keeps whatever the Mac had (the password, or your own sudo_local).

        It is off unless a role or host turns it on because a module that
        will not load fails every sudo on the Mac ("unable to initialize
        PAM"), which is why the switch tests them first. If a macOS update
        ever breaks one, setting this false is the way through.
        `watchIdSudo` is the Apple Watch line of the same file and needs
        this.
      '';
      phoneApproval = toggle false ''
        A sudo that is waiting can be approved from the owner's phone, with
        Face ID (docs/phone-approval.md): a PAM module built from this
        repository joins sudo's stack, ahead of the Watch and Touch ID lines,
        and accepts a signature over that one request from a key enrolled at
        the Mac (`sudo fleet-approver add`, from the system profile). No password is stored or
        typed. It asks nothing unless a phone is listening, and then the
        answer can also be Deny, or nothing, and the other methods follow. So
        that one approval is one command, sudo then remembers no authentication,
        and Watch, Touch ID and the password are asked every time too
        (`sc.phoneApproval.sudoRemembers` gives sudo its five minutes back). It
        needs `sudoTouchId`, which owns the file, and `remoteShell`, which
        brings `remote-access`. Off unless a host turns it on; no shipped role
        does.
      '';
      watchIdSudo = toggle false ''
        Apple Watch as a sudo authenticator before Touch ID and the password,
        after the phone where `phoneApproval` is on (hosts/common/sudo.nix; it needs `sudoTouchId`, which owns the
        file). Docked with the lid shut, the lid's sensor is out of reach and
        the Watch is the biometric left. Off unless a role or host turns it on
        (both shipped roles do); off, sudo keeps Touch ID and the password.
        Off alone is not the way past a Watch module that fails to build:
        its load check also serves `sudoTouchId`'s own, so set both false.

        It was off on both of the author's Macs from 2026-09-20 to
        2026-10-21. On macOS 27.2 beta 26B5086k, LocalAuthentication's Watch
        policy failed for every client that is not Apple's own: the prompt
        reached the Watch, then coreauthd ended it with Code=-1 "AppleWatch
        authentication failed" about two seconds later, before a double-click
        could land. Nine attempts, from sudo and from the user's own session,
        ad-hoc and Development-signed, lid open and shut; the Passwords app's
        own approvals worked throughout. The cost is a dead prompt on the
        wrist and then the password, never a hang and never a lockout.
        Whether a given macOS build still does this is a per-host question:
        a Mac that fails it sets this false in its own default.nix.

        On a company-managed Mac this puts a non-Apple PAM module into the auth stack
        of a company-managed machine: helpers/pam_watchid_local.m, under 300
        lines in this repo, built from source by stdenv's clang. Its only
        PAM_SUCCESS is LocalAuthentication's own approval; every other path is
        PAM_IGNORE or a refusal, and Apple's password line behind it is
        unchanged.
      '';
      tailscale = toggle false ''
        The personal Tailscale mesh (hosts/common/tailscale.nix): nixpkgs'
        tailscaled as a root daemon, so the iPhone reaches this Mac on a
        fixed 100.x address from anywhere, and a relay at home that unlocks
        FileVault after a cold boot sits on the same tailnet.

        Turned on by the personal role's module only: a company-managed Mac's mesh is the corporate NetBird, and a
        personal tailnet on a managed machine is a policy question this flake
        does not answer.
      '';
      appInstallers = toggle false ''
        The vendor apps of app-sources.json (the root's `common/` entries,
        this host's own file and app-sources.custom.json): every switch
        fetches what is not current, offers the Xcode Apple sign-in, installs
        through installer(8), the App Store (`mas`) and the vendors' own
        installers, and reconciles /Applications against the manifest; the
        weekly `installer-refresh` agent pre-fetches the same set.

        Off unless a role or host turns it on (both shipped roles do). A Mac
        that should not take this
        fleet's app list, or that has nobody to sign in to the App Store and
        Apple's developer site (a CI runner: `mas get` waited out its 15
        minutes there and the step failed every switch), turns it off; the
        switch then installs no app and leaves /Applications alone.
      '';
      remoteShell = toggle false ''
        The phone's terminal route into this Mac: Apple's sshd asserted on and
        hardened to keys only, plus the application-firewall allowance
        mosh-server needs (hosts/common/remote-shell.nix). Off unless a role or
        host turns it on, since it opens the Mac to the network; both shipped
        roles do, because either Mac may be the one left running the session someone wants to
        pick up from an iPhone; the Claude Code half of that story --
        `claude remote-control` -- needs nothing declared and is not gated by
        this.

        CAVEAT, and it is the reason this is a toggle rather than a constant: a
        company MDM may turn Remote Login back OFF between switches, or forbid
        it outright. The activation step is idempotent and re-asserts on every
        switch, so a policy that flips it back produces a tug-of-war rather
        than an error; set this false on a host whose MDM owns that setting and
        reach it another way.
      '';

      # ── The rest of what a switch sets up, one toggle each (issue #301,
      # round 3). Until then these were unconditional on every Mac, so a
      # stranger could only take all of them or edit the modules. Each one
      # gates exactly what its description names, and each was on for both
      # of the owner's Macs. Every toggle defaults to false except nixGc and
      # modernCli, so a Mac with no role module of its own (a stranger's)
      # gets a safe, minimal base: nothing that moves or deletes the user's
      # data, no remote access, no auto-approval, no sudo hook. Both shipped
      # roles (hosts/roles/*.nix) turn on what the owner's Macs have. The
      # flake output `fleetCatalogue` (hosts/common/catalogue.nix) carries
      # these descriptions to the chooser, so each one is written for
      # someone deciding whether to take it.
      claudeCode = toggle false ''
        Claude Code, set up: its settings floor (~/.claude/settings.json
        merged from claude-settings.base.json, hooks, status line, MCP
        permissions), the personal second identity (~/.claude-personal), the
        shared agents and rules (with claudeHive), the session helpers in ~/.local/bin
        (claude-launch, claude-session, title and guard hooks) and the
        conversation archive hook. The program itself is installed by
        toolsUpdate; with that off, install Claude Code yourself (`pending`
        says so while it is missing). Off, nothing of Claude Code is
        installed or configured.
      '';
      claudeHive = toggle false ''
        The agent memory hive: Claude's rules, agents, commands, plans and
        project memory linked into a folder of this Mac's Google Drive, so
        every Mac (and every session) shares them. A daily agent and every
        switch re-link it. Needs Google Drive signed in.
      '';
      skillPacks = toggle false ''
        Curated skill packs for the agent CLIs (agent-skills, ECC, SwiftUI
        and the fleet's own picks) under ~/.claude/skills, shared with Codex
        and agy where those are on, plus the marketplace plugins (language
        servers) Claude Code installs.
      '';
      fleet = toggle false ''
        The fleet router: the `fleet` command that picks which agent CLI,
        login and model a piece of work goes to, its quota policy, the
        shared ledger and memory, and its four small background agents.
        Sets `sc.fleet.enable`.
      '';
      devToolchains = toggle false ''
        Language toolchains and developer tools from nixpkgs: Node, Go, Lua,
        Ruby, Rust, JDK 17 (and JAVA_HOME), Maven, the .NET 9 SDK (and
        DOTNET_ROOT), language servers for Nix, Python, Ruby and TypeScript,
        lazygit, fastlane and the iOS/Android device tools (libimobiledevice,
        ifuse, scrcpy). With `toolsUpdate` on as well, pymobiledevice3 is
        installed from PyPI as a uv tool, at its newest release.
      '';
      iosSetup = toggle false ''
        `ios-setup`: brings an iPhone or iPad back to a declared state from
        this Mac in one command (custom apps signed and installed, Home
        Screen layout, profiles, per-app notification settings, the Mac's
        Mail accounts, an encrypted backup). Installs ideviceinstaller,
        go-ios and ipatool beside libimobiledevice; with `toolsUpdate` on,
        pymobiledevice3 as well. Nothing touches a device until the command
        is run. docs/ios-setup.md.
      '';
      modernCli = toggle true ''
        Modern replacements for the classic command-line tools: ripgrep, fd,
        eza, bat, delta, fzf, zoxide and btop.
      '';
      cloudClis = toggle false ''
        Cloud and cluster command-line tools: kubectl, k9s and kubectx from
        nixpkgs (terraform is the separate `terraform` toggle), the Google Cloud CLI, the AWS CLI (with an
        ~/.aws/config whose credentials come from secrets) and HashiCorp's
        vault, which tools-update keeps at the vendors' latest releases.
      '';
      androidSdk = toggle false ''
        The Android SDK and NDK from nixpkgs (platform tools, build tools,
        ANDROID_HOME): several gigabytes, rebuilt on nixpkgs updates. The
        emulator is a further opt-in (`mobile.android.withEmulator`).
      '';
      macosDefaults = toggle false ''
        macOS preferences as code: Dock, Finder, keyboard, trackpad,
        screenshots, dark mode, a black wallpaper, the "More Space" display
        scaling, Stage Manager on, Reduce Motion on, macOS updates installed
        by themselves, no guest login, Power Nap off, no Time Machine prompt
        for new disks, TextEdit plain text, animation settings, and the
        Safari web apps a host declares (`sc.safariWebApps`).

        Each is a default: a host sets the same option, for example
        `system.defaults.WindowManager.GloballyEnabled = false;`, and wins.
      '';
      safariSettings = toggle false ''
        Safari's own settings (tabs, Develop menu, the honest user agent with
        a per-site Chrome spoof kept current by a weekly agent, remote
        automation for safaridriver). The terminal that runs the switch
        must be allowed into Safari's container (`grant-fda` says how).
      '';
      networkTuning = toggle false ''
        Larger TCP socket buffers (a boot-time sysctl daemon), for faster
        large downloads on a fast link. Declared DNS servers
        (`sc.network.dnsServers`) are separate and stay as declared.
      '';
      nixGc = toggle true ''
        Nix store housekeeping as root: a daily sweep that retires old
        generations and collects garbage, and a five-minute low-disk check
        that frees space before the disk fills. On by default, so the
        `minimal` preset includes it: these are root daemons that delete store
        generations (older rollbacks are gone once they run).
      '';
      menubarApps = toggle false ''
        Two small menu bar apps built from their public sources: Usage Meter
        (Claude, Codex and agy usage at a glance) and Stay Awake (one click
        keeps the Mac awake with the lid shut, and its menu's "Stay awake +
        lock" does that behind the lock screen, locking again when the lid is
        moved or the last monitor goes while the lid is closed). Includes the sudoers rule
        Stay Awake needs for `pmset disablesleep`.
      '';
      safariBridge = toggle false ''
        Claude for Safari (needs Xcode): the browser extension's local
        bridge (a resident agent), its Xcode build by tools-update, and the
        commands agents use to read and drive Safari tabs (claude-tab,
        safari-open, agent-screen).
      '';
      terminalProfile = toggle false ''
        A dark Terminal.app profile ("Warp Dark") set as the default, with
        the JetBrains Mono Nerd Font it renders in.
      '';
      terminalTmux = toggle false ''
        A new Terminal.app window opens into tmux: the first one makes the
        session `main` (the one `tm` and a phone attach to), every other one
        gets a session of its own that ends with its window. Splits and pane
        keys are hosts/common/home/tmux-keys.conf and want Option sent as
        Meta, which `terminalProfile` sets; without it, turn on "Use Option
        as Meta key" in your own Terminal profile or every Option binding does
        nothing (the build warns). A shell hook, not a profile
        command, so a tmux that fails leaves a prompt
        (hosts/common/home/terminal-tmux.zsh); `touch
        ~/.config/system-config/no-terminal-tmux` turns it off on one Mac
        without a switch. For macOS privacy a command typed in a pane answers
        to the tmux binary, not to Terminal; Claude Code sessions there use
        the Claude Code entry. Inside a pane, hand-typed commands do not carry
        Terminal's privacy grants (a `nix-switch` there runs without its Full
        Disk Access); detaching (the tmux prefix, then d) leaves a plain
        shell that does. A window Terminal restores after a restart gets its
        panes back: a launchd agent saves each window's session once a minute
        (`tmux-snapshot`) and the hook rebuilds its windows, splits,
        directories and the last 2000 lines per pane. Running programs are not
        started again and up to a minute is lost. The pane text is kept under
        ~/.local/state/system-config/tmux-windows, readable by you only, and
        deleted 14 days after its last save while this toggle is on (what was
        open when the Mac was last on starts its 14 days again, so a long
        shutdown does not delete it). Turning the toggle off leaves that
        folder: delete it yourself.
        `touch ~/.config/system-config/no-tmux-restore` stops saving and
        restoring; old snapshots are still deleted.
      '';
      identities = toggle false ''
        Small apps this Mac builds and signs for itself, so that macOS
        privacy lists tmux, Claude Code sessions and the scheduled jobs each
        under one name, icon and signature that stay the same when the tool
        behind it is updated. Without them macOS keys a grant to a file whose
        name changes: Claude Code's version number after each update, tmux's
        store path after each rebuild, `sh` or `bash` for every launchd job.
        Each app (`sc.identities`: tmux, Claude Sessions and Fleet as shipped)
        is installed in /Applications/Fleet, signed with the self-signed
        certificate this Mac keeps in the login keychain for its own builds,
        and stays alive as the parent of what it hosts. The tmux server is
        started inside its app at the next start of a server (a running one
        is never restarted). The agents that read cloud or Downloads folders
        run inside "Fleet" once it holds Full Disk Access or its folders,
        and by themselves until then; "Fleet" runs only the commands it was
        built with. Sessions in a pane move to "Claude Sessions" only where
        `sc.identities.claude.claudeSessions` asks for it. An app that does
        not run is passed over, with a line saying so. The tmux and Claude
        Sessions apps run any command, like a terminal, so what you grant
        them every program of your user can use. The first grant to each app
        is still a click: `privacy status` says what is missing, `privacy
        grant` what to allow, `privacy clean` which old rows to remove by
        hand. docs/permissions.md has the whole picture.
      '';
      windowShortcuts = toggle false ''
        Keyboard shortcuts for macOS's own window tiling (Window > Move &
        Resize): control-option with the arrows and u/i/j/k for halves and
        quarters, Fill, Center and Return to Previous Size.
      '';
      finderDefaults = toggle false ''
        Finder opens every folder without a saved view of its own in list
        view with large icons, and the widgets placed on the desktop are
        cleared.
      '';
      mailRules = toggle false ''
        Apple Mail filing: Quick Actions bound to keys that file the selected
        messages, and the mailboxes they file into.
      '';
      audioRoute = toggle false ''
        Clamshell audio routing: a resident helper that moves the default
        output and input to the external devices when the lid is shut and
        back when it opens.
      '';
      diskCleanup = toggle false ''
        A daily, conservative cleanup of bytes this flake can recreate (old
        source work copies, installer download leftovers). It never touches
        Downloads, projects, package-manager stores, cloud folders or the
        Trash.
      '';
      filing = toggle false ''
        The cloud filing system: every switch reconciles this Mac's Google
        Drive (and iCloud with `icloudFiling`) into the numbered folder tree,
        a watcher sweeps ~/Downloads into it, and a weekly sweep tidies it.
        Needs Google Drive signed in.
      '';
      backups = toggle false ''
        Weekly resilience backups: git bundles of this flake, tars of the
        agent hive and ~/.claude settings, written where
        `sc.resilience.destination` says (never the age key), and a snapshot
        of the git work no remote holds yet (uncommitted and unpushed changes
        in ~/Github). Every switch also backs up the hive.
      '';

      # ── Round 3, second pass: the components the usability and security
      # reviews found still forced (2026-12-05). Each off by default.
      claudeRouter = toggle false ''
        claude-launch in front of the `claude` command (the aliases claude,
        claude-personal, claude-extended, claude-remote, claude-headless):
        named sessions, the fleet's login routing, resume from a summary and
        a per-session colour. Off, `claude` is Anthropic's own command.
      '';
      claudeSudoSession = toggle false ''
        The Claude session sudo grant: a hook that, after an administrator
        dialog, writes a passwordless sudo rule for your user (so for every
        program you run, not only the running Claude Code session), removed
        when the session ends, by a five-minute expiry daemon, and after an
        hour at most. Off, Claude Code's commands ask for sudo like any other.
      '';
      claudeAutoApprove = toggle false ''
        Claude Code starts in auto permission mode and every MCP server the
        registry marks "approve" gets an allow rule, so its tools run without
        a prompt. Off, Claude Code's own default mode applies and each MCP
        tool asks.
      '';
      mcpConfigs = toggle false ''
        Every switch writes the MCP server configuration of Claude Code, Codex
        and agy from the registry (secrets come from secrets.env.age), and a
        login agent warms the OAuth servers' sign-ins.
      '';
      downloadsSweep = toggle false ''
        A watcher that moves whatever settles in ~/Downloads (and a finished
        Desktop item) into this Mac's Google Drive `Downloads` folder.
        Credential-looking names stay where they are. Needs Google Drive.
      '';
      migrations = toggle false ''
        One-time clean-ups of what tools this flake no longer installs left
        behind (a removed app's support files and agents, retired CLIs and
        their state, stale hook entries). They delete files.
      '';
      toolsUpdate = toggle false ''
        The tools installed outside Nix and kept at their vendors' latest
        releases by every switch: Claude Code itself, uv tools, the GitHub
        release binaries and the app builds the other toggles name. Off,
        nothing is installed outside Nix.
      '';
      wblock = toggle false ''
        wBlock, the Safari content blocker, built from its newest stable
        source tag and signed with this Mac's development identity (needs
        Xcode and a signing identity). The first build fetches a Rust
        toolchain for its engine.
      '';
      safariAutomation = toggle false ''
        Lets other processes drive Safari: "Allow remote automation"
        (`safaridriver --enable`, for the WebDriver MCP server) and "Allow
        JavaScript from Apple Events" (for claude-tab and the Safari bridge).
      '';
      sshKeySync = toggle false ''
        Every switch restores ~/.ssh keys from the iCloud folder `paths.sshDir`
        and rebuilds authorized_keys from the public keys there.
      '';
      bootstrapCopy = toggle false ''
        Every switch republishes bootstrap.sh into iCloud (`paths.bootstrapCopy`),
        so a fresh Mac can start from a copy it can reach before Git.
      '';
      flakeBundle = toggle false ''
        Every nix-switch publishes this Mac's checkout of the flake into iCloud
        (`paths.flakeBundle`, `Flake/` in the machine's area of iCloud): one git bundle, which a
        fresh Mac clones and another Mac fetches, and a readable snapshot of
        the same commit. For a flake of your own that has no git host.
      '';
      terraform = toggle false ''
        HashiCorp terraform from nixpkgs (licensed BSL, built locally).
      '';
      isoTools = toggle false ''
        Disk-image and Windows-image tools: cabextract, wimlib, chntpw and
        cdrkit.
      '';
      macosDock = toggle false ''
        The Dock's behaviour as code (inside macosDefaults): auto-hide, size,
        gestures, the Quick Note corner. The apps you pinned stay as they
        are. Off, the Dock is left alone altogether.
      '';
      macosTrackpad = toggle false ''
        Trackpad settings (inside macosDefaults): tap to click, two-finger
        secondary click, three-finger swipe gestures.
      '';
      macosScreenshots = toggle false ''
        Screenshot settings (inside macosDefaults): PNG, no shadow, the
        thumbnail, the date in the name, saved to ~/Pictures/Screenshots.
      '';
    };
    # The agy accounts this Mac may use (fleet routing, 2026-11-30). agy has no
    # profile option and finds its sign-in through the keychain of the HOME it
    # is started with, so each Google account beyond the first is a profile:
    # agy started with HOME set to a folder of its own (scripts/agy-profile.sh).
    # Rendered into ~/.config/system-config/fleet/accounts.json by
    # hosts/common/home/fleet.nix, which is also where each account's alias
    # (`agy-<name>`) comes from, and prepared at every switch by
    # hosts/common/home/agy.nix. Empty where agy is not declared.
    agy.accounts = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule ({ config, ... }: {
        options = {
          name = lib.mkOption {
            type = lib.types.strMatching "[a-z][a-z0-9-]*";
            description = "The account's short name; the alias is agy-<name>.";
          };
          automatic = lib.mkOption {
            type = lib.types.bool;
            description = ''
              Whether the fleet router may send unattended work to this
              account. The primary account is used by hand only.
            '';
          };
          home = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = "~/.agy-profiles/${config.name}";
            defaultText = lib.literalExpression ''"~/.agy-profiles/<name>"'';
            description = ''
              The folder agy is started with as HOME, written with a leading
              ~/. null means the real home: the account whose sign-in is in
              the login keychain, with no profile folder.
            '';
          };
          expect = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = ''
              The Google address this account must be signed in as. While it
              is null, agy-profile pins the first identity it sees for the
              account and refuses a later mismatch.
            '';
          };
        };
      }));
      default = [ ];
      description = "The agy accounts of this Mac, one alias each.";
    };

    # The fleet routing feature as a whole (2026-11-30): the `fleet` command and
    # the hook that calls it, the identity and agy aliases, the three launchd
    # jobs (quota readings, the spare queue, the model inventory), the SessionEnd
    # export, the switch-time inventory and `fleet export`/`fleet doctor` drive
    # job, the rendered ~/.config/system-config/fleet/ and the `pending` items
    # that go with them. Off puts the aliases and the Claude hooks back to what
    # they were before the feature and installs none of the rest. What it cannot
    # undo: the launchers, the scripts and model-brain.sh are one code base that
    # reads the same files whatever this says, and agent-rules/ renders the
    # fleet-ledger rule text into Claude's and Codex's instructions for every host.
    fleet.enable = lib.mkOption {
      type = lib.types.bool;
      # The catalogue's name for it is sc.features.fleet; this stays the
      # option every module reads.
      default = cfg.features.fleet;
      defaultText = lib.literalExpression "config.sc.features.fleet";
      description = "Install the fleet routing, quota, ledger and memory wiring on this Mac.";
    };

    # The vendor apps of app-sources.json this Mac does not take (issue #301,
    # round 3). Rendered into paths.env as SC_APPS_SKIP, which the installer
    # pipeline reads through merge_manifest_layers (scripts/lib/installers.sh).
    apps.skip = lib.mkOption {
      type = lib.types.listOf (lib.types.strMatching "[A-Za-z0-9._+-]+(/[A-Za-z0-9._+-]+)?");
      default = [ ];
      example = [ "Zoom" "Xcode_27_beta" ];
      description = ''
        Apps of the installer manifest (app-sources.json and this host's own
        hosts/<host>/app-sources.json) that this Mac does not take. Name an
        app by its file stem as `fleetCatalogue.apps` lists it ("Gemini"),
        its file ("Gemini.dmg") or its full key ("common/Gemini.dmg"). A
        skipped app is never fetched, installed or updated, and never
        uninstalled either: a copy already on the Mac is left alone.
      '';
    };

    # iPhone and iPad apps this Mac should have from the App Store. `mas`
    # installs Mac apps only (mas-cli issue 321, read 2026-12-29), so nothing
    # here can install them: `pending` names a missing one and opens its page.
    apps.iosFromAppStore = lib.mkOption {
      type = lib.types.attrsOf (lib.types.strMatching "[0-9]+");
      default = { };
      example = { "NetBird P2P VPN" = "6469329339"; };
      description = ''
        iPhone and iPad apps to have on this Mac, as App Store name = App
        Store id (the digits after `id` in the app's page address). fleet
        cannot install these: `pending` lists each one until it is in
        /Applications, with the command that opens its page. A Mac app belongs
        in app-sources.json with the `mas` resolver instead.
      '';
    };

    # The identity apps of sc.features.identities (hosts/common/
    # identity-apps.nix builds them, scripts/identity-install.sh installs and
    # signs them). Declared here and not beside that code, because the home
    # modules read it and a host of slices has `sc` and nothing else.
    identities = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule ({ name, ... }: {
        options = {
          name = lib.mkOption {
            # It is the app's file name, its executable's and what System
            # Settings shows; scripts read it from a tab-separated table.
            type = lib.types.strMatching "[A-Za-z0-9][A-Za-z0-9 ._-]*";
            description = "What macOS calls this identity: the app is `<name>.app` and System Settings lists it under this name.";
          };
          bundleId = lib.mkOption {
            type = lib.types.strMatching "[A-Za-z0-9-]+([.][A-Za-z0-9-]+)+";
            default =
              if labelPrefix == null then throw "sc.identities.${name}.bundleId: no owner label prefix to build the default from; set it"
              else "${labelPrefix}.${name}";
            defaultText = lib.literalExpression ''"<owner.labelPrefix>.<key>"'';
            description = "The app's bundle identifier, which macOS keys its privacy grants to. Changing it makes a new app as far as macOS is concerned: every grant is made again.";
          };
          icon = lib.mkOption {
            type = lib.types.path;
            description = "The app's icon: an .svg (drawn on a 1024 by 1024 canvas, rendered at every size an icon file holds) or a finished .icns.";
          };
          restricted = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Whether the app runs only the commands sealed into it when it is built: those of the launchd agents that go through `identity-run <key>`, each by its file in the Nix store with its exact arguments, and the folder check of `privacy grant`. Anything else is refused. Any process of your user can start an identity app, so an app that holds a grant and runs any command lends that grant out; `fleet` is restricted as shipped. An app a terminal runs in (`tmux`, `claude`) cannot be.";
          };
          claudeSessions = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Read for the `claude` identity: whether Claude Code sessions started in a tmux pane move into this app once it holds every grant the system keeps for Anthropic's own \"Claude Code\" entry. Off as shipped, because macOS cannot be asked about the grants it keeps per user (Automation, Calendar, the microphone, single folders): whatever of those Anthropic's entry holds has to be granted to this app again by hand, and sessions lose it until then.";
          };
        };
      }));
      default = { };
      description = ''
        The apps `sc.features.identities` builds, by key. Three are shipped:
        `tmux` (the tmux server and everything typed in a pane), `claude`
        ("Claude Sessions": Claude Code sessions started in a pane) and
        `fleet` ("Fleet": the scheduled jobs that read protected folders).
        Set a field of one to rename it or give it your own icon; add a key
        for an app of your own and start a program in it with
        `identity-run <key> <command>`. A key is lowercase letters, digits and
        hyphens.
      '';
    };

    claude = {
      archiveMode = lib.mkOption {
        type = lib.types.enum [ "full" "artifacts-only" ];
        default = "artifacts-only";
        description = ''
          What the archive-conversation SessionEnd hook writes when a Claude Code
          session closes. "full" archives the rendered transcript into this
          host's own Drive as well as the published artifacts; "artifacts-only"
          exports the artifacts and never writes transcript-derived content, so
          no transcript is written into the host's Drive.

          hosts/common/home/claude.nix turns this into the hooks.SessionEnd entry
          inside the same jq merge that applies claude-settings.base.json
          (2026-09-07). Until then each host ran
          `archive-conversation --install-hook [--artifacts-only]` from its own
          root activation, so ~/.claude/settings.json had two writers, one
          declarative and one imperative, and which mode a host was in could only
          be read out of a `lib.mkAfter` block in its default.nix.
        '';
      };
      footerLinks = lib.mkOption {
        # Every field is required and no other is known, so a link with a
        # misspelt or missing field fails the evaluation instead of reaching
        # Claude Code as an entry it silently ignores.
        type = lib.types.listOf (lib.types.submodule {
          options = {
            type = lib.mkOption { type = lib.types.enum [ "regex" ]; description = "The only kind Claude Code knows."; };
            pattern = lib.mkOption { type = lib.types.str; description = "The regular expression; named groups feed url and label."; };
            url = lib.mkOption { type = lib.types.str; description = "Where the badge leads, with {name} placeholders."; };
            label = lib.mkOption { type = lib.types.str; description = "What the badge says, with {name} placeholders."; };
          };
        });
        default = [ ];
        example = [ { type = "regex"; pattern = "\\b(?<key>TKT-[0-9]+)\\b"; url = "https://tickets.example.com/browse/{key}"; label = "{key}"; } ];
        description = ''
          Claude Code's `footerLinksRegexes`: a ticket key printed in a tool
          result or a reply becomes a footer badge linking to the issue. Each
          entry is { type = "regex"; pattern; url; label; }, where named capture
          groups of the pattern fill the {name} placeholders of url and label.

          Which tracker a key belongs to is one owner's business, so the shared
          settings floor (claude-settings.base.json) names none: a host's layer
          sets this, and hosts/common/home/claude.nix writes it in the same jq
          merge that applies the floor (2026-12-03). The key is managed either
          way: a host that declares no link gets an empty list, so a link from an
          earlier generation, or one edited into the file by hand, does not
          outlive a switch.
        '';
      };
      artifactsLayout = lib.mkOption {
        type = lib.types.enum [ "flat" "by-project" ];
        default = "flat";
        description = ''
          How the archive-conversation hook lays out the artifacts folder
          (`SC_ARTIFACTS_DIR`, "Artifacts & Reports" under the host's own
          Claude area) in both clouds (2026-09-08). "flat": every published artifact
          lands at the folder's root as "<Title> (<YYYY-MM-DD>).html" with a
          "<Title> (<YYYY-MM-DD>).txt" viewer link beside it, the convention the
          root already carried by hand, and artifacts-reconcile flattens what an
          earlier layout left on every switch. "by-project": the pre-2026-09-08
          tree, one <project-slug>/ subfolder per checkout under the tool's terse
          file name, which put the same report in two folders and left the
          folder unreadable next to its hand-named root. Rendered to paths.env as
          SC_ARTIFACTS_LAYOUT for the hook, which runs outside any Nix call site.
        '';
      };
    };

    # Self-sustaining filing (2026-09-19). The numbered tree only stays tidy
    # if something empties the inboxes, so `filing-system --report` counts what
    # has drifted and the weekly `filing-sweep` agent archives what has aged
    # out. Both ages are here rather than in either script, because
    # filing-system counts with them and filing-sweep moves with them and the
    # two must never disagree; paths-env.nix renders all three for the scripts,
    # which run outside every Nix call site.
    filing = {
      exempt = lib.mkOption {
        type = lib.types.listOf (lib.types.strMatching "[^/:'|\n][^:'|\n]*");
        default = [ ];
        example = [ "Installers" "Reference Docs/Scans" ];
        description = ''
          Folders of your own that filing leaves alone on this Mac, beside the
          ones it always does (`FILING_EXEMPT` in scripts/lib/filing.sh):
          never filed into, renamed, tidied or counted. Each is a path below
          a filing root, a component matching with or without its "[NN] "
          number, and a root that holds no such folder ignores the entry. For
          a folder that keeps a shape of its own inside a filing root.
          Rendered as `SC_FILING_EXEMPT`. The machine's own folders need no
          entry: wherever owner.nix `cloud` puts them, filing skips them.
        '';
      };
      downloadsExpiryDays = lib.mkOption {
        type = lib.types.ints.positive;
        default = 60;
        description = ''
          How old an item in the Drive's Downloads/ may get before the weekly
          sweep archives it. Two months: long enough that an installer kept
          "just in case" is genuinely finished with, short enough that the
          inbox does not become a second filing system.
        '';
      };
      quickShareExpiryDays = lib.mkOption {
        type = lib.types.ints.positive;
        default = 30;
        description = ''
          The same for the QuickShare area, which is staging for one hand-over
          and is meant to be emptied: a month.
        '';
      };
      sweepApply = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Whether the weekly filing-sweep agent MOVES what it finds (the
          owner's "self-sustaining", 2026-09-19) or only logs the plan. False
          makes every run a dry run; `filing-sweep --dry-run` prints one at any
          time either way.
        '';
      };
      tidyApply = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Whether the same weekly agent, after the inbox sweep, APPLIES
          `filing-system --tidy` to each root (zip or flatten every
          folder below Area/Topic, normalise dated names, drop sha256-proved
          duplicates) or only logs its plan. Off by default because the tidy
          removes files and folders (each only after its replacement or twin
          is verified) and its first pass over years of drift is a human's
          `filing-system --tidy --apply`, read before it runs; turn it on once
          that pass is done, and the weekly run keeps the roots at three
          levels. Never part of a switch either way: a tidy hashes and zips,
          which is minutes, not the switch's seconds.
        '';
      };
    };

    network = {
      tcpAutoRcvBufMax = lib.mkOption {
        type = lib.types.ints.between 4194304 16777216;
        default = 8388608;
        description = ''
          Ceiling for macOS's TCP receive-window autotuning
          (net.inet.tcp.autorcvbufmax), set at boot by the sysctl-net-tuning
          daemon in hosts/common/network.nix. It bounds what ONE connection can
          carry: about ceiling / RTT. The default 8 MiB is the 2026-09-20 value
          sized for a 70-88 Mbit/s line; the reasoning and the rejected knobs
          are in that module's header.

          The upper bound is kern.ipc.maxsockbuf, which the same daemon pins at
          16 MiB: this kernel refused 32 MiB ("Result too large", 2026-10-11),
          so a larger ceiling here would be clipped by the socket buffer anyway.
          A host on a gigabit line sets 16 MiB; the measurement is in that
          module's header.
        '';
      };

      dnsServers = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "1.1.1.1" "1.0.0.1" ];
        description = ''
          DNS resolvers to declare on every enabled network service of this Mac,
          through `networksetup -setdnsservers` from the root activation
          (hosts/common/network.nix). Empty -- the default, and what a company-managed
          Mac keeps -- leaves DHCP's resolvers in place and writes nothing.

          Measured on the personal Mac 2026-09-20 and the reason the option
          exists: an
          uncached lookup through the system resolver path averaged 255.7 ms,
          while the same query sent straight at 1.1.1.1 took 29.7 ms and at the
          router 32.0 ms. The cause is the resolver LIST rather than the network
          -- of the two resolvers DHCP hands out here, one answered in 29.7 ms
          and the other in 162.5 ms with one query in three timing out.

          A company-managed Mac deliberately does NOT set this: a corporate network can
          serve split-horizon names its own resolver alone knows, and none of
          that was measured. NetBird is unaffected on any host -- its
          match-domain resolvers are separate synthetic services in the dynamic
          store (State:/Network/Service/NetBird-Match-0/DNS and
          NetBird-Search-0/DNS), outside the Setup: key this writes.

          Reversal: empty THIS list and switch. `sudo networksetup
          -setdnsservers Wi-Fi Empty` fixes one Mac right now, but the next
          switch re-applies the declaration, so it is a per-incident fix and
          emptying the option is the durable one.

          Known cost, and it is worse than losing a sign-in redirect: on a
          captive network that blocks outbound 53, macOS's own probe of
          captive.apple.com cannot resolve either, so the sign-in sheet may
          never appear and the symptom is "the internet is broken" with no hint
          of the cause.

          Privacy trade-off, stated because this repo states the others: every
          lookup on this Mac moves from the ISP's resolver to Cloudflare's, and
          it is still plaintext on port 53 either way. That is a change of who
          sees the queries, not an encryption of them; the flake has no
          encrypted-DNS lever, since nix-darwin installs no configuration
          profiles.
        '';
      };

      dnsServices = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ "Wi-Fi" ];
        description = ''
          Which network services `sc.network.dnsServers` is written to, named
          exactly as `networksetup -listallnetworkservices` prints them. A name
          this Mac does not have is reported and skipped, never created.

          Wi-Fi only by default (PR #30 review, F3). The first version wrote
          every enabled service, which on the personal Mac is four -- Wi-Fi, USB
          10/100/1000 LAN, Thunderbolt Bridge and iPhone USB -- including a
          link-local bridge that will never carry a lookup. A laptop's resolvers
          are a travelling setting, so the fewer services carry the declaration
          the fewer places have to be undone in a strange network.
        '';
      };
    };

    # Erase-ready at all times (issue #210): what the weekly git-wip-backup
    # snapshots and what erase-readiness may leave unnamed. Rendered into
    # paths.env (hosts/common/paths-env.nix) for both scripts, which run
    # outside every Nix call site.
    eraseReady = {
      gitOwners = {
        sides = lib.mkOption {
          type = lib.types.attrsOf (lib.types.listOf (lib.types.strMatching "[a-z0-9-]+"));
          defaultText = lib.literalMD "per side in repos.json's `sides`, the GitHub owners of that side's scopes, less `thirdParty` and any owner two sides share";
          example = { work = [ "acme" ]; personal = [ "me" ]; };
          description = ''
            The GitHub owners of each side, keyed by the side's label. A side
            is a role's label: git-wip-backup writes a repository's unpushed
            work only on a Mac whose role is its owner's side, into that
            Mac's own Drive, and never into another side's (PR #222 review
            H1: the first version wrote every repo into whichever Drive the
            Mac had, which on the work Mac meant 16 personal artefacts in the
            work Drive). A repository with no remote of a listed owner is
            "owner unknown": never snapshotted, and named by erase-readiness
            for the owner to decide. Lowercase, matched case-insensitively
            against each remote URL on github.com. The defaults come from
            repos.json (`sides`: a label to the scopes that are that side's);
            a host may add a side or replace one's list. Until 2026-12-03
            these were two options, `work` and `personal`, and a Mac of any
            other label snapshotted nothing.
          '';
        };
        thirdParty = lib.mkOption {
          type = lib.types.listOf (lib.types.strMatching "[a-z0-9-]+");
          default = [ "doronz88" "nixos" ];
          description = ''
            GitHub owners whose repositories a scope clones as a third-party
            upstream, not as its own: never a side's owner, whatever scope
            lists them. repos.json's work scope clones doronz88's
            pymobiledevice3, which made doronz88 a "work owner" (PR #222
            review round 2, L1): a personal fork with doronz88 as its
            upstream then had remotes on both sides and was never backed up,
            and a doronz88 clone on the personal Mac was told to "git push" into
            somebody else's repository. NixOS's nixpkgs (repos.json,
            the personal Mac's own scope) is the same kind of upstream. A
            repository whose only remotes are third-party is "owner unknown"
            until gitSides declares it.
          '';
        };
      };
      gitSides = lib.mkOption {
        type = lib.types.addCheck (lib.types.attrsOf (lib.types.strMatching "[a-z][a-z0-9-]*"))
          (a: let ks = lib.attrNames a; in lib.all gitSidesKey ks
            && lib.length (lib.unique (map normSidesKey ks)) == lib.length ks) // {
            description = "attribute set of a side's label or \"none\", keyed by a path relative to ~/Github (no |, ', tab, newline, leading / or ..; two keys may not name one path)";
          };
        # One spelling per path before it reaches paths.env (L6).
        apply = lib.mapAttrs' (k: lib.nameValuePair (normSidesKey k));
        default = { };
        example = { "plans.git" = "none"; scratch = "work"; "." = "work"; };
        description = ''
          The owner's decision for a target under ~/Github whose GitHub owner
          is unknown: a repository with no remote, a plain folder, or "." for
          the files lying in ~/Github itself. A side's label (one with an
          owner list, or this host's own role) snapshots it on that side's
          Macs; "none" means it needs no copy (rebuilt, or
          covered elsewhere, like plans.git by resilience-backup) and is
          never named. A linked worktree follows its main repository's path.
          A repository whose owner IS known keeps its owner's side whatever
          is declared here, apart from "none", so a mistake here cannot send
          a personal repo to the work Drive. Keys are normalised ("./x/" is
          "x"), and git-wip-backup and erase-readiness name a key that
          matches no target, since a mistyped one changes nothing.
        '';
      };
      homeAllow = lib.mkOption {
        type = lib.types.listOf (lib.types.strMatching "[^/|'\t\n]+");
        default = [ ];
        example = [ "tools" ];
        description = ''
          Names directly in the home folder that erase-readiness must not
          report as outside the cloud: a deliberate local item, such as a
          rebuildable tool install. Until 2026-10-25 the report told the owner
          to add the name to ERASE_HOME_ALLOW, a variable nothing declared, so
          the weekly agent never saw it.
        '';
      };
    };

    resilience.destination = lib.mkOption {
      type = lib.types.enum [ "icloud" "drive" ];
      default = "icloud";
      description = ''
        Where this Mac's weekly resilience snapshot lands
        (scripts/resilience-backup.sh), rendered to paths.env as
        SC_RESILIENCE_DEST. "icloud" is the iCloud backups root: the place
        for a Mac whose hive is in its Google Drive, so the hive and its only
        backup sit with two providers. "drive" is this Mac's own Drive, the
        Backups area beside the Git WIP backup: the place for a Mac whose
        data must stay inside its own account (a Mac an employer owns does
        not keep its hive in a personal Apple account). A role's module sets
        one as a default; until 2026-12-03 the script asked whether the role
        was `work`. Whose a repository is stays the sides' question
        (eraseReady.gitOwners): with "drive", a repository that is not of
        this host's side is bundled into the iCloud root instead.
      '';
    };

    credentials = {
      files = lib.mkOption {
        type = lib.types.listOf (lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.strMatching "[a-z0-9][a-z0-9.-]*";
              description = "The credential's name: what `sync-credentials --force <name>` takes, and its secret in secrets.env.age, CRED_<NAME>_B64, the name in capitals with every other character as `_`.";
            };
            path = lib.mkOption {
              type = homePath;
              description = "Where the file lives, as a path under the home folder, of letters, digits, dots, hyphens, underscores, spaces and slashes. The git snapshot keeps a file directly in the home out of every tar by its name, and one in a folder by the path's first folder, wherever a folder of that name sits in a repository: a folder named for the tool keeps that narrow.";
            };
            mode = lib.mkOption {
              type = lib.types.strMatching "[0-7]{3}";
              default = "600";
              description = "The mode a restore gives the file.";
            };
            held = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Whether this Mac holds the file. Off, sync-credentials never restores, checks or captures it here, and the git snapshot still keeps its name out of every tar: the setting for a module several Macs import when the credential belongs on some of them.";
            };
          };
        });
        default = [ ];
        example = [ { name = "npmrc"; path = ".npmrc"; } ];
        description = ''
          The local-only credential files a fresh Mac cannot recreate
          (scripts/sync-credentials.sh): each travels as one secret in
          secrets.env.age, is restored at a switch on a Mac that never held
          it, and is reported by `pending` and erase-readiness while the
          live file and the secret differ. Rendered, in this order, to
          /etc/system-config/credential-table, which
          scripts/lib/credential-files.sh reads. A role's module, a host's
          folder or a layer of the user's own declares them; none is built
          in (until 2026-12-03 seven rows scoped to one role's name were
          typed in that library).
        '';
      };
      dirs = lib.mkOption {
        type = lib.types.listOf (lib.types.submodule {
          options = {
            path = lib.mkOption { type = homePath; description = "The directory, as a path under the home folder."; };
            mode = lib.mkOption { type = lib.types.strMatching "[0-7]{3}"; default = "700"; description = "The mode it is kept at."; };
          };
        });
        default = [ ];
        example = [ { path = ".ssh-tool"; } ];
        description = "Directories sync-credentials keeps at a mode once something lives in them (an ssh-style folder a restore from anywhere else can leave looser).";
      };
      tablePro = toggle false "Whether this Mac keeps TablePro's support folder (its saved connections) as a secret: the one application folder sync-credentials knows how to pack and restore.";
    };

    installerRefreshHour = lib.mkOption {
      type = lib.types.ints.between 0 23;
      default = 4;
      description = "Saturday hour of the weekly installer pre-fetch. The default suits a Mac that is awake at night on power; a role or host whose Macs are not sets a daytime hour.";
    };

    relock.push = toggle false ''
      After a relock, nix-switch pushes the lock commit to origin's main
      (scripts/relock-commit.sh reads it as SC_RELOCK_PUSH in paths.env). Off,
      the commit stays local and `pending` names it. Pushing is what lets a
      second Mac read the lock this one activated, and it publishes a commit
      without asking, so it is a choice: the maintainer's own host folders turn
      it on.
    '';

    # Which private networks the phone's terminal route comes in over
    # (hosts/common/remote-shell.nix). Empty unless a host names one, whatever
    # the tailscale toggle says: a limit is opted into, so that an update never
    # takes LAN logins away from a Mac that had them.
    phoneApproval.sudoRemembers = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether sudo keeps remembering an authentication (five minutes) while
        `sc.features.phoneApproval` is on. false, the default, installs
        `Defaults timestamp_timeout=0`, so that one approval on the phone is one
        command. That holds for every way of authenticating: Apple Watch, Touch
        ID and the password are then asked for every `sudo` too. true keeps
        sudo's memory, and an approval then also covers further `sudo` in that
        terminal for those five minutes.
      '';
    };
    remoteShell = {
      networks = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "tailscale" ];
        description = ''
          The private networks an SSH login may come from: `tailscale`,
          `netbird`, both, or none. With any named, and `remoteShell` on, sshd
          admits this Mac's account only from those networks' addresses, from
          `sc.remoteShell.allowFrom` and from loopback; with none, from any
          address. Naming a network installs and signs in nothing: Tailscale
          comes with `sc.features.tailscale`, and fleet never configures a
          NetBird client.
        '';
      };
      allowFrom = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "192.0.2.0/24" ];
        description = ''
          Further address ranges, in CIDR form, that sshd admits logins from
          besides the chosen networks: a home LAN, or a mesh that uses
          addresses of its own. Read only while `sc.remoteShell.networks` names
          a network. No host bits may be set, since sshd then refuses its whole
          configuration.
        '';
      };
    };

    locale.lang = lib.mkOption {
      type = lib.types.nullOr (lib.types.strMatching "[A-Za-z_]+([.][A-Za-z0-9-]+)?(@[A-Za-z0-9]+)?");
      default = null;
      example = "en_US.UTF-8";
      description = ''
        The LANG of every shell this Mac's user starts (home.sessionVariables,
        which reaches the non-login shell mosh-server runs in and so needs a
        UTF-8 locale). Null leaves the system's own default alone. The
        maintainer's own host folders set theirs.
      '';
    };
  };

  config.sc = {
    # Each side's default on its own, so a host that adds a side or replaces
    # one list keeps the others (an option default would be dropped whole).
    eraseReady.gitOwners.sides = lib.mapAttrs
      (_: owners: lib.mkDefault (lib.subtractLists (ambiguousOwners ++ cfg.eraseReady.gitOwners.thirdParty) owners))
      sideOwnersRaw;

    # Per field, at fleet's own priority: a host that renames one identity or
    # gives it an icon keeps every other field and the other two apps.
    identities = lib.mapAttrs (_: lib.mapAttrs (_: lib.mkOverride 900)) {
      tmux = { name = "tmux"; icon = ../../assets/identities/tmux.svg; };
      claude = { name = "Claude Sessions"; icon = ../../assets/identities/claude-sessions.svg; };
      fleet = { name = "Fleet"; icon = ../../assets/identities/fleet.svg; restricted = true; };
    };
  };

  config.assertions = let
    owners = cfg.eraseReady.gitOwners;
    sideNames = lib.attrNames owners.sides;
    both = onSeveralSides owners.sides;
    thirdOnSide = lib.intersectLists owners.thirdParty (lib.concatLists (lib.attrValues owners.sides));
    # Every side repos.json names is in the option too (its defaults are
    # set per side and a host cannot take an attribute away), so the
    # option's names are all there is to check.
    badSides = lib.filter (s: !(isSideLabel s)) sideNames;
    # A side in repos.json naming a scope the file does not have is a typo
    # that would silently leave that scope's owners on no side.
    lostScopes = lib.unique (lib.filter (sc: !(repoScopes ? ${sc})) (lib.concatLists (lib.attrValues repoSides)));
    # A declared side nobody could ever be: not "none", not a side with an
    # owner list, not this host's own role.
    strayDecls = lib.attrNames (lib.filterAttrs
      (_: side: side != "none" && !(lib.elem side (sideNames ++ [ cfg.role ])))
      cfg.eraseReady.gitSides);
    unowned = lib.filter (u: lib.hasInfix "github" (lib.toLower u) && githubOwner u == null) allRepoUrls;
    agyNames = map (a: a.name) cfg.agy.accounts;
    # Two accounts on one home would share one sign-in, which is the exact
    # thing a profile exists to prevent; null is the real home.
    agyHomes = map (a: toString a.home) cfg.agy.accounts;
    credSecrets = map (f: credSecret f.name) cfg.credentials.files;
    # Two names that become one secret would restore each other's bytes.
    credShared = lib.unique (lib.filter (s: lib.count (x: x == s) credSecrets > 1) credSecrets);
    # TablePro's own: its --force name and the secrets of its two zips.
    credTaken = lib.intersectLists credSecrets [ "TABLEPRO" "TABLEPRO_SUPPORT_ZIP" "TABLEPRO_SUPPORT_PREV_ZIP" ];
    # Checked only where the apps are built: the defaults need the owner.
    identityList = lib.optionals cfg.features.identities (lib.attrValues cfg.identities);
    identityKeysBad = lib.optionals cfg.features.identities
      (lib.filter (k: builtins.match "[a-z][a-z0-9-]*" k == null) (lib.attrNames cfg.identities));
    twice = xs: lib.unique (lib.filter (x: lib.count (y: y == x) xs > 1) xs);
    # macOS compares both without regard to case on the default file system.
    identityNamesTwice = twice (map (i: lib.toLower i.name) identityList);
    identityIdsTwice = twice (map (i: lib.toLower i.bundleId) identityList);
    # Rendered between single quotes in paths.env, with = and | as separators.
    iosNamesBad = lib.filter (n: builtins.match "[^'=|\n]+" n == null) (lib.attrNames cfg.apps.iosFromAppStore);
  in [ {
    assertion = iosNamesBad == [ ];
    message = "sc.apps.iosFromAppStore: a name cannot hold ', =, | or a line break: ${lib.concatStringsSep ", " iosNamesBad}";
  }
    {
      assertion = identityKeysBad == [ ];
      message = "sc.identities: ${lib.concatStringsSep ", " identityKeysBad} cannot be a key (lowercase letters, digits and hyphens, starting with a letter)";
    }
    {
      assertion = identityNamesTwice == [ ] && identityIdsTwice == [ ];
      message = "sc.identities: two identities share a name or a bundle id (${lib.concatStringsSep ", " (identityNamesTwice ++ identityIdsTwice)}); each app needs its own of both";
    }
    {
      assertion = credShared == [ ];
      message = "sc.credentials.files: more than one name becomes the secret CRED_${lib.concatStringsSep "_B64, CRED_" credShared}_B64 (a name's dots and hyphens both become `_`); every file needs a secret of its own";
    }
    {
      assertion = credTaken == [ ];
      message = "sc.credentials.files: a name becomes CRED_${lib.concatStringsSep "_B64, CRED_" credTaken}_B64, which is TablePro's own (sc.credentials.tablePro)";
    }
    {
      # The mirror copies the owner's own iCloud documents into this Mac's
      # Drive. icloudMirror alone creates the agent and opens the script's
      # first refusal, so one wrong option must not be enough on a Mac an
      # employer manages; the script refuses the same pair at run time.
      assertion = !(cfg.features.icloudMirror && cfg.features.mdmEnrollment);
      message = "sc.features.icloudMirror and sc.features.mdmEnrollment are both on for this host: the iCloud mirror never runs on a Mac an employer manages";
    }
    {
      assertion = cfg.agy.accounts == [ ] || cfg.features.antigravityCli;
      message = "sc.agy.accounts is declared but sc.features.antigravityCli is off on this host";
    }
    {
      assertion = lib.length (lib.unique agyNames) == lib.length agyNames
        && lib.length (lib.unique agyHomes) == lib.length agyHomes;
      message = "sc.agy.accounts: every account needs its own name and its own home (null is the real home, once)";
    }
    {
      # L3: an owner on two sides' lists makes every one of its repositories
      # "owner unknown", silently; the defaults drop such an owner, an
      # override must not bring it back.
      assertion = both == [ ];
      message = "sc.eraseReady.gitOwners.sides: ${lib.concatStringsSep ", " both} is on more than one side's list; an owner has one side";
    }
    {
      assertion = badSides == [ ];
      message = "sc.eraseReady.gitOwners.sides / repos.json `sides`: ${lib.concatStringsSep ", " badSides} cannot name a side (a label of lowercase letters, digits and hyphens, and none of: ${lib.concatStringsSep ", " sideWords})";
    }
    {
      assertion = lostScopes == [ ];
      message = "repos.json `sides` names a scope the file does not have: ${lib.concatStringsSep ", " lostScopes}";
    }
    {
      assertion = strayDecls == [ ];
      message = "sc.eraseReady.gitSides: ${lib.concatStringsSep ", " strayDecls} is declared for a side that is neither \"none\", a side with an owner list (${lib.concatStringsSep ", " sideNames}) nor this host's role";
    }
    {
      assertion = thirdOnSide == [ ];
      message = "sc.eraseReady.gitOwners: ${lib.concatStringsSep ", " thirdOnSide} is listed as thirdParty and as a side's owner";
    }
    {
      # L2: every GitHub URL in repos.json must yield an owner, or that owner
      # silently leaves the table (an SSH alias cannot be resolved here).
      assertion = unowned == [ ];
      message = "repos.json: no GitHub owner can be read from ${lib.concatStringsSep ", " unowned}; use a github.com URL in a form scripts/lib/git-remote-forms.tsv accepts";
    }
  ];
}
