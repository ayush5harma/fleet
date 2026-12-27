{ pkgs, lib, config, username, hostname, userHome, owner, ... }: {
  imports = [
    ./activation.nix   # Imperative setup that needs ROOT or the terminal's FDA (the user-context half is home/activation.nix)
    ./android.nix      # Android SDK/NDK/platform-tools (all hosts; emulator opt-in)
    ./cache.nix        # sc.cache: the binary caches substituted from, and pushing this Mac's builds to one
    ./defaults.nix     # macOS system preferences (system.defaults)
    ./finder-tree.nix  # ~/Documents + ~/Desktop into the cloud filing tree, sidebar pins
    ./network.nix      # TCP buffer-ceiling tuning (RunAtLoad sysctl daemon)
    ./nix-gc.nix       # Store GC as root: the daily sweep (retires generations) and the low-disk check
    ./mcp-registry.nix # sc.mcp: the shared MCP registry with this host's layers folded in, as a value and as a file
    ./packages.nix     # System packages (grouped by category)
    ./paths-env.nix    # /etc/system-config/paths.env — resolved cloud paths for scripts
    ./remote-shell.nix # Remote Login + hardened sshd + the firewall hole mosh needs (the phone -> tmux route)
    ./safari.nix       # Safari: honest-UA default (per-site spoof lives in the extension), Develop menu, remote automation
    ./sc.nix           # sc.role (the user's own label) and the feature toggles a role's module sets
    ./tailscale.nix    # Personal Tailscale mesh (tailscaled root daemon); off unless sc.features.tailscale
    ./selective-vpn.nix # Listed apps and sites through NordVPN (sing-box root daemon); off unless a host enables it
    ./shell.nix        # Shell aliases, environment variables, systemPath
    ./sudo.nix         # sudo_local (Watch, Touch ID, password) and the session-grant reaper
  ];

  # ── Toggles that need another toggle ──────────────────────────────────────────
  # catalogue.nix says per feature what it `requires`; the chooser
  # (scripts/fleet-init.sh) turns those on with it, and this is the same rule
  # for a hand-written host (2026-12-13): `skillPacks` or `claudeHive` without
  # `claudeCode` evaluated, and gave a half-working Mac.
  assertions = let
    inherit ((import ./catalogue.nix { inherit lib; appSources = { }; })) features;
    on = name: config.sc.features.${name};
  in lib.concatMap (name: map (req: {
    assertion = !(on name) || on req;
    message = "sc.features.${name} is on but sc.features.${req}, which it needs, is off: turn ${req} on too, or ${name} off (hosts/common/catalogue.nix lists what each toggle requires)";
  }) features.${name}.requires) (lib.attrNames features);

  # A warning, not a failed assertion (2026-12-20): the catalogue's
  # `everything` preset turns the mirror on, and a new owner's file declares
  # no work account, so as an assertion this stopped that preset's first
  # switch from evaluating. The mirror compares the Drive it writes to with
  # the declared work account (scripts/icloud-drive-mirror.sh) and refuses
  # every run when none is declared; this says so at build time.
  warnings = lib.optional (config.sc.features.icloudMirror && owner.workAccount == "")
    "sc.features.icloudMirror is on but the owner file (owner.nix) declares no workAccount: the mirror's daily run will refuse without the work account it must never write into. Declare `workAccount` in the owner file, or turn icloudMirror off";

  # ── Nix ───────────────────────────────────────────────────────────────────────
  # `nixpkgs.config` is set at the flake level (flake.nix:nixpkgsConfig) because
  # we pass a prebuilt `pkgs` via `nixpkgs.pkgs`; nix-darwin asserts those two
  # can't both be configured here. The daemon is Determinate's — disable
  # nix-darwin's own nix module (which also makes `nix.settings.*` inert).
  nix.enable = false;

  # Daemon-side knobs, written by Determinate into /etc/nix/nix.custom.conf: the
  # daemon reads that, NOT ~/.config/nix/nix.conf, so store-mutating and
  # substitution settings must live here — putting one in the user conf is a
  # silent no-op. See CLAUDE.md, "Two `nix.conf` files, different readers".
  determinateNix.customSettings = {
    # The primary user is NOT a trusted user of the daemon unless
    # sc.features.nixTrustedUser says so (a security review of the public
    # tree, 2026-12-12). Until then it was one on every Mac, for the sake of
    # the settings its ~/.config/nix/nix.conf carried; Nix's manual calls that
    # "essentially equivalent to giving that user root access": a trusted
    # client may hand the daemon a post-build-hook, which the daemon runs as
    # root, with no prompt and no sudo. Everything the flake itself needs is
    # daemon-side now (the lines below and cache.nix), so nothing here depends
    # on the trust.
    trusted-users = [ "root" ] ++ lib.optional config.sc.features.nixTrustedUser username;

    # Were in the user's nix.conf (home/nix-conf.nix) and reached the daemon
    # only as a trusted user's overrides: an untrusted client's are dropped
    # without a word. Substituters and their keys are in cache.nix.
    # 256 MiB download buffer saturates gigabit on large nars (Ruby, MySQL).
    download-buffer-size = lib.mkOverride 900 268435456;
    # More parallel substituter connections.
    http-connections = lib.mkOverride 900 50;
    # Fail fast on dead substituters instead of hanging.
    connect-timeout = lib.mkOverride 900 5;
    stalled-download-timeout = lib.mkOverride 900 30;
    # If a substituter advertises a path but the download fails, build it
    # locally instead of aborting the whole rebuild. With connect-timeout=5 a
    # dead cache fails fast; fallback turns that failure into a local build
    # rather than a failed nix-switch you have to re-run. Never slower on the
    # happy path (only consulted after substitution already failed).
    fallback = lib.mkOverride 900 true;
    # Upstream's default (#207): Determinate turns it on for FlakeHub Cache,
    # which this fleet does not substitute from, so allowSubstitutes = false
    # derivations only cost lookups that all miss. Narinfo lookups for a new
    # rev's ~17 missing paths: 5.85 s -> 3.52 s (this) -> 2.41 s (+ devenv gone,
    # personal role).
    always-allow-substitutes = lib.mkOverride 900 false;

    # NOTE: do NOT set `narinfo-cache-negative-ttl = 0` (the Confluence guide's
    # original recommendation). This flake has many overlays / vendored sources
    # that no public substituter caches, and TTL=0 forces an HTTP HEAD against
    # every configured substituter for every uncached path on every eval —
    # measured 1m45s cold eval vs 7s with the default 3600s TTL. The default
    # is fine here.

    # The daemon's synchronous auto-GC stays OFF (2026-10-07). It was on at
    # min-free 10 GiB / max-free 25 GiB, and with the disk under 10 GiB any
    # client that adds to the store (a flake fetch, direnv, nix develop) could
    # deadlock with it: the client blocked in RemoteStore::addToStore writing a
    # tarball to its worker, the worker's main thread sat in
    # LocalStore::autoGC(sync) waiting for the GC, and the GC thread sat in
    # TunnelLogger::log writing "deleting ..." lines to that same client, which
    # was not reading -- all three at 0% CPU for good (sampled on the work Mac;
    # `nix flake update` hung indefinitely, `nix eval` took 3m44s, against
    # 25.6 s and 7.65 s with min-free 0). Explicit rather than omitted, so a
    # changed upstream default cannot quietly turn it back on; max-free is read
    # only by that auto-GC, so it goes. The floor and target now live in
    # scripts/lib/nix-gc.sh, enforced by nix-switch before an update and by the
    # root low-disk check in nix-gc.nix, each a GC client reading its own log.
    min-free = 0;

    # Keep build deps so `nix develop` / direnv re-entry is fully incremental.
    # These MUST be daemon-side: from the user's nix.conf they reach the daemon
    # only as a trusted-user override from a client running as that user, and
    # the scheduled sweep is a ROOT daemon (nix-gc.nix): Nix refuses a $HOME it
    # does not own ("$HOME is not owned by you, falling back to the one defined
    # in the 'passwd' file") and reads /var/root/.config/nix/nix.conf, which
    # does not exist — so every Sun/Wed sweep ran with keep-outputs OFF and
    # rebuilt every devShell. Same for the `nix-gc` alias (sudo -H).
    keep-outputs = true;
    keep-derivations = true;

    # More concurrent substitutions speeds first-time setup of many ~/Github
    # flake devShells (Determinate's default is 16); max-jobs/cores/eval-cores
    # already default to all-cores there.
    max-substitution-jobs = 32;
  };

  # nixosOptionsDoc is an empty stub in overlays/default.nix (silences an
  # upstream warning), so disable the consumers that would realize those empty
  # payloads — but force-keep man pages so `man <cmd>` works for Nix tools.
  documentation = {
    doc.enable  = lib.mkOverride 900 false;
    man.enable  = lib.mkOverride 900 false;
    info.enable = lib.mkOverride 900 false;
  };
  programs = {
    man.enable  = lib.mkForce true;
    info.enable = lib.mkForce true;
    zsh.enable  = true;   # default user shell (users.users.* below)
  };

  # ── System ────────────────────────────────────────────────────────────────────
  # 900, under a plain value: a Mac that already runs nix-darwin keeps the version it started
  # with, and two plain values stopped its evaluation (2026-12-27).
  system.stateVersion = lib.mkOverride 900 5;
  system.primaryUser  = username;
  networking.hostName = hostname;
  time.timeZone       = lib.mkOverride 900 owner.timeZone;   # macOS requires the legacy tz identifier

  # ── Users ─────────────────────────────────────────────────────────────────────
  users.users.${username} = {
    home  = userHome;
    shell = pkgs.zsh;   # programs.zsh.enable is set in the Nix section above
  };

  # ── Security ──────────────────────────────────────────────────────────────────
  # sudo_local (Apple Watch, then Touch ID, then the password) and the reaper
  # for Claude's session sudo grant live in ./sudo.nix.
  #
  # Stay Awake's one-click toggle (2026-09-07; the app is the `stay-awake`
  # flake input since 2026-09-12, its sudoers/stay-awake.example is this
  # rule, and the flake writes /etc/sudoers.d -- the one runtime writer is
  # Claude's dated session grant, reaped by ./sudo.nix). `pmset -a
  # disablesleep` is the only thing that stops clamshell sleep and it needs
  # root; a click that pops the administrator-password dialog is not a toggle.
  # sudo matches the arguments verbatim, so ONLY these two command lines are
  # password-free; the app runs `sudo -n` and falls back to the dialog while
  # the rule is absent (a Mac before its first switch of this generation).
  security.sudo.extraConfig = lib.mkIf config.sc.features.menubarApps ''
    ${username} ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0
  '';

  # ── Fonts ─────────────────────────────────────────────────────────────────────
  # One family only: Terminal.app (the Warp Dark profile) renders JetBrainsMono NF
  # exclusively (fira-code and source-code-pro were cut 2026-08-22 — no consumer).
  fonts.packages = lib.mkIf config.sc.features.terminalProfile [ pkgs.nerd-fonts.jetbrains-mono ];
}
