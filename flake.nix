{
  description = "macOS system configuration: nix-darwin + home-manager, one entry per Mac in hosts/registry.nix";

  # ─── Inputs ──────────────────────────────────────────────────────────────────
  # home-manager, nix-darwin and `nixpkgs-android` follow `nixpkgs`, so one
  # nixpkgs is locked for the hosts; determinate's own nixpkgs is locked but
  # never evaluated here.
  # Branch and range URLs are intentional: the committed `flake.lock` pins
  # every input to an exact revision, a plain `nix-switch` moves them (it runs
  # `nix flake update` and commits the lock), and `nix-switch --no-update`
  # builds exactly the lock. No input carries a rev in its URL.
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    # The Android SDK/NDK only (hosts/common/android.nix). It FOLLOWS nixpkgs
    # since 2026-10-26, the owner's choice of always-latest over the rev pin it
    # had from 2026-10-07: the SDK is unfree, so cache.nixos.org never carries
    # it, and a switch whose update moves nixpkgs rebuilds it locally (a
    # multi-GiB NDK unpack; on 2026-10-07 that ran the work Mac out of disk
    # mid-switch). What bounds that now is nix-switch's free-space check before
    # the update and the nix-gc sweep that retires old generations' copies.
    # A separate name is kept so android.nix imports it without the overlay.
    nixpkgs-android.follows = "nixpkgs";

    home-manager = {
      url = "github:nix-community/home-manager/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-darwin = {
      # Canonical repo moved orgs: LnL7/nix-darwin -> nix-darwin/nix-darwin.
      url = "github:nix-darwin/nix-darwin";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Determinate Nix daemon + flake schemas. flake-schemas is not only for
    # `nix flake show`: its flake is evaluated while the system is built, so a
    # bad release fails the switch, and the lock restore then holds every input
    # back. It follows the newest release; to pin it again put a range such as
    # ~0.5 in place of * and run `nix flake update flake-schemas`.
    determinate.url   = "https://flakehub.com/f/DeterminateSystems/determinate/0.1";
    flake-schemas.url = "https://flakehub.com/f/DeterminateSystems/flake-schemas/*";

    # Addy Osmani's agent-skills (MIT), loaded whole as the Claude Code plugin
    # agent-skills@skills-dir by hosts/common/home/claude-dev.nix. It FOLLOWS
    # `main` since 2026-09-20: the URL carried a rev, which "the two Macs run
    # the same text" was the reason for, and flake.lock -- which both Macs read
    # and which the switch now commits -- gives that guarantee just as well
    # while letting `nix-switch` move it. It was 78 commits behind on the day
    # the pin came off, ending at a clean 0.6.10 release commit.
    agentSkills = { url = "github:addyosmani/agent-skills"; flake = false; };

    # FWC SwiftUI Skills (FloWritesCode, MIT, 332 stars 2026-09-21): Agent
    # Skills format guidance for iOS 26+ SwiftUI (Liquid Glass, iPhone Duo
    # foldable layout). Evaluated in the same sitting as agentSkills'
    # unpinning (~/.cache/system-config/agent-tools/eval-2026-09-21.md): the
    # fleet ships three Swift apps with no SwiftUI knowledge pack until now
    # (usage-meter, stay-awake, claude-for-safari's iOS build), MIT, zero
    # ongoing cost. It has NO `.claude-plugin/plugin.json` of its own (it
    # ships in the plain Agent-Skills format -- two `skills/<name>/SKILL.md`
    # folders, nothing else), so it CANNOT become a `packs` entry the way
    # agentSkills is: `packName` in claude-dev.nix throws without a manifest,
    # confirmed by trying it. Each skill is deployed individually instead --
    # see claude-dev.nix. FOLLOWS its branch, same policy as agentSkills
    # since PR #71: flake.lock is what pins the two Macs to the same text, and
    # `nix-switch` is what moves it forward.
    fwcSwiftuiSkills = { url = "github:FloWritesCode/fwc-swiftui-skills"; flake = false; };

    # Selected plain skills only: no upstream installers or automatic hooks.
    chisleSkills = { url = "github:JayPokale/Chisle"; flake = false; };
    uiSkills = { url = "github:ibelick/ui-skills"; flake = false; };

    # ECC (affaan-m/ECC, MIT; 2.2.3 at the first lock, 2026-10-02): 293
    # skills, 68 agents and 94 commands shaped as ONE Claude Code plugin,
    # loaded as ecc@skills-dir by hosts/common/home/claude-dev.nix -- whole,
    # but from a copy without its hooks or MCP server (that module's comment
    # has why and how), plus five of its rule packs. FOLLOWS main, the
    # agentSkills policy: flake.lock is what pins both Macs to the same text,
    # `nix-switch` moves it.
    ecc = { url = "github:affaan-m/ECC"; flake = false; };

    # ─── Side projects (PUBLIC repos under github.com/ayush5harma) ─────────────
    # Pieces that started here and are useful to anyone on a Mac were
    # extracted into standalone public repos; the three below are consumed back
    # exactly like
    # the vendored sources above: `flake = false`, threaded to the modules as
    # `sideProjects`. The CODE now lives in its own repo with its own README
    # and tests; this flake only decides which rev the fleet runs and how it is
    # wired in.
    #
    # They FOLLOW their default branch (2026-09-20), where each URL used to
    # carry a 40-hex rev. The old shape made a bump reviewable in the flake.nix
    # diff and a bare flake.nix reproducible without its lock; the price was
    # that `nix flake update` -- and so every `nix-switch` -- could not move
    # them AT ALL, and the meter input had to be bumped by hand the same day.
    # The owner's rule is "every nix-switch should update everything", so
    # reproducibility now rests on flake.lock, which is committed -- and which
    # the switch itself commits (scripts/relock-commit.sh), because a lock left
    # uncommitted never reaches the other Mac. A bump is a plain `nix-switch`,
    # or `nix flake update <input>` for one of them; the old rev -> new rev is
    # still one hunk per input in the flake.lock diff.
    #
    # `nixpkgs-android` kept a rev in its URL until 2026-10-26 and now follows
    # nixpkgs; `agentSkills` carried one until it followed `main`; see their
    # own comments above.
    #
    # `ipa-install-on-mac` was a fourth until 2026-12-27. Eider
    # (github.com/ayush5harma/eider) replaced that tool and is an app with a
    # library of its own, not an input, so the app list's `.ipa` kind went
    # with it (IOS_APPS_NOTE, scripts/lib/installers.sh).
    #
    # Two traps a consumer must handle, both a property of the store rather
    # than of these repos (scripts/lib/src.sh, `sc_src_workdir`): a store path
    # is READ-ONLY, so a build.sh that writes beside its own sources fails; and
    # every store file has mtime 1, so an mtime-based "already current" guard
    # never rebuilds after a bump. See docs/reference.md, "What comes from where".
    # Renamed from `claude-meter` on 2026-09-21, when the app upstream became
    # "Usage Meter": it reads codex and agy usage as well as Claude's, so the
    # old name had stopped describing it. The GitHub repo was renamed the same
    # night and the old URL still redirects, so this is a rename for
    # readability, not a repair. Every fleet-side name moved with it.
    usage-meter        = { url = "github:ayush5harma/usage-meter"; flake = false; };
    stay-awake         = { url = "github:ayush5harma/stay-awake"; flake = false; };
    # The Safari extension, its wrapper-app build and the loopback hub. The
    # extension and the hub speak one protocol and it CHANGED at 981b5fa
    # (`/pull` is POST-only), so the built app and the running hub must move
    # together -- which is why an input MOVE rebuilds the outside-Nix apps in
    # the same switch whatever a cache says (scripts/src-inputs-stamp.sh,
    # hosts/common/home/activation.nix). Following main makes that path the
    # normal one rather than the exception.
    claude-for-safari  = { url = "github:ayush5harma/claude-for-safari"; flake = false; };
  };

  outputs = inputs @ { self, nixpkgs, ... }: let
    inherit (nixpkgs) lib;

    # What mkFleet takes, and nothing else (2026-12-20). A misspelt optional
    # argument (`hostDir` for `hostsDir`) used to evaluate fine and build the
    # host from this flake's own hosts/common/, silently ignoring the caller's
    # overrides, and a missing `registry` or `owner` surfaced as an attribute
    # miss deep in the builder.
    fleetArgNames = [
      "registry" "owner" "hostsDir" "rolesDir" "reposFile" "appSources"
      "rev" "shortRev" "ownCheckout" "registryName" "ownerName"
      "specialArgs" "nixpkgsConfig"
    ];
    checkFleetArgs = fleetArgs: result: let
      unknown = lib.subtractLists fleetArgNames (lib.attrNames fleetArgs);
      missing = lib.filter (a: !(fleetArgs ? ${a})) [ "registry" "owner" ];
    in
      if unknown != [ ] then
        throw "lib.mkFleet: unknown argument(s) ${lib.concatStringsSep ", " unknown}; it takes ${lib.concatStringsSep ", " fleetArgNames}"
      else if missing != [ ] then
        throw "lib.mkFleet: missing argument(s) ${lib.concatStringsSep ", " missing}: `registry` is the value of your registry file and `owner` the value of your owner file"
      else result;

    # ─── The fleet builder (lib.mkFleet) ───────────────────────────────────────
    # Everything that follows from a registry and an owner file, as ONE
    # function, so another flake can build its own Macs from these modules
    # with its own two files (template/starter/, issue #301). This flake is
    # its first caller, with hosts/registry.nix and hosts/owner.nix. Its
    # arguments:
    #   registry  the host registry's value (hosts/registry.nix's schema)
    #   owner     the owner file's value (hosts/owner.nix's schema)
    #   hostsDir  where hosts/<name>/{default,home}.nix are looked up; a
    #             host without its own file gets hosts/common/'s
    #   reposFile  the repository manifest the modules read (sc.nix: the
    #             GitHub owners per side), a path to a JSON file shaped like
    #             this flake's repos.json; this flake's own by default
    #   registryName, ownerName  the file names an error message uses for the
    #             registry and the owner file (this flake's own by default,
    #             hosts/registry.nix and hosts/owner.nix; a starter says its own)
    #   specialArgs  more arguments for every module of a host, for your own
    #             flake's inputs (`specialArgs = { mine = inputs; }`); a name
    #             fleet passes itself is refused, never replaced
    #   nixpkgsConfig  added to fleet's nixpkgs config, which no host can set
    #             (`permittedInsecurePackages`, `allowUnfreePredicate`)
    #   rev, shortRev  what a generation records as its revision: the
    #             caller's own (self.rev ...), this flake's by default
    # The scripts, the shared modules, the roles and the published
    # bootstrap.sh stay this flake's whoever calls it.
    #   rolesDir  where hosts/roles/<role>.nix is looked up first; a role with
    #             no module there falls back to this flake's hosts/roles/, so
    #             a caller's file of the same name replaces a shipped one
    #   appSources  the caller's own app manifest, layered over this flake's
    #             app-sources.json the way app-sources.custom.json is (add an
    #             app, change a field, a null field removes that field; a
    #             whole app is left out with sc.apps.skip, not with null,
    #             which makes the installer ignore the entire layer); with
    #             it, or with a hostsDir of the caller's own, each
    #             hosts/<name>/app-sources.json there is read as that host's
    #             manifest
    mkFleet = fleetArgs: checkFleetArgs fleetArgs (let
      hostsDir = fleetArgs.hostsDir or ./hosts;
      rolesDir = fleetArgs.rolesDir or ./hosts/roles;
      # Like appSources: the caller's file once it exists, fleet's until then,
      # so a flake can name ./repos.json before writing one and the modules
      # read the same list clone-repos does (2026-12-26: the starter left the
      # argument commented out, and a repos.json written without uncommenting
      # it was cloned from but not read by the modules).
      reposFile =
        if fleetArgs ? reposFile && builtins.pathExists fleetArgs.reposFile then fleetArgs.reposFile
        else ./repos.json;
      registryName = fleetArgs.registryName or "hosts/registry.nix";
      ownerName = fleetArgs.ownerName or "hosts/owner.nix";
      rev = fleetArgs.rev or self.rev or self.dirtyRev or "dirty";
      shortRev = fleetArgs.shortRev or self.shortRev or "dirty";

      # ─── Google accounts: DECLARED per host, never discovered ───────────────────
      # Each host mounts its own claudeAccount plus the work account (so the
      # personal Drive only where it is the host's own: owner's decision
      # 2026-10-07), and glob order is alphabetical: on
      # 2026-08-24 a ~/Library/CloudStorage glob silently resolved the personal
      # Mac's personal hive to the CORPORATE Drive and began rsyncing personal memory
      # into it (only a transient mount error stopped it). Identity is policy,
      # not filesystem order, so it is declared -- per host in
      # hosts/registry.nix (`claudeAccount`, `personalAccount`), and in
      # hosts/owner.nix for the one account that is not per host (`workAccount`)
      # -- and threaded through `paths` and /etc/system-config/paths.env.
      #
      # ─── The owner (hosts/owner.nix) ─────────────────────────────────────────────
      # What is true of the person on every Mac: the launchd label prefix, the
      # work account, the time zone, where the clone lives, the git identity.
      # Modules receive it as the `owner` argument. Checked here for the same
      # reason the registry is: one named error at eval, not an attribute miss.
      ownerFields = o: [ "labelPrefix" "timeZone" "git" ] ++ lib.optional (!(settingsInCloud o)) "repoDir";
      # May be left out (or null, like workAccount): with no sshKey nothing here names an SSH key, and with
      # no workAccount (left out, null or "": 2026-12-13) there is no employer
      # Drive: modules see "" and every path built from it is "".
      # repoUrl too (2026-12-26): a flake kept without a git host has no
      # remote to name, and bootstrap.sh then clones the bundle published
      # in iCloud (sc.features.flakeBundle).
      # cloud too (2026-12-26): where this owner keeps the flake's own files
      # in iCloud Drive. Until then the three folders were spelled here, so
      # nobody could keep the age key, the published bootstrap.sh or the
      # installers anywhere else, and an owner who wanted one folder for all
      # of it could not have it.
      ownerOptional = [ "sshKey" "workAccount" "repoUrl" "repoDir" "cloud" "claudeFolder" ];
      # Each is a path below the iCloud Drive folder:
      #   system     the machine's area: the age key, SSH/, Credentials/,
      #              Certificates/, Flake/ and iOS Setup/
      #   bootstrap  the folder bootstrap.sh is published to, and the MDM
      #              profile is looked for in
      #   apps       installers handed over through iCloud (SC_CUSTOM_APPS_DIR,
      #              which an app entry's `path` may start with)
      #   config     the settings themselves: the folder holding flake.nix,
      #              owner.nix and registry.nix, as plain files and no git
      #              checkout. No default: named, it stands in for repoDir
      #              and every Mac builds straight from it (2026-12-26, an
      #              owner who wanted no repository of settings on any Mac).
      #              Nix takes such a folder as a `path:` flake, spaces in its
      #              path included (measured that day, nix 2.35.6: evaluate,
      #              build, update and archive).
      cloudDefaults = {
        system = "Documents/[90] System";
        bootstrap = "Documents/[03] Reference Docs";
        apps = "Custom Apps";
      };
      cloudOf = o: cloudDefaults // (o.cloud or { });
      settingsInCloud = o: builtins.isAttrs (o.cloud or null) && o.cloud ? config;
      # Where the settings are, under the home directory.
      settingsRel = o:
        if settingsInCloud o then "Library/Mobile Documents/com~apple~CloudDocs/${o.cloud.config}" else o.repoDir;
      # A path flake is copied into the Nix store whole, tracked or not, and
      # every account on the Mac can read the store. So the settings folder
      # may hold none of the other three: the age key is in one of them.
      # Compared without case, as the file system compares them.
      cloudInsideConfig = o: let config = lib.toLower o.cloud.config; in lib.filter
        (f: let c = (cloudOf o).${f}; in
          builtins.isString c && (lib.toLower c == config || lib.hasPrefix "${config}/" (lib.toLower c)))
        (lib.attrNames cloudDefaults);
      # Written into bootstrap.sh inside double quotes and into paths.env
      # inside single ones, so no character either gives a meaning to.
      cloudPathOk = v: builtins.isString v && v != ""
        && !(lib.any (c: lib.hasInfix c v) [ "'" "\"" "`" "$" "\\" "\n" ])
        && !(lib.any (c: c == "" || c == "." || c == "..") (lib.splitString "/" v));
      validateOwner = o: let
        matches = re: v: builtins.isString v && builtins.match re v != null;
        problems =
          map (f: "missing `${f}`") (lib.filter (f: !(o ? ${f})) (ownerFields o))
          ++ map (f: "unknown field `${f}`") (lib.filter (f: !(lib.elem f (ownerFields o ++ ownerOptional))) (lib.attrNames o))
          ++ lib.optional (settingsInCloud o && o ? repoDir)
            "repoDir and cloud.config both say where your settings are; keep one"
          ++ lib.optional (settingsInCloud o && o ? repoUrl)
            "repoUrl names a git remote and cloud.config a folder without git; keep one"
          ++ lib.optionals (settingsInCloud o && cloudPathOk o.cloud.config) (map
            (f: "cloud.config must be a folder of its own: it is copied into the Nix store, which every account on the Mac can read, and cloud.${f} (\"${(cloudOf o).${f}}\") is inside it")
            (cloudInsideConfig o))
          ++ lib.optionals (o ? cloud) (
            if !(builtins.isAttrs o.cloud) then [ "cloud must be a set ({ system = \"...\"; })" ]
            else map (f: "unknown field `cloud.${f}`") (lib.filter (f: !(cloudDefaults ? ${f}) && f != "config") (lib.attrNames o.cloud))
              ++ map (f: "cloud.${f} must be a plain path below the iCloud Drive folder (\"Documents/[90] System\")")
                   (lib.filter (f: (cloudDefaults ? ${f} || f == "config") && !(cloudPathOk o.cloud.${f})) (lib.attrNames o.cloud))
              # The folder is also written as a flake address, <folder>#<Mac>.
              ++ lib.optional (o.cloud ? config && builtins.isString o.cloud.config && builtins.match ".*[#?].*" o.cloud.config != null)
                   "cloud.config must not contain # or ?: Nix reads what follows as part of its own address")
          # A folder, as cloud's are, but below My Drive.
          ++ lib.optional (o ? claudeFolder && !(cloudPathOk o.claudeFolder))
            "claudeFolder must be a plain path below My Drive (\"[01] Personal/[09] Claude\")"
          # A launchd label and a shell word in paths.env.
          ++ lib.optional (o ? labelPrefix && !(matches "[A-Za-z0-9-]+([.][A-Za-z0-9-]+)+" o.labelPrefix))
            "labelPrefix must be a reverse-DNS name (\"org.example\")"
          ++ lib.optional (o ? workAccount && o.workAccount != null && o.workAccount != ""
                           && !(matches "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+" o.workAccount))
            "workAccount must be an email address (or left out)"
          ++ lib.optional (o ? timeZone && !(matches "[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*" o.timeZone))
            "timeZone must be a tz identifier"
          # Joined to the home directory, and a shell word in paths.env.
          ++ lib.optional (o ? repoDir && !(matches "[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*" o.repoDir
                                             && !(lib.any (c: c == "." || c == "..") (lib.splitString "/" o.repoDir))))
            "repoDir must be a plain path under the home directory"
          # A shell word in the published bootstrap.sh, inside double quotes.
          # It is written into bootstrap.sh and handed to `git clone` inside
          # double quotes: a leading "-" would read as an option, "~" would not
          # expand, and a password in the address would be published.
          ++ lib.optional (o ? repoUrl && !(matches "[A-Za-z0-9/][A-Za-z0-9@:/._+-]*" o.repoUrl
                                             && !(matches ".*://[^/@]*:[^/@]*@.*" o.repoUrl)))
            "repoUrl must be a plain git remote (no spaces, quotes, shell characters, leading \"-\" or \"~\", and no password in it)"
          ++ lib.optional (o ? git && !(builtins.isAttrs o.git
                                        && lib.attrNames o.git == [ "email" "name" ]
                                        && lib.all (v: builtins.isString v && v != "") (lib.attrValues o.git)))
            "git needs `name` and `email`, both non-empty, and nothing else"
          # Written into ~/.ssh/config and the git config as a path under the
          # home directory; its public half is the same path with ".pub".
          ++ lib.optional (o ? sshKey && o.sshKey != null && !(matches "~/[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*" o.sshKey
                                            && !(lib.any (c: c == "." || c == "..") (lib.splitString "/" o.sshKey))
                                            && !(lib.hasSuffix ".pub" o.sshKey)))
            "sshKey must be a private key's path under the home directory, written with a leading \"~/\" (\"~/.ssh/id_ed25519\")";
      in
        if problems == [ ] then o
        else throw "${ownerName}: ${lib.concatStringsSep "; " problems}";
      # Normalised once: no work account reads as "" everywhere below.
      owner = let
        o = validateOwner fleetArgs.owner;
        # A null sshKey is no key, as a null workAccount is no account.
        withKey = if o ? sshKey && o.sshKey == null then removeAttrs o [ "sshKey" ] else o;
      in
        withKey // { workAccount = if (o.workAccount or null) == null then "" else o.workAccount; };
      inherit (owner) workAccount;

      # ─── Hosts (single source of truth: hosts/registry.nix) ─────────────────────
      # Every per-host fact lives in the registry; this only checks each entry,
      # so a typo is one named error at eval rather than an attribute miss deep
      # in a module.
      hostFields = [ "role" "system" "user" "claudeAccount" ];
      # No personalAccount (left out, null or "": 2026-12-13) is a Mac that
      # acts for no personal account; it reads as "" everywhere below.
      hostOptional = [ "personalAccount" ];
      # The name, user and accounts are also written into the published
      # bootstrap.sh as shell words, so each must be a plain one.
      validateHost = name: host: if !(lib.isAttrs host) then
        throw "${registryName}: ${name} is a ${builtins.typeOf host}; a Mac is a set of fields, such as { role = \"mac\"; system = \"aarch64-darwin\"; user = \"you\"; ... }"
      else let
        missing = lib.filter (f: !(host ? ${f})) hostFields;
        unknown = lib.filter (f: !(lib.elem f (hostFields ++ hostOptional))) (lib.attrNames host);
        personal = host.personalAccount or null;
        matches = re: v: builtins.isString v && builtins.match re v != null;
        isEmail = matches "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+";
        problems =
          map (f: "missing `${f}`") missing
          ++ map (f: "unknown field `${f}`") unknown
          ++ lib.optional (!(matches "[A-Za-z0-9-]+" name))
            "the name must be a hostname (letters, digits, hyphens)"
          # A host's check is named after it and the flake's own checks are
          # merged over it with //, so a host called by one of these names
          # lost its check without a word (review of 2026-12-20).
          ++ lib.optional (lib.elem name [ "lint" "public-tree" "local-bin-libs" "bootstrap-block" "mcp-registry" ])
            "the name is one of this flake's own checks (lint, public-tree, local-bin-libs, bootstrap-block, mcp-registry): choose another"
          ++ lib.optional (host ? role && !(builtins.isString host.role && matches "[a-z][a-z0-9-]*" host.role))
            "role must be a label (lowercase letters, digits and hyphens, starting with a letter), not \"${toString host.role}\""
          # Words that already have a meaning where a role is read: repos.json's
          # shared scope, and what git-WIP answers for a repository with no side.
          ++ lib.optional (host ? role && lib.elem host.role [ "common" "none" "unknown" "failed" "other" "both" "unreadable" ])
            "role \"${toString host.role}\" already means something (repos.json's shared scope, or a git-WIP answer): choose another label"
          # Only Apple silicon: nixpkgs has dropped x86_64-darwin, so any other
          # value used to fail deep in nixpkgs with no pointer to the registry.
          ++ lib.optional (host ? system && host.system != "aarch64-darwin")
            "system must be \"aarch64-darwin\" (Apple silicon is the only system this flake builds), not \"${toString host.system}\""
          ++ lib.optional (host ? user && !(matches "[a-z_][a-z0-9_.-]*" host.user))
            "user must be a macOS short name"
          ++ lib.optional (host ? claudeAccount && !(isEmail host.claudeAccount))
            "claudeAccount must be an email address"
          ++ lib.optional (personal != null && personal != "" && !(isEmail personal))
            "personalAccount must be an email address (or left out)"
          ++ lib.optional (personal != null && personal != "" && personal == workAccount)
            "personalAccount is the work account (${workAccount})";
      in
        if problems == [ ] then host // { inherit name; personalAccount = if personal == null then "" else personal; }
        else throw "${registryName}, host ${name}: ${lib.concatStringsSep "; " problems}";

      hostRegistry = lib.mapAttrs validateHost fleetArgs.registry;
      hosts = lib.attrNames hostRegistry;
      systems = lib.unique (lib.mapAttrsToList (_: h: h.system) hostRegistry);
      forAllSystems = lib.genAttrs systems;

      # ─── The published bootstrap (review F12) ───────────────────────────────────
      # scripts/bootstrap.sh runs on a fresh Mac before the flake exists, so it
      # cannot read the registry; the copy activation publishes to iCloud is this
      # derivation instead: the script with the lines between its
      # `# BEGIN host registry` / `# END host registry` markers rewritten from the
      # registry. Everything outside the markers is the script byte for byte.
      # step_user checks the short name before pick_host knows the host, so
      # one user for every host is a precondition of the script, not a choice.
      bootstrapUsers = lib.unique (lib.mapAttrsToList (_: h: h.user) hostRegistry);
      bootstrapHostLines = let
        users = bootstrapUsers;
        # host_has()'s answer before paths.env exists: the hand-over steps a
        # host has beyond every Mac's, read from what its configuration
        # declares and never from its role's name. `mdm`: it enrols in device
        # management (sc.features.mdmEnrollment). `chrome-apps`: it renders the
        # table of Chrome web apps the bootstrap builds from.
        #
        # Every host embeds this text (its activation publishes the script),
        # so a host whose configuration does not evaluate must cost its own
        # entry and a warning, never every Mac's switch: its own build and
        # checks still fail with the real error. (tryEval catches what the
        # module system throws: an unknown option, a wrong type. A syntax
        # error in a host's file is not catchable and still stops them all.)
        stepsOf = name: let
          c = darwinConfigurations.${name}.config;
          steps =
            lib.optional c.sc.features.mdmEnrollment "mdm"
            # `enable`, not the key: an entry switched off lands nothing in /etc.
            ++ lib.optional (c.environment.etc."system-config/chrome-web-apps.tsv".enable or false) "chrome-apps";
          tried = builtins.tryEval (builtins.deepSeq steps steps);
        in
          if tried.success then tried.value
          else lib.warn "bootstrap host block: ${name} does not evaluate, so its hand-over steps are left out" [ ];
        extraSteps = lib.concatMap (name: let s = stepsOf name; in
          lib.optional (s != [ ]) "${name}=${lib.concatStringsSep "," s}") hosts;
        # What a host mounts: its own claudeAccount and the work account, the
        # pair paths.env names (SC_MY_DRIVE, SC_WORK_MY_DRIVE) and drive_ok
        # checks after the first switch (owner's decision 2026-10-07).
        driveAccounts = lib.mapAttrsToList (name: h:
          "${name}=${lib.concatStringsSep "," (lib.unique (lib.filter (a: a != "") [ h.claudeAccount workAccount ]))}") hostRegistry;
      in
        # Only reached when the published copy is wanted: sc.features.bootstrapCopy
        # forces it from activation (and `nix build .#bootstrap` does), so a
        # registry with several users builds every host once the toggle is off.
        if lib.length users != 1 then
          throw "${registryName}: the published bootstrap.sh checks ONE short name before it knows the host, but the hosts declare ${lib.concatStringsSep ", " users}. Set sc.features.bootstrapCopy = false on every host (the copy is only for a fresh Mac's day one), or give every host the same user; rendering a user per host needs scripts/bootstrap.sh's step_user moved after pick_host first"
        else [
          ''KNOWN_HOSTS="${lib.concatStringsSep " " hosts}"''
          ''HOST_DRIVE_ACCOUNTS="${lib.concatStringsSep " " driveAccounts}"''
          ''DRIVE_WORK_ACCOUNT="${workAccount}"''
          ''HOST_EXTRA_STEPS="${lib.concatStringsSep " " extraSteps}"''
          ''EXPECTED_USER="${lib.head users}"''
          ''REPO_DIR="${settingsRel owner}"''
          ''REPO_URL_DEFAULT="${owner.repoUrl or ""}"''
          # The script runs before the flake exists, so where the owner keeps
          # the age key and where this copy is published travel in it.
          ''ICLOUD_SYSTEM_REL="${(cloudOf owner).system}"''
          ''ICLOUD_BOOTSTRAP_REL="${(cloudOf owner).bootstrap}"''
        ];
      bootstrapSource = builtins.readFile ./scripts/bootstrap.sh;
      bootstrapText = let
        lines = lib.splitString "\n" bootstrapSource;
        begin = lib.lists.findFirstIndex (l: l == "# BEGIN host registry") null lines;
        end = lib.lists.findFirstIndex (l: l == "# END host registry") null lines;
      in
        if begin == null || end == null || end < begin then
          throw "scripts/bootstrap.sh: the `# BEGIN host registry` / `# END host registry` markers are missing"
        else lib.concatStringsSep "\n"
          (lib.take (begin + 1) lines ++ bootstrapHostLines ++ lib.drop end lines);
      # The ONE bootstrap artifact: activation publishes it, `nix build
      # .#bootstrap` shows it, and fresh-mac-vm.sh seeds its guest with it, so
      # the fresh-Mac proof always tests the file a switch publishes. The
      # checkout's own copy is run too -- README's `--auths` / `--status`,
      # `pending`, and the script's own `--switch` / `--rosetta` hints all name
      # ~/Github/system-config/scripts/bootstrap.sh -- so its block must not go
      # stale after a registry edit: checks.bootstrap-block fails until it is
      # the render, which makes the two files one (PR #214 review 2, M5).
      bootstrapBlockCurrent = bootstrapText == bootstrapSource;
      bootstrapFor = system: let pkgs = pkgsFor.${system}; in pkgs.writeTextFile {
        name = "bootstrap.sh";
        executable = true;
        text = bootstrapText;
        checkPhase = ''${pkgs.bash}/bin/bash -n "$target"'';
      };

      # ─── MCP registry (review F6) ───────────────────────────────────────────────
      # generate-mcp-config.sh runs from root activation under `set -e` and exits
      # 1 on a registry whose `servers` is not a list, aborting the activation
      # half-way. The host configurations depend on exactly that gate, so such a
      # registry fails the BUILD instead; the full schema
      # (checks/mcp-registry.nix) is `nix flake check`'s and CI's, so a schema
      # nit is caught there without ever blocking a switch.
      mcpRegistryFile = ./mcp-registry.json;
      # What each host GETS is checked: the shared file with that host's layers
      # folded in (sc.mcp.registry), so a server a layer adds is held to the
      # schema too. A host with no layer gets the shared file itself.
      mcpRegistryProblems = lib.unique (lib.concatMap (name: import ./checks/mcp-registry.nix {
        inherit lib;
        inherit (darwinConfigurations.${name}.config.sc.mcp) registry;
        hostNames = hosts;
        hostRoles = lib.mapAttrs (_: h: h.role) hostRegistry;
      }) hosts);
      mcpRegistryUsable = x: builtins.addErrorContext "while reading mcp-registry.json"
        (if builtins.isList ((builtins.fromJSON (builtins.readFile mcpRegistryFile)).servers or null)
         then x
         else throw "mcp-registry.json: `servers` is not a list; generate-mcp-config.sh would refuse it and abort the activation");

      # The one hardcoded Chrome version in the repo, byte-for-byte Safari 27's
      # own Develop > User Agent > "Google Chrome — macOS" entry. Every consumer
      # reads it from here (the extension's per-site spoof via build-app.sh, the
      # optional global `safari.userAgent` override, the chrome-ua-update agent)
      # so none of them can disagree on the string. Where it is APPLIED is
      # decided in hosts/common/safari.nix — read the reasoning there.
      #
      # THIS IS A FLOOR, NOT THE LIVE VALUE — do not hand-bump it as maintenance.
      # A pinned major drifts behind real Chrome by one release every ~4 weeks and
      # fails SILENTLY until a site serves "this browser version is no longer
      # supported" (observed 2026-08-31 at 144 against a stable of 153, hence that
      # bump). chrome-ua-update.sh resolves the current stable weekly and
      # safari-defaults.sh prefers that cache whenever its major is >= this one,
      # so the pin only has to be the no-network fallback and the thing a garbled
      # API answer cannot downgrade past. Raise it only to raise that floor
      # (159 since 2026-12-02, the stable major that day).
      # Only the MAJOR matters: Chrome's reduced UA zeroes the rest, and the
      # frozen "Mac OS X 10_15_7" is what real Chrome reports too.
      safariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/159.0.0.0 Safari/537.36";

      # ─── Nixpkgs (one instance per host system, shared by flake outputs +
      #     darwinConfigurations; pkgsAndroid below is the one exception, for the
      #     Android SDK only) ─────────────────────────────────────────────────────
      # `darwinSystem` honors `nixpkgs.pkgs` and skips its own `import nixpkgs`, so
      # `nix flake check` evaluates nixpkgs once per system instead of once per
      # host and output.
      # Takes no inputs since 2026-10-07: its two source builds, esmcp (an unused
      # MCP server) and pmd3 (pymobiledevice3, now PyPI wheels via
      # tools-update.sh), left with their flake inputs. Its one argument is the
      # owner's label prefix, which names the bundle it builds (issue #365).
      overlay = import ./overlays/default.nix { inherit (owner) labelPrefix; };

      nixpkgsConfig = {
        allowUnfree                = true;
        android_sdk.accept_license = true;
      } // (fleetArgs.nixpkgsConfig or { });

      # Without the overlay: nothing in it reaches androidenv, so an overlay
      # edit never forces a local SDK/NDK rebuild (see the input).
      pkgsAndroidFor = forAllSystems (system: import inputs.nixpkgs-android {
        inherit system;
        config = nixpkgsConfig;
      });

      pkgsFor = forAllSystems (system: import nixpkgs {
        inherit system;
        overlays = [ overlay ];
        config   = nixpkgsConfig;
      });

      # ─── Canonical paths (single source of truth) ───────────────────────────────
      # Every cloud path is derived HERE and threaded to every module through
      # specialArgs. Re-deriving one inside a module is a bug: the account name
      # and the which-cloud-holds-what split then exist twice and drift.
      #
      # One placement must not be "simplified": ageKey is always iCloud, because
      # the ciphertext lives beside flake.nix, so key and ciphertext sit behind
      # two different accounts — that separation IS the second security boundary.
      mkPaths = host: let
        userHome = "/Users/${host.user}";
        # A path under an account that is not declared is "" (2026-12-13:
        # workAccount and personalAccount are optional), never a mount named
        # for nobody.
        ifAccount = account: path: if account == "" then "" else path;
        cloud = cloudOf owner;
      in rec {
        inherit workAccount;
        icloud  = "${userHome}/Library/Mobile Documents/com~apple~CloudDocs";

        # THIS host's own account: hive, archive, artifacts. Never the first
        # GoogleDrive-* the shell happens to expand.
        driveAccount = host.claudeAccount;
        drive   = "${userHome}/Library/CloudStorage/GoogleDrive-${driveAccount}";
        myDrive = "${drive}/My Drive";

        # The work account, on whichever host we are. Same material, same
        # place, so a work path never follows a machine's personal identity.
        workDrive   = ifAccount workAccount "${userHome}/Library/CloudStorage/GoogleDrive-${workAccount}";
        workMyDrive = ifAccount workAccount "${workDrive}/My Drive";
        # And the personal account by name, on whichever host, declared in the
        # registry. Needed where a host acts for the OTHER account
        # (drive-viewer-deploy stores both accounts' viewer URLs from the personal Mac).
        # Only a host whose claudeAccount it is mounts it: on the work
        # Mac these paths name a Drive that is never there.
        inherit (host) personalAccount;
        personalMyDrive = ifAccount personalAccount "${userHome}/Library/CloudStorage/GoogleDrive-${personalAccount}/My Drive";

        # ONE FOLDER SCHEME, ONE SET OF NAMES, RENUMBERED PER ROOT (the owner's
        # decision, 2026-09-19). Every root carries the same folder NAMES,
        # numbered contiguously from [01], and [01] is that root's primary area:
        # the personal system (iCloud Documents/ and the personal Drive) is
        # [01] Personal, [02] Work, [03] Reference Docs, [04] QuickShare,
        # [05] Backups, [99] Archive; the WORK Drive holds no personal material,
        # so it starts at [01] Work and every later area moves down one
        # ([02] Reference Docs, [03] QuickShare, [04] Backups, [99] Archive).
        # Johnny.Decimal's "multiple systems" rule is exactly this: a second
        # system numbers from its own [01], and the NAMES are what carry across.
        # `workAreaFor` is that number for ANY account, so the one place it is
        # decided is here; `workArea` is this host's own Drive's.
        workAreaFor = account: if account == workAccount then "[01] Work" else "[02] Work";
        workArea = workAreaFor driveAccount;

        # Claude's own outputs, together under ONE area of this host's own
        # Drive: transcripts (nothing on an artifacts-only host), every
        # published Artifact (the ONLY copy since the iCloud twin was retired on
        # 2026-09-19) and the hive (a per-machine brain: the two machines'
        # brains must never meet in one account).
        #
        # WHICH area is the role's, and that is the 2026-09-20 change (the
        # owner asked for the personal Mac's to sit in the personal account, under
        # personal). In the WORK account they stay under [01] Work, where the
        # 2026-09-19 layout put them. In the PERSONAL account they are personal
        # material and belong under [01] Personal, at [08]-[10] -- the first
        # free numbers there, [01]-[07] and [98] being taken -- rather than
        # under that Drive's [02] Work, which is the work area of a personal
        # system and not this Mac's company work.
        #
        # `claudeFolders` is the ONE place those [NN] numbers are spelled: every
        # consumer takes paths.claudeArchive / .artifacts / .hive, or the
        # SC_ARCHIVE_DIR / SC_ARTIFACTS_DIR / SC_HIVE_DIR that
        # hosts/common/paths-env.nix renders from them. It is a FUNCTION of the
        # account because one Mac also composes the OTHER account's artifacts
        # path (the Drive HTML Viewer is deployed per account from one Mac, and
        # cloud-layout-migrate compares the two accounts' artifacts folders).
        # The retired spellings live in scripts/cloud-layout-migrate.sh alone.
        claudeFolders = account:
          if account == workAccount then {
            area      = workAreaFor account;   # the work Drive's own [01] Work
            archive   = "[03] Claude Conversations";
            artifacts = "[04] Artifacts & Reports";
            hive      = "[06] Claude Hive";
          } else if owner ? claudeFolder then {
            # One folder of the owner's choosing for all three (owner.nix
            # `claudeFolder`, 2026-12-27). Three numbers of [01] Personal were
            # taken by folders only this Drive has, so the ones iCloud has too
            # ran past [09] and the two trees could not be read side by side.
            # Their names stay: claude-hive, html-sidecars, the filing table
            # and the Drive viewer all know the three by name. Never the work
            # account's, whose Drive is not the owner's to rearrange.
            area      = owner.claudeFolder;
            archive   = "[01] Claude Conversations";
            artifacts = "[02] Artifacts & Reports";
            hive      = "[03] Claude Hive";
          } else {
            area      = "[01] Personal";
            archive   = "[08] Claude Conversations";
            artifacts = "[09] Artifacts & Reports";
            hive      = "[10] Claude Hive";
          };
        myWork        = "${myDrive}/${workArea}";
        # This host's own account's set, resolved once.
        claudeArea    = "${myDrive}/${(claudeFolders driveAccount).area}";
        claudeArchive = "${claudeArea}/${(claudeFolders driveAccount).archive}";
        artifacts     = "${claudeArea}/${(claudeFolders driveAccount).artifacts}";
        hive          = "${claudeArea}/${(claudeFolders driveAccount).hive}";
        # Each account's artifacts folder BY NAME, on whichever host: the two no
        # longer share one suffix under My Drive, so a consumer that needs the
        # other account's folder must take it from here rather than re-basing
        # this host's (scripts/drive-viewer-deploy.sh renders the viewer's
        # ROOT_PATH per account; scripts/cloud-layout-migrate.sh classifies the
        # retired iCloud twin against both).
        workArtifacts = ifAccount workAccount
          "${workMyDrive}/${(claudeFolders workAccount).area}/${(claudeFolders workAccount).artifacts}";
        personalArtifacts = ifAccount personalAccount
          "${personalMyDrive}/${(claudeFolders personalAccount).area}/${(claudeFolders personalAccount).artifacts}";
        # A plain LOCAL clone, same path on every host, with the private GitHub
        # repo as the canonical remote (2026-08-22). Cloud sync mangled a git
        # index once — never host the repo in a synced folder again. With
        # owner.nix cloud.config it is the iCloud folder instead, which is no
        # repository: plain files have no index to mangle (2026-12-26).
        systemRepo = "${userHome}/${settingsRel owner}";
        settingsFolder = settingsInCloud owner;
        secretsEnc = "${systemRepo}/secrets.env.age";
        # The age key and the SSH restore folder moved OFF the iCloud root into
        # the numbered tree's machine-owned area on 2026-09-19 (icloudSystem
        # below), so the iPhone's Files app shows the numbered tree first. The
        # placement rule is unchanged and load-bearing: the key stays in iCloud,
        # a DIFFERENT account from the GitHub-hosted ciphertext.
        ageKey     = "${icloudSystem}/age-key.txt";
        sshDir     = "${icloudSystem}/SSH";
        # Local-only credentials a fresh Mac cannot recreate (scripts/sync-
        # credentials.sh): flat, 0600 files. [90] System never reaches Drive.
        credentialsDir = "${icloudSystem}/Credentials";
        # Apple Notes is the current Master Plan. Keep the historical local Git
        # directory in weekly resilience bundles; retiring the Drive working
        # tree on 2026-10-16 does not discard its existing history.
        plansGitDir = "${userHome}/Github/plans.git";

        # Where fetch-installers.sh parks a download until install-apps.sh has
        # installed and deleted it: <cache>/{common,<host>}/<file>. LOCAL disk
        # since 2026-09-06 — in a cloud, Drive's FileProvider once silently wrote
        # a 0-byte copy of a 778 MB .dmg.
        installersCache = "${userHome}/.cache/system-config/installers";

        # The numbered filing tree, reconciled by script in every root. The PERSONAL tree
        # is iCloud's Documents/; the work one hangs off the work account on
        # every host, because that material is the company's. ONE capture folder
        # for stills and recordings, because macOS has a single capture location
        # for both.
        icloudDocs       = "${icloud}/Documents";
        # The MACHINE-OWNED area of the iCloud tree (2026-09-19). iCloud Drive's
        # ROOT is what the Files app shows on an iPhone, so everything this flake
        # kept there moved into Documents/: the age key, the SSH restore folder,
        # Certificates/ and Apps/. [90] sits deliberately outside the contiguous
        # [01]..[05] run and before [99] Archive -- it is not one of the human's
        # areas, and filing-system never files into it, renames it or reports it.
        # The folder is the owner's to place since 2026-12-26 (owner.nix
        # `cloud.system`); what is said above is why the default is where it is.
        icloudSystem     = "${icloud}/${cloud.system}";
        signingCertificates = "${icloudSystem}/Certificates";
        # Installers handed over through iCloud (owner.nix `cloud.apps`). An
        # app entry names its own file, so nothing here installs from it; it
        # is declared so an entry's `path` can start with $SC_CUSTOM_APPS_DIR
        # instead of spelling the folder, and so the one build this flake
        # writes there has a place.
        customApps       = "${icloud}/${cloud.apps}";
        safariExtensions = "${customApps}/Safari Extensions";
        # The resilience snapshots' iCloud home: a real folder inside the tree
        # rather than <iCloud>/Backups beside it (filing-system already counted
        # that root folder as the [05] area; now it IS the [05] area).
        icloudBackups    = "${icloudDocs}/[05] Backups";
        personalCaptures = "${icloudDocs}/[01] Personal/[05] Media & Chats/Screenshots";
        # Where bootstrap.sh is republished every switch, for a fresh Mac to find
        # before anything else exists (2026-09-19; <iCloud>/Configuration until
        # then, the one thing that folder still held).
        bootstrapCopy    = "${icloud}/${cloud.bootstrap}/bootstrap.sh";
        # The flake's own checkout as ONE file, with a readable snapshot in a
        # folder beside it (sc.features.flakeBundle, scripts/flake-publish.sh;
        # 2026-12-26). A flake kept without a git host has no other copy off
        # the Mac, and bootstrap.sh looks here when the owner file names no
        # remote. Named after the checkout so two flakes can share the folder.
        # In the machine's area, not beside bootstrap.sh where the first draft
        # put it: measured that day on a real tree, filing-system counted the
        # snapshot's 45 files and 15 folders as too deep for a filing area,
        # and icloud-drive-mirror copies [03] Reference Docs to Drive every
        # night, which would have taken the encrypted secrets file with it.
        flakeBundle      = "${icloudSystem}/Flake/${baseNameOf (settingsRel owner)}.bundle";
        # The work Mac's MDM enrollment profile, beside that copy: only a person
        # can approve a profile, so bootstrap and `pending` name it. bootstrap.sh
        # carries the file name too (it runs before the flake); a test pins both.
        mdmProfile       = "${icloud}/${cloud.bootstrap}/MDM Profile - enrollmentProfile.mobileconfig";
        # The Messages backup's dated copies and its readable export
        # (scripts/messages-backup.sh, 2026-09-20). It sits with the rest of the
        # personal conversation material -- `[05] Media & Chats` is where the
        # screenshots already go -- rather than in Backups, because what lands
        # here is a readable archive somebody opens, not a snapshot only a
        # restore reads.
        #
        # `[01] Personal` is spelled because the job is personal-role only
        # (`sc.features.messagesBackup`) and
        # the work Drive has no `[01] Personal` area at all -- filing-system is
        # forbidden to create one there. If it ever runs on the work role, this
        # has to be derived the way `quickShare` is.
        messagesBackup   = "${myDrive}/[01] Personal/[05] Media & Chats/Messages Backup";

        # ~/Desktop's cloud home ("every path must be a cloud one", 2026-09-01):
        # a SIBLING of the filing tree, where Apple's own Desktop & Documents
        # sync would put it. A working surface, so it stays out of the numbered
        # tree; filing-system.sh protects the name at both roots.
        # The QuickShare staging area, in the two roots anything pins or links:
        # this host's own Drive (whose number follows its system -- [03] on the
        # work Drive, [04] on the personal one) and, for the personal role, the
        # iCloud tree, which is always [04]. Declared here so no module spells a
        # number that the per-root renumbering can change under it.
        quickShare       = "${myDrive}/${if driveAccount == workAccount then "[03]" else "[04]"} QuickShare";
        icloudQuickShare = "${icloudDocs}/[04] QuickShare";

        icloudDesktop = "${icloud}/Desktop";
        driveDesktop  = "${myDrive}/Desktop";

        # ~/Downloads' cloud home (2026-09-05, the last local user path): this
        # host's OWN Drive on both hosts, so a download follows the machine's
        # identity rather than iCloud, which the iPhone's Safari already uses for
        # its own Downloads/. Also drive-offload's default destination.
        driveDownloads = "${myDrive}/Downloads";

        # The weekly snapshot of the git work no remote holds (issue #210,
        # scripts/git-wip-backup.sh): this host's own Drive's Backups area, whose
        # number follows its system like QuickShare's ([04] on the work Drive,
        # [05] on the personal one). The 2026-10-21 ops run used the work path.
        gitWip = "${myDrive}/${if driveAccount == workAccount then "[04]" else "[05]"} Backups/[01] Git WIP";

        # ios-setup (scripts/ios-setup.py, sc.features.iosSetup). Its manifest
        # names what a person has on their phone, so it lives in iCloud Drive
        # beside the certificates it signs with, never in this repository.
        # A device backup holds the keychain and every app's data: it goes to
        # this host's Drive only where that is not the work account's, and a
        # host on the work Drive gets no default (sc.iosSetup.backupDir sets one).
        iosSetup = "${icloudSystem}/iOS Setup";
        iosBackups = if driveAccount == workAccount then "" else "${myDrive}/[05] Backups/[02] iOS Devices";

        # The WORK account's work area is always [01]: it is that Drive's primary
        # area and its system numbers from there.
        workTree  = ifAccount workAccount "${workMyDrive}/[01] Work";
        captures  = ifAccount workAccount "${workTree}/[02] Screenshots & Recordings";
        sharedDrives = ifAccount workAccount "${workDrive}/Shared drives";
      };

      # ─── Host builder ───────────────────────────────────────────────────────────
      # `scriptsDir` is the whole scripts/ tree as ONE store path, not per-file
      # copies, so anything invoked from it can `source` siblings like
      # lib/secrets.sh; threaded like `paths` so no module rebuilds it from
      # relative-path hops.
      # The extracted side projects, each as ONE store path, threaded like
      # `scriptsDir` so no module reaches into `inputs` for them and the set of
      # them is named in one place. paths-env.nix renders these as SC_SRC_* for
      # the scripts that run outside any Nix call site (tools-update.sh).
      sideProjects = {
        usageMeter   = inputs.usage-meter;
        stayAwake    = inputs.stay-awake;
        claudeSafari = inputs.claude-for-safari;
      };

      mkSpecialArgs = host: let
        own = fleetSpecialArgs host;
        extra = fleetArgs.specialArgs or { };
        taken = lib.attrNames (lib.intersectAttrs own extra);
      in if taken != [ ] then
        throw "lib.mkFleet: specialArgs cannot carry ${lib.concatStringsSep ", " taken}, which fleet passes to every module itself; give yours another name"
      else extra // own;
      fleetSpecialArgs = host: {
        inherit inputs hosts hostRegistry owner safariUserAgent sideProjects reposFile;
        hostname    = host.name;
        username    = host.user;
        userHome    = "/Users/${host.user}";
        pkgsAndroid = pkgsAndroidFor.${host.system};
        bootstrapScript = bootstrapFor host.system;
        repoSource = manifestDirFor host.system;
        # True only for this flake's own call below: paths.systemRepo is then a
        # checkout of THIS repository, so a file of it can be linked there for
        # live edits (claude.nix, the theme). A flake built on this one keeps
        # its own repository at that path and gets a store copy instead.
        ownCheckout = fleetArgs.ownCheckout or false;
        scriptsDir = "${self}/scripts";
        # This host's own folder, in the caller's hostsDir when there is one.
        # It may not exist. A module that reads a per-host file takes it from
        # here, never from a path beside itself: that is fleet's tree, where a
        # flake built on this one has no folder (2026-12-26, the Claude skill
        # keep-list of such a host was silently not applied).
        hostDir = hostsDir + "/${host.name}";
        paths = mkPaths host;
      };

      # The directory the installer pipeline reads its manifests from (only
      # as `${repoSource}/app-sources.json`, with app-sources.custom.json and
      # hosts/*/app-sources.json beside it: scripts/lib/installers.sh). For
      # this flake's own hosts that is its own tree, unchanged. For a flake
      # built on it (template/starter/) the caller's manifests have to be
      # there too, or its hosts/<name>/app-sources.json is never read (r3
      # usability review, H9): so a directory of links, this flake's curated
      # list plus the caller's layer and per-host files.
      callerManifests = fleetArgs ? appSources || fleetArgs ? hostsDir;
      callerHostManifests = lib.filter (n: builtins.pathExists (hostsDir + "/${n}/app-sources.json"))
        (lib.attrNames (lib.filterAttrs (_: t: t == "directory")
          (if builtins.pathExists hostsDir then builtins.readDir hostsDir else { })));
      customLayer =
        if fleetArgs ? appSources && builtins.pathExists fleetArgs.appSources then fleetArgs.appSources
        else if builtins.pathExists ./app-sources.custom.json then ./app-sources.custom.json
        else null;
      manifestDirFor = system:
        if !callerManifests then "${self}"
        else "${pkgsFor.${system}.linkFarm "fleet-app-manifests" (
          [ { name = "app-sources.json"; path = ./app-sources.json; } ]
          ++ lib.optional (customLayer != null) { name = "app-sources.custom.json"; path = customLayer; }
          ++ map (n: { name = "hosts/${n}/app-sources.json"; path = hostsDir + "/${n}/app-sources.json"; })
            callerHostManifests)}";

      # A folder under hosts/ that no Mac in the registry is named for (2026-12-27).
      # Nothing reads it, and nothing said so: a starter whose registry key was
      # renamed and hosts/my-mac/ was not got fleet's shared modules and silently
      # none of its own choices. Said only to a Mac with no folder of its own: a
      # folder that others import is nobody's name either, and in order.
      strayHostDirs = lib.subtractLists (hosts ++ [ "common" "roles" "example" ])
        (lib.attrNames (lib.filterAttrs (_: t: t == "directory")
          (if builtins.pathExists hostsDir then builtins.readDir hostsDir else { })));

      # A host's own module when hosts/<name>/ has one, else the common one it
      # would import: the directory is for overrides, not for existing.
      hostModule = name: file:
        if builtins.pathExists (hostsDir + "/${name}/${file}") then hostsDir + "/${name}/${file}"
        else ./hosts/common/${file};

      mkHost = name: host: inputs.nix-darwin.lib.darwinSystem {
        specialArgs = mkSpecialArgs host;
        modules = [
          # Reuse the prebuilt pkgs — skips a redundant `import nixpkgs` per host.
          { nixpkgs.pkgs = pkgsFor.${host.system}; }

          # The role is registry data, so a host directory never restates it.
          { sc.role = host.role; }
          { warnings = lib.optional (strayHostDirs != [ ] && !(builtins.pathExists (hostsDir + "/${name}")))
              "${name} has no folder in hosts/, and no Mac in ${registryName} is named for ${lib.concatMapStringsSep ", " (n: "hosts/${n}/") strayHostDirs}. If that folder is this Mac's, rename it to hosts/${name}/; until then its settings are not read. If your own files import it, all is well"; }

          # Provenance — the rev in the system, so a generation can be
          # cross-referenced with git...
          { system.configurationRevision = rev; }
          # ...and in its NAME, because every generation used to be
          # "darwin-system-26.11.b4cccbd" and `--list-generations` could not tell
          # them apart (2026-09-07). "dirty" marks a switch from uncommitted work.
          ({ config, ... }: { system.darwinLabel = "${config.system.darwinVersion}-${shortRev}"; })

          # Determinate Nix daemon
          inputs.determinate.darwinModules.default

          # Host-specific module (imports common/, adds host-only overrides)
          (hostModule name "default.nix")
        ]
        # What the host's role turns on, when the user wrote a module for that
        # label: hosts/roles/<role>.nix, the caller's rolesDir first. A label
        # without one is only a label.
        ++ (if builtins.pathExists (rolesDir + "/${host.role}.nix") then [ (rolesDir + "/${host.role}.nix") ]
            else lib.optional (builtins.pathExists ./hosts/roles/${host.role}.nix) ./hosts/roles/${host.role}.nix)
        ++ [

          # Home-manager
          inputs.home-manager.darwinModules.home-manager
          {
            home-manager = {
              useGlobalPkgs       = true;
              useUserPackages     = true;
              backupFileExtension = "bak";
              # A second collision on a path that already has a .bak used to
              # abort the whole rebuild (the trap hosts/common/home/claude.nix
              # documents); overwriting the stale backup is the upstream fix.
              overwriteBackup     = true;
              extraSpecialArgs    = mkSpecialArgs host;
              users.${host.user}  = import (hostModule name "home.nix");
            };
          }
        ];
      };

      darwinConfigurations = lib.mapAttrs (name: host: mcpRegistryUsable (mkHost name host)) hostRegistry;

      # ─── The first switch's darwin-rebuild (apps.darwin-rebuild) ────────────────
      # darwin-rebuild, with a --option for every binary cache one of THIS
      # fleet's hosts declares (sc.cache.substituters; the first switch of a
      # fresh Mac runs as root, the one client its daemon trusts to add a
      # substituter, and before it no nix.conf names a cache). A host that
      # declares none adds none: since 2026-12-13 nothing trusts the flake
      # author's cache unless a host opted in. `FLEET_NO_CACHE=1` runs it
      # without even those (`sudo FLEET_NO_CACHE=1 nix run ...`). Nothing is
      # added while a key is the placeholder: Nix refuses every substitution
      # with a malformed trusted key, and `active` has dropped such entries.
      declaredCaches = lib.unique (lib.concatMap
        (name: darwinConfigurations.${name}.config.sc.cache.active) hosts);
      darwinRebuildProgram = system: let
        pkgs = pkgsFor.${system};
        dr = "${inputs.nix-darwin.packages.${system}.darwin-rebuild}/bin/darwin-rebuild";
        wrapped = pkgs.writeShellScript "darwin-rebuild" ''
          if [ -n "''${FLEET_NO_CACHE:-}" ]; then exec ${dr} "$@"; fi
          exec ${dr} "$@" --option extra-substituters ${lib.escapeShellArg (lib.concatMapStringsSep " " (c: c.url) declaredCaches)} --option extra-trusted-public-keys ${lib.escapeShellArg (lib.concatMapStringsSep " " (c: c.publicKey) declaredCaches)}
        '';
      in if declaredCaches == [ ] then dr else "${wrapped}";
      # What `nix run <flake>#darwin-rebuild` is, for the flake that calls
      # mkFleet (the starter merges it over this flake's own).
      apps = forAllSystems (system: {
        darwin-rebuild = { type = "app"; program = darwinRebuildProgram system; };
      });
    in {
      inherit darwinConfigurations hostRegistry forAllSystems pkgsFor
        bootstrapFor bootstrapUsers bootstrapHostLines bootstrapBlockCurrent mcpRegistryProblems
        apps;
    });

    fleet = mkFleet {
      registry = import ./hosts/registry.nix;
      owner = import ./hosts/owner.nix;
      ownCheckout = true;
    };
    inherit (fleet) hostRegistry forAllSystems pkgsFor
      bootstrapFor bootstrapUsers bootstrapHostLines bootstrapBlockCurrent mcpRegistryProblems;

    # The identity checks.public-tree looks for. The same file the script
    # evaluates on a Mac, so the two cannot list different words
    # (public-tree.json adds what the registry cannot know).
    publicTreeWords = import ./scripts/lib/public-tree-words.nix;

  in {
    # ─── Hosts ──────────────────────────────────────────────────────────────────
    inherit (fleet) darwinConfigurations;

    # ─── For another flake (issue #301) ─────────────────────────────────────────
    # The shared modules take this flake's specialArgs (`paths`, `owner`,
    # `scriptsDir`, `hostname`, ...), which only mkFleet computes, and they
    # read the `sc` options hosts/common/sc.nix declares. So they are used
    # through lib.mkFleet: a host's own default.nix and home.nix import
    # `default` for everything the two Macs here share, or pick slices (with
    # `sc` among them) for less. template/starter/ is such a flake.
    lib = { inherit mkFleet; };

    # What a Mac can choose, as plain data for a chooser (contract 1 of issue
    # #301, round 3): every sc.features toggle with its option description,
    # default, group, requirements, probe and caution, three presets, and the
    # shared apps sc.apps.skip can name. hosts/common/catalogue.nix.
    fleetCatalogue = import ./hosts/common/catalogue.nix {
      inherit lib;
      appSources = lib.importJSON ./app-sources.json;
    };

    # Each one a module ({ imports = [ <file> ]; }), not a bare path: the
    # flake schema `nix flake check` applies wants a function or an attrset.
    darwinModules = lib.mapAttrs (_: p: { imports = [ p ]; })
      ({ default = ./hosts/common/default.nix; }
      // lib.genAttrs [
        "activation" "android" "cache" "defaults" "finder-tree" "mcp-registry" "network"
        "nix-gc" "packages" "paths-env" "remote-shell" "safari" "sc"
        "selective-vpn" "shell" "sudo" "tailscale"
      ] (n: ./hosts/common/${n}.nix));

    # homeModules: the name the flake schema and home-manager itself use.
    homeModules = lib.mapAttrs (_: p: { imports = [ p ]; })
      ({ default = ./hosts/common/home.nix; }
      // lib.genAttrs [
        "activation" "agy" "claude" "claude-dev" "codex" "finder" "fleet" "git"
        "mail" "nix-conf" "remote-shell" "scripts" "services" "shell" "ssh"
        "terminal" "window-shortcuts"
      ] (n: ./hosts/common/home/${n}.nix));

    templates.default = {
      path = ./template/starter;
      description = "Your own Macs on this flake's modules: a registry, an owner file and one host";
    };

    # ─── Quality gates ──────────────────────────────────────────────────────────
    # `nix flake check` builds these — catches eval errors before darwin-rebuild.
    checks = forAllSystems (system: let pkgs = pkgsFor.${system}; in
      lib.mapAttrs (name: _: self.darwinConfigurations.${name}.system)
        (lib.filterAttrs (_: h: h.system == system) hostRegistry) // {
        # Static analysis, same tools as the devShell. These scripts run as
        # root from activation and do `rm -rf`, so shellcheck warnings are
        # defects, not advice: silence a genuine false positive with a
        # commented `# shellcheck disable=SCxxxx` at the site, never by
        # lowering this bar. `nix-check` runs it.
        lint = pkgs.runCommand "lint"
          { nativeBuildInputs = with pkgs; [ statix deadnix shellcheck ]; } ''
            cd ${self}
            statix check .
            deadnix --fail .
            # Every shell file in the tree, not one directory: the menubar,
            # Safari and morning-brief helpers were never linted (2026-09-07),
            # and a script moved into a subdirectory would silently drop out.
            find . -name '*.sh' -print0 | xargs -0 shellcheck -S warning
            # Common modules follow sc options (hosts/common/sc.nix); one that
            # compares `hostname` keeps a host list outside hosts/registry.nix.
            if grep -rnE '\bhostname *[!=]=|[!=]= *hostname\b' hosts/common \
                | grep -vE '^[^:]+:[0-9]+: *#'; then
              echo "hosts/common compares a hostname: read an sc option that the host or its role's module sets" >&2
              exit 1
            fi
            # Nor does one compare the role with a name: a role is the user's
            # own label (hosts/roles/<role>.nix says what it turns on).
            if grep -rnE '\brole *[!=]= *"|" *[!=]= *[A-Za-z.]*\brole\b' hosts/common \
                | grep -vE '^[^:]+:[0-9]+: *#'; then
              echo "hosts/common compares the role with a name: read an sc option the role's module sets" >&2
              exit 1
            fi
            touch $out
          '';

        # The part of this repository meant to be published names no host,
        # user, account or employer beyond what public-tree.baseline records,
        # and the baseline is exactly the tree (issue #301). The words are
        # rendered here because a build sandbox has no nix to ask.
        # A tree without public-tree.json is the public repository's: the
        # manifest lists a maintainer's private words, so it stays in their
        # fork, where this check and their pre-push hook
        # (scripts/public-tree-check.sh --tree ... --expect-zero) do the
        # comparing. Here there is nothing to compare with.
        public-tree = if !(builtins.pathExists ./public-tree.json)
          then pkgs.runCommand "public-tree-published" { } "touch $out"
          else pkgs.runCommand "public-tree" { nativeBuildInputs = [ pkgs.jq pkgs.perl ]; } ''
          bash ${self}/scripts/public-tree-check.sh --root ${self} \
            --words ${pkgs.writeText "public-tree-words" publicTreeWords}
          touch $out
        '';

        # Every script deployed to ~/.local/bin finds every lib file it
        # references, read from each host's BUILT home-manager-files: whether
        # an entry is linked or copied (and so where its `$_LIBDIR` points) is
        # decided there, not in the module text. Seven per-file lib entries
        # (#196) passed every other check while breaking the weekly
        # resilience-backup, four more launchd agents and the archive hook.
        # See checks/local-bin-libs.sh.
        local-bin-libs = pkgs.runCommand "local-bin-libs" { } ''
          bash ${./checks/local-bin-libs.sh} ${self}/scripts ${lib.concatStringsSep " "
            (lib.mapAttrsToList
              (name: h: "${name}=${self.darwinConfigurations.${name}.config.home-manager.users.${h.user}.home-files}")
              (lib.filterAttrs (_: h: h.system == system) hostRegistry))}
          touch $out
        '';

        # Every launchd agent is listed under its own name, not as "sh"
        # (hosts/common/home/launchd-names.nix).
        launchd-names = import ./checks/launchd-names.nix {
          inherit pkgs;
          inherit (inputs) home-manager;
          scriptsDir = "${self}/scripts";
        };

        # The checkout's bootstrap.sh host block is the render (see
        # bootstrapBlockCurrent). Fails at evaluation like mcp-registry, so
        # CI's Linux job reports it too, with the lines to paste.
        # With several users there is no render to compare against (the
        # script checks ONE short name); that is the registry's own choice,
        # and sc.features.bootstrapCopy is what makes it an error.
        bootstrap-block =
          if lib.length bootstrapUsers != 1 then
            lib.warn "bootstrap-block: the hosts declare ${toString (lib.length bootstrapUsers)} different users, so scripts/bootstrap.sh's host block is not compared"
              (pkgs.runCommand "bootstrap-block" { } "touch $out")
          else if bootstrapBlockCurrent then pkgs.runCommand "bootstrap-block" { } "touch $out"
          else throw (lib.concatStringsSep "\n" ([
            "scripts/bootstrap.sh: its host block is not hosts/registry.nix's, and README, `pending` and"
            "its own hints run that copy. Replace the lines between `# BEGIN host registry` and"
            "`# END host registry` with:"
          ] ++ bootstrapHostLines));

        # Fails at evaluation, so evaluating its drvPath on any system (CI's
        # Linux job) reports it; the derivation only gives the check a name.
        mcp-registry =
          if mcpRegistryProblems == [ ] then pkgs.runCommand "mcp-registry" { } "touch $out"
          else throw ("the MCP registry (mcp-registry.json with each host's layers folded in, so servers[N] counts a layer's servers too):\n  " + lib.concatStringsSep "\n  " mcpRegistryProblems);
      });

    # ─── Packages ───────────────────────────────────────────────────────────────
    # `nix build .#<name>` for the custom builds in overlays/.
    packages = forAllSystems (system: let pkgs = pkgsFor.${system}; in {
      # `nix run .#tart` for the fresh-Mac VM proof (scripts/fresh-mac-vm.sh).
      # Exposed here rather than installed on either host: the harness is the
      # only caller, it runs a few times a year, and tart is unfree-licensed —
      # going through THIS flake's `pkgs` means the accept is `nixpkgsConfig`'s
      # `allowUnfree` above, not an `--impure` NIXPKGS_ALLOW_UNFREE in the
      # caller's environment, and the version is whatever flake.lock pins
      # (2.36.0 at the time this landed) rather than a floating nixpkgs.
      inherit (pkgs) tart;
      # `nix build .#bootstrap` -- the fresh-Mac bootstrapper exactly as every
      # switch publishes it to iCloud, host list rendered from the registry.
      bootstrap = bootstrapFor system;
    });

    # ─── Tooling ────────────────────────────────────────────────────────────────
    formatter = forAllSystems (system: pkgsFor.${system}.nixfmt);

    # For the very first switch of a fresh Mac (scripts/bootstrap.sh): the
    # nix-darwin revision flake.lock pins. It used to `nix run
    # github:nix-darwin/...`, a floating HEAD that could differ from the
    # modules the lock builds.
    #
    # It also names the binary caches this flake's own hosts declare
    # (sc.cache.substituters; mkFleet's `apps`) with --option, which
    # darwin-rebuild passes to its `nix build`: the first switch of a starter
    # flake runs as root (`sudo nix run <fleet>#darwin-rebuild -- switch`),
    # the one client a fresh Mac's daemon trusts to add a substituter, and
    # before that switch no nix.conf names a cache. A flake built on this one
    # gets the same from its own mkFleet result's `apps`, which names ITS
    # hosts' caches and so never the author's unless one of them opted in
    # (the starter's flake.nix merges the two).
    #
    # FLEET_NO_CACHE=1 runs it without any: a host that sets
    # sc.cache.substituters = [ ] has declined the cache, and this command line
    # is the one place that would otherwise trust it anyway (a newcomer's
    # review of the public tree, 2026-12-12).
    apps = forAllSystems (system: let
      pkgs = pkgsFor.${system};
    in {
      inherit (fleet.apps.${system}) darwin-rebuild;
      # `nix run <fleet>#init`: choose what a Mac gets and write it into a
      # flake of your own (scripts/fleet-init.sh). It brings its own jq and
      # git, because a fresh Mac may have neither yet, and the catalogue of
      # THIS revision when the flake has one, so the menu and the modules the
      # new flake builds cannot disagree.
      init = {
        type = "app";
        program = "${pkgs.writeShellScript "fleet-init" ''
          export PATH=${lib.makeBinPath [ pkgs.jq pkgs.git ]}:$PATH
          ${lib.optionalString (self ? fleetCatalogue)
            "export FLEET_INIT_CATALOGUE=${pkgs.writeText "fleet-catalogue.json" (builtins.toJSON self.fleetCatalogue)}"}
          exec /bin/bash ${self}/scripts/fleet-init.sh "$@"
        ''}";
      };
    });

    devShells = forAllSystems (system: let pkgs = pkgsFor.${system}; in {
      default = pkgs.mkShellNoCC {
        name = "system-config";
        # nvd diffs two system closures (what a switch actually changed);
        # nix-tree explains why a path is in one. tart + sshpass are the
        # fresh-Mac VM proof's two tools: tart runs the guest, sshpass performs
        # the ONE password login that installs the harness's key into it (tart
        # has no `ssh` subcommand — verified against 2.36.0 — and a from-IPSW
        # guest has no Tart Guest Agent, so plain ssh is the only way in).
        packages = with pkgs; [ nixfmt nil statix deadnix age shellcheck nvd nix-tree tart sshpass ];
      };
    });

    # Schemas drive `nix flake show` (Determinate CLI extension).
    schemas = inputs.flake-schemas.schemas;
  };
}
