# Zsh, aliases, and the interactive-shell toolbelt (fzf/zoxide/direnv).
#
# The alias set is defined as a Nix attrset in the `let` below; the `aliases`
# helper renders its listing from what zsh is given (this set and any a
# host's own module adds) — one source of truth, no drift between what is
# installed and what is listed.
{ config, pkgs, lib, userHome, hostname, paths, repoSource, scriptsDir, safariUserAgent, osConfig, ... }: let
  inherit (paths) hive systemRepo installersCache;

  # sc.fleet.enable (hosts/common/sc.nix): the identity aliases below are the
  # launcher with `--login` while the fleet routing feature is on, and what they
  # were before it while it is off. `--login` is claude-launch's own flag; with
  # `auto` the router (scripts/lib/fleet-ask.sh) picks the login and a launch it
  # cannot get an answer for is the personal one, which is what bare `claude`
  # always meant.
  fleetOn = osConfig.sc.fleet.enable;

  # sc.features.claudeRouter: the aliases that put claude-launch in front of
  # the `claude` binary. Off, `claude` is Anthropic's own command, unwrapped.
  routerOn = osConfig.sc.features.claudeCode && osConfig.sc.features.claudeRouter;
  installerAliases = [ "update-apps" "install-apps" "xcode-signin" ];
  routerAliases = [ "claude" "claude-personal" "claude-extended" "claude-remote" "claude-headless" ];

  # ~/.config/tmux/tmux.conf is written only when a toggle here makes tmux the
  # owner's session layer: the Terminal hook, or the phone route's login agent
  # (home/remote-shell.nix), whose server relies on `exit-empty off`.
  tmuxConf = osConfig.sc.features.terminalTmux || osConfig.sc.features.remoteShell;

  # ── Shell aliases ───────────────────────────────────────────────────────────
  # 900: a host's own alias of the same name wins (2026-12-27).
  shellAliases = lib.mapAttrs (_: lib.mkOverride 900) (lib.filterAttrs (name: _:
    (routerOn || !(lib.elem name routerAliases))
    && (osConfig.sc.features.appInstallers || !(lib.elem name installerAliases))) ({
    # Nix lifecycle. `nix-switch` is a deployed script (scripts/nix-switch.sh,
    # 2026-09-07): flake update + Determinate Nix upgrade, build as the user,
    # the /etc preflight and the switch as root (one password, or the macOS
    # administrator dialog when there is no terminal), tools-update, then the
    # closure diff. `system-update` is the same thing under its older name.
    system-update = "nix-switch";
    # Not `nix-build`, which it was until 2026-12-27: that hid Nix's own command.
    darwin-build = "darwin-rebuild build --flake .";
    # `nix-check` was an alias here until 2026-12-26 (`nix flake check
    # --no-build`, then the lint and public-tree checks built). It is now
    # scripts/nix-check.sh, deployed by ./scripts.nix, because in a flake of
    # one's own those two checks do not exist and `nix flake check` evaluates
    # no host: an alias could not tell the two layouts apart.
    nix-fmt     = "nix fmt";
    nix-update  = "nix flake update";
    # GC as root so old *system* (darwin) generations — the real disk hog,
    # root-owned under /nix/var/nix/profiles/system — are collected too, not
    # just the user profile's. Then dedupe the surviving store via the daemon.
    nix-gc      = "sudo -H nix-collect-garbage -d && nix store optimise";

    # CLI tools installed outside Nix (see scripts/tools-update.sh).
    # SAFARI_USER_AGENT = the flake's Chrome-UA pin, inherited down to
    # build-app.sh as the floor for the extension's generated ua-chrome.js —
    # same threading as the activation.nix call site.
    tools-update = "SAFARI_USER_AGENT=${lib.escapeShellArg safariUserAgent} bash ${scriptsDir}/tools-update.sh ${hostname}";
    # The iOS build of Claude for Safari, run the ONLY way it can be run from a
    # pinned input: out of a writable copy. `build-ios.sh` stages `app-ios/` and
    # `dist/ios/` INSIDE its own source tree, and that tree is a read-only Nix
    # store path -- so the documented `bash "$SC_SRC_CLAUDE_SAFARI"/build-ios.sh`
    # could never have worked. This does the same workdir hop tools-update does
    # for every side-project build (scripts/lib/src.sh), then runs it there; the
    # signing story is unchanged.
    safari-ios-build = "SAFARI_USER_AGENT=${lib.escapeShellArg safariUserAgent} bash ${scriptsDir}/claude-safari-ios-export.sh --force";

    # Refresh app installers to the latest upstream builds NOW; the weekly
    # installer-refresh agent does the same unattended (Saturday, staggered by
    # host so the two Macs do not download the same multi-GB bytes before the
    # stamp has synced). This one also walks `manual` entries interactively,
    # which no unattended path can.
    update-apps = "bash ${scriptsDir}/fetch-installers.sh \"${repoSource}/app-sources.json\" \"${installersCache}\"";

    # Separate from update-apps because it is interactive by nature: xcodes
    # 1.6.2 has no XCODES_USERNAME/XCODES_PASSWORD, so its own "Apple ID:"
    # prompt is the only way to establish a session, and every unattended path
    # runs with stdin closed so it can never block there. `--reset` forces a
    # fresh prompt when the stored account is wrong. Alias only, no
    # ~/.local/bin copy: the script needs these two paths, and a bare argless
    # binary on PATH is just a trap.
    xcode-signin = "bash ${scriptsDir}/xcode-signin.sh \"${repoSource}/app-sources.json\" \"${installersCache}\"";

    # Misc
    install-apps  = "bash ${scriptsDir}/install-apps.sh --manifest \"${repoSource}/app-sources.json\" --host ${hostname} \"${installersCache}\"";
    # Pass the hostname and the role explicitly (same as tools-update below).
    # Without the name the script falls back to `scutil --get LocalHostName`,
    # which macOS renames on a Bonjour collision ("<name>-2"), and a server
    # pinned to one host would silently vanish from every generated config
    # until the next correct run. The role is what a server with a `role`
    # gate is declared for (none ships one: a role's servers are its layer).
    mcp-refresh   = "generate-mcp-config ${hostname} ${osConfig.sc.role} ${osConfig.sc.mcp.registryFile}";
    # What still needs a human on this machine (also printed by every switch).
    pending       = "pending-setup";
    gcloud-setup  = "gcloud init && gcloud auth application-default login";
    scrcpy        = "scrcpy --render-driver=metal";

    # ── Two Claude Code identities ──────────────────────────────────────────
    # claudeLoginAliases below has the three names. Two things are
    # load-bearing HERE. The extended login is selected by UNSETTING
    # CLAUDE_CONFIG_DIR, never by pointing it at ~/.claude: setting it
    # explicitly, even to exactly the default path, selects a hash-suffixed
    # Keychain item and reports logged out. So no alias sets or exports the
    # variable for `extended`: `claude-launch --login extended` unsets it
    # itself, and the fleet-off form is `env -u`. And an assignment PREFIX
    # EXPORTS CLAUDE_CONFIG_DIR into the process, so everything a session
    # spawns -- the archive-conversation SessionEnd hook and its nested
    # `claude -p` titling call included -- inherits whichever profile started
    # the session, while a script or launchd job gets the default one;
    # `--login personal` does the same export from inside the launcher.
    #
    # Every alias goes through claude-launch (2026-09-07), which adds `-n <name>`
    # from the prompt or repo@branch when the caller named nothing.
    #
    # Whose privacy grants a session uses. In a plain window an interactive
    # session inherits the TERMINAL's grants (measured 2026-09-07). Inside
    # tmux it answered to the tmux binary in the store (measured 2026-12-10),
    # so there claude-launch starts the bundle as its own responsible process
    # (sc_claude_disclaim in scripts/lib/claude-bin.sh). claude-headless is
    # the bundle path for a caller that execs it directly: a launch with no
    # terminal ancestor is its own responsible process already, and by this
    # path TCC sees the bundle id rather than a versioned path. Typed in a
    # pane it is NOT disclaimed; `claude` is the way to start a session there.
    # `--refresh` since 2026-09-20 (PR review): a bare `path` answers with
    # Anthropic's bundle as it stands, and one still hardlinked to the build
    # the updater replaced would run an OLDER Claude Code, silently. One
    # process does both halves.
    claude-headless = "\"$(claude-tcc path --refresh)\"";
    # Apple Notes holds the Master Plan since 2026-10-16.
    plans          = "open -a Notes";

    # Instant "why is my Mac sluggish": disk, memory pressure, swap, top CPU
    # and grouped-by-app memory. Read-only, sub-second, no Claude session.
    health          = "health-snapshot";

    # Attach-or-create the shared "main" tmux session. This is the session-
    # sharing story: Terminal.app runs `tm` locally, the iPhone (an SSH client over NetBird,
    # ssh or mosh) runs the same command, and both ends drive one live session.
    # See ~/.config/tmux/tmux.conf (deployed below when terminalTmux or
    # remoteShell is on).
    # Inside tmux (a Terminal window that opened into a session of its own,
    # sc.features.terminalTmux) `new -A` would nest, so there it makes `main`
    # if it is missing and switches this client to it. The target is quoted:
    # unquoted, zsh reads `=main` as a command to look up and drops the line.
    tm = "{ command -v tmux-gui-server >/dev/null && tmux-gui-server; }; if [ -n \"$TMUX\" ]; then tmux has-session -t \"=main\" 2>/dev/null || tmux new-session -d -s main; tmux switch-client -t \"=main\"; else tmux new -A -s main; fi";

    # ── From the phone (2026-09-20) ────────────────────────────────────────
    # Claude Code needs no terminal at all: Remote Control keeps the session
    # running on this Mac and mirrors it into the Claude iOS app.
    # `claude-remote` reattaches when this directory was worked in within the
    # last four hours and otherwise starts one named the way claude-launch
    # names every other session. Codex has no such route on this fleet -- the
    # ChatGPT app pairs with the Codex MAC APP, not a CLI session in tmux, and
    # Codex is deliberately not installed here -- so `codex-remote` says so
    # and points at SSH or mosh into tmux.
    # The personal identity, exported into the process for the same reason the
    # `claude` alias exports it: claude-launch's recency check reads that same
    # variable to find this directory's transcripts. With the fleet on the
    # launcher does the export (`--login` on a --remote only maps the login and
    # asks the router nothing); `claude-extended --remote` is the other one.
    claude-remote = if fleetOn then "claude-launch --login personal --remote"
      else "CLAUDE_CONFIG_DIR=\"${userHome}/.claude-personal\" claude-launch --remote";
    codex-remote  = "codex-session --remote";

    # The owner's side of an agent's dedicated Safari run (agent-screen, on
    # PATH from ~/.local/bin): take the agent window onto this display and
    # hand it back, list the runs, watch one. Arguments pass through
    # (`agent-attach --session <id>`); with several runs, attach and peek
    # pick the one waiting on the owner and detach the attached one.
    agent-attach = "agent-screen attach";
    agent-detach = "agent-screen detach";
    agent-list   = "agent-screen status";
    agent-peek   = "agent-screen peek";

    # NOTE: `claude-tab` has no alias — it is on PATH from ~/.local/bin like
    # the other tools there.

    # Jump to this host's claude-hive: its own Drive's [01] Work/[06] Claude
    # Hive on the work role, [01] Personal/[10] Claude Hive on the personal
    # one since 2026-09-20 (cd-config went with the Configuration folder).
    # The path is `paths.hive`, so this alias follows the move by itself.
    cd-hive          = "cd \"${hive}\"";
    # Jump straight to the nix-darwin flake repo (repoDir in owner.nix)
    cd-system-config = "cd \"${systemRepo}\"";
  } // claudeLoginAliases // agyAliases));
  # The Claude identities: `claude` lets the router pick the login, and
  # `claude-personal` / `claude-extended` name one. With the fleet feature off
  # they are the two aliases that existed before it (no claude-personal then).
  claudeLoginAliases = if fleetOn then {
    claude          = "claude-launch --login auto";
    claude-personal = "claude-launch --login personal";
    claude-extended = "claude-launch --login extended";
  } else {
    claude          = "CLAUDE_CONFIG_DIR=\"${userHome}/.claude-personal\" claude-launch";
    claude-extended = "env -u CLAUDE_CONFIG_DIR claude-launch";
  };

  # One alias per declared agy account (sc.agy.accounts): `agy-<name>` is agy
  # started as that account (scripts/agy-profile.sh). Declared in the option,
  # so another account is one line in the personal host's default.nix and nothing
  # else; empty on a host that declares no agy account.
  agyAliases = lib.optionalAttrs fleetOn (lib.listToAttrs (map
    (a: lib.nameValuePair "agy-${a.name}" "agy-profile run ${a.name} --")
    osConfig.sc.agy.accounts));

  # Helper *functions* live in programs.zsh.initContent (below); they aren't
  # aliases, so the `aliases` helper lists them from here. Keep in sync.
  helperFns = {
    aliases         = "list every alias and helper this flake defines (this command)";
    "nix-switch"    = "update inputs + Determinate Nix, build, switch, refresh CLI tools, commit the relocked flake.lock, show what moved (--no-update: rebuild what flake.lock pins, no update or sync step, while activation still installs declared apps and refreshes stale tools; --dry-run: print every step's decision and stop; --gui-auth: root via the macOS dialog)";
    mkcd            = "mkdir -p <dir>, then cd into it";
  };

  # name<TAB>value table, aligned at runtime by `column -t` in the aliases fn.
  # One row per entry, one tab per row: the listing is read with a tab as the
  # separator, and since the alias table takes every alias zsh is given, a
  # value from another module may hold a tab or a newline of its own.
  toTSV = set: lib.concatStringsSep "\n" (lib.mapAttrsToList
    (n: v: "${n}\t${lib.replaceStrings [ "\n" "\t" ] [ " " " " ] v}") set) + "\n";
in {
  # A warning, not an assertion: an owner of their own Terminal profile may
  # have Option as Meta already, and the hook works without it. What goes
  # silently inert are the Option-key splits and pane keys (tmux-keys.conf)
  # when Terminal sends Option as a composing key, its default. Here, beside
  # the hook that consumes the toggle; home-manager passes it up to the
  # system build's warnings.
  warnings = lib.optional (osConfig.sc.features.terminalTmux && !osConfig.sc.features.terminalProfile)
    "sc.features.terminalTmux is on but sc.features.terminalProfile is off: every Option-key tmux binding (splits, panes, windows) will do nothing unless Terminal sends Option as Meta. Either turn on sc.features.terminalProfile (the flake's Terminal profile sets it), or enable \"Use Option as Meta key\" in your own profile (Terminal > Settings > Profiles > Keyboard).";

  home = {
    sessionVariables = {
      CLICOLOR = lib.mkOverride 900 "1";
      FZF_DEFAULT_COMMAND = lib.mkOverride 900 "fd --type f --hidden --follow";
      FZF_DEFAULT_OPTS = lib.mkOverride 900 "--height 40% --layout=reverse --border";

      # OpenSSL Setup for Rust
      PKG_CONFIG_PATH = lib.mkOverride 900 "${pkgs.openssl.dev}/lib/pkgconfig";

      KUBECONFIG = lib.mkOverride 900 "${userHome}/.kube/config";

      # The one variable the phone's mosh route cannot do without (2026-09-20).
      # Measured on the personal Mac with LANG and LC_ALL cleared: "mosh-server needs a
      # UTF-8 native locale to run ... specifies the character set US-ASCII",
      # and `env -i zsh -c locale` reports LC_CTYPE="C" -- the login shell's
      # en_IN.UTF-8 comes from the terminal emulator, which an ssh command
      # shell has none of. mosh runs `ssh <host> -- mosh-server new`, a
      # NON-login non-interactive shell, which sources ~/.zshenv only, and
      # home-manager's ~/.zshenv sources hm-session-vars.sh exactly there (its
      # guard is `[[ ! -o login ]]`) -- so home.sessionVariables is the
      # placement that reaches mosh-server, and sshd's AcceptEnv is the belt
      # for a client that forwards its own.
      # sc.locale.lang, not a literal: this was the maintainer's own locale on
      # every Mac (2026-12-13 review). Null sets nothing and the system's
      # default stands; remote-shell.nix defaults it to en_US.UTF-8 where
      # remoteShell is on, for exactly the reason above.
      LANG = lib.mkIf (osConfig.sc.locale.lang != null) (lib.mkOverride 900 osConfig.sc.locale.lang);

      # gcloud is installed outside Nix (tools-update.sh) because the nixpkgs
      # build is broken on macOS 27 (Apple libffi; NixOS/nixpkgs#541367). It
      # needs Python 3.10-3.14 with a working libffi — the system python is
      # 3.9 and the nixpkgs one carries the broken libffi — so tools-update.sh
      # provisions a uv-managed standalone CPython and points this stable
      # symlink at it.
      CLOUDSDK_PYTHON = lib.mkOverride 900 "${userHome}/.local/share/gcloud-python";
    } // lib.optionalAttrs osConfig.sc.features.antigravityCli {
      # The Antigravity CLI self-updates in the background on every run, from
      # a Google Cloud Storage bucket, and its own installer says so as the
      # reason it exits early when the binary already exists. That makes the
      # tool the owner of its own version, which is exactly what this fleet
      # does not allow for anything outside Nix: tools-update.sh installs a
      # sha512-verified build from the release manifest, and this is what
      # stops the binary mutating out from under it between switches. It does
      # NOT pin a version -- the manifest supplies both the version and the
      # checksum -- so the property is "it can only move at a switch", not
      # "the flake chose this build" (PR #65 review).
      #
      # Measured 2026-09-20: the string AGY_CLI_DISABLE_AUTO_UPDATE is present
      # in the agy 1.2.7 binary beside its updater symbols
      # (third_party/jetski/cli/updater/auto_updater.go). It is NOT on any of
      # the three CLI documentation pages, so this is read off the binary
      # rather than off a doc -- if a future build renames it, the symptom is
      # a version that moves without a switch, and `agy --version` against
      # what tools-update last installed is the check.
      AGY_CLI_DISABLE_AUTO_UPDATE = "true";
    };

    # ── `aliases` helper tables ────────────────────────────────────────────────
    # Tab-separated name/description tables rendered by the `aliases` shell
    # helper (see initContent). Generated from the helperFns set above and
    # from the aliases zsh is actually given, which is the set above plus
    # whatever another module adds (a host's own tools), so `aliases` can
    # never drift from reality.
    file = {
      ".local/share/system-config/aliases.tsv".text   = toTSV config.programs.zsh.shellAliases;
      ".local/share/system-config/functions.tsv".text = toTSV helperFns;
    } // lib.optionalAttrs tmuxConf {
      # ── tmux config (the session layer under the `tm` alias) ────────────────
      # Deployed only where something here starts tmux for the owner
      # (sc.features.terminalTmux, remoteShell): on any other Mac a user's own
      # ~/.config/tmux/tmux.conf would collide with this file, and
      # `exit-empty off` below would be imposed on someone who asked for none
      # of it. `tm` and the tmux package stay unconditional.
      # Deliberately small, and every line is for the phone-sharing case: mouse
      # for scroll/pane-resize from the phone, truecolor so the Warp palette
      # survives inside tmux, zero escape delay (Esc in vim/zsh-vi-mode), OSC
      # 52 clipboard so a copy inside an SSH/mosh session lands locally. The
      # Option-key splits and pane keys for Terminal.app are tmux-keys.conf,
      # appended at the end.
      ".config/tmux/tmux.conf".text = ''
        set -g mouse on
        set -g default-terminal "tmux-256color"
        # Terminal.app on macOS 27 sets COLORTERM=truecolor and TERM=xterm-256color
        # itself (measured in a Terminal session, build 489.11); the phone's
        # clients also arrive as xterm-256color.
        set -ga terminal-overrides ",xterm-256color:RGB"
        set -s escape-time 0
        set -g history-limit 50000
        # Stay up with no sessions, so the server the login-session launchd
        # agent starts is the one an ssh client later creates panes in
        # (Keychain access; scripts/tmux-gui-server.sh).
        set -s exit-empty off
        set -g set-clipboard on
        # A Claude Code session inside tmux (claude-team -t, the phone `tm`
        # sessions) reaches the outer terminal only through passthrough: its
        # desktop notification (OSC 777), the progress bar (OSC 9;4) and the
        # claude-attention BEL are otherwise swallowed (2026-09-07). Extended
        # keys let a modified key such as Shift+Enter reach the program where
        # the outer terminal sends one; tmux forwards them only for a terminal
        # it has been told supports them, hence the feature line (Claude
        # Code's terminal guide lists all four lines for tmux; read
        # 2026-12-11, accepted by tmux 3.8). The two extended-key lines are for
        # an adopter's other terminal (the guide names the ones that send
        # Shift+Enter). Terminal.app gives tmux nothing to turn on: asked
        # directly on macOS 27.3 (Terminal 489.11, 2026-12-11), it answered
        # the device attributes query and stayed silent on the kitty keyboard
        # query, on the modifyOtherKeys query (also after being asked to turn
        # it on) and on the version query. Shift+Return is still not plain
        # Return there. Read on the same build with this flake's profile
        # (Option as Meta on, no key mappings): outside tmux the key read
        # as 1b 0d, Escape then Return, the bytes Option+Return sends; a
        # program in a pane that had asked for extended keys got
        # ESC[27;3;13~ for Shift+Return and for Option+Return alike, and
        # 0d for Return alone. Not read with Option as Meta off. Ctrl+J,
        # or a backslash then Enter, is the newline that needs none of it.
        set -g allow-passthrough on
        set -s extended-keys on
        set -as terminal-features 'xterm*:extkeys'
        # Focus events reach the program in a pane, so Claude Code knows when
        # its pane is the one being looked at (its terminal guide asks for
        # this under tmux; read 2026-12-11).
        set -g focus-events on
        # A selection made in copy mode (a mouse drag included, with `mouse
        # on`) lands on the macOS clipboard whether or not the terminal
        # honours OSC 52: sources disagree on Terminal.app, and this does
        # not depend on it. From a phone it sets the Mac's clipboard as well.
        set -s copy-command pbcopy
        # Renumber on close so window indexes never gap; start at 1 (0 is far
        # from the modifier on a phone keyboard too).
        set -g base-index 1
        setw -g pane-base-index 1
        set -g renumber-windows on
        # Status line: the SESSION NAME and the HOST, left, and nothing else
        # of substance (2026-09-20). On a phone the status line is the only
        # thing on screen that says which machine and which of the
        # claude/codex/main sessions you are actually typing into -- a mosh
        # client shows no window title, and `claude-session` and
        # `codex-session` exist precisely so those are different sessions.
        # Kept to one line and one colour so it costs a single row of a small
        # screen; the clock earns its half of the right side, a load average
        # would not.
        set -g status-style "bg=default,fg=colour245"
        set -g status-left "#[bold]#S#[default]@#h "
        set -g status-left-length 40
        set -g status-right "%a %d %b %H:%M"
        set -g status-right-length 24
        set -g window-status-current-style "fg=colour39,bold"
      '' + builtins.readFile ./tmux-keys.conf;
    };
  };

  programs = {
    zsh = {
      enable = true;
      enableCompletion = true;
      autosuggestion.enable = true;
      syntaxHighlighting.enable = true;

      history = {
        size = 10000;
        ignoreDups = true;
        share = true;
      };

      # Aliases live here (~/.zshrc) rather than in nix-darwin's
      # `environment.shellAliases` (which writes to /etc/zprofile and is only
      # read for login shells — non-login interactive shells like IDE terminals
      # and tmux subshells would miss them). The set itself is defined in the
      # top-of-file `let` so the `aliases` helper can list it verbatim.
      inherit shellAliases;

      initContent = lib.mkMerge [ ''
        # ── Utility functions ────────────────────────────────────────────────
        mkcd() { mkdir -p "$1" && cd "$1"; }

        # List every alias & helper this flake defines. The tables are generated
        # from Nix (see the home.file "*.tsv" entries) so this listing can never
        # drift from what is actually installed.
        aliases() {
          local d="${userHome}/.local/share/system-config"
          print -P -- "%B%F{cyan}Shell aliases%f%b defined by this nix-darwin flake:"
          column -t -s $'\t' < "$d/aliases.tsv"
          print
          print -P -- "%B%F{cyan}Helper functions%f%b:"
          column -t -s $'\t' < "$d/functions.tsv"
        }

        # (set-ua-chrome / reset-ua went with the 2026-09-01 UA inversion: the
        # extension's per-site spoof is the one spoof path now, with a
        # host-level opt-back-in via safari.userAgent.)

        # Google Cloud SDK is installed outside Nix by tools-update.sh (the
        # nixpkgs build is broken on macOS 27 — see packages.nix), into
        # ~/google-cloud-sdk.
        if [ -f "$HOME/google-cloud-sdk/path.zsh.inc" ]; then source "$HOME/google-cloud-sdk/path.zsh.inc"; fi
        if [ -f "$HOME/google-cloud-sdk/completion.zsh.inc" ]; then source "$HOME/google-cloud-sdk/completion.zsh.inc"; fi

        # .NET SDK, installed by Microsoft's own installer into /usr/local.
        # Appended rather than prepended: nothing in Nix ships `dotnet`, so
        # there is no earlier entry to shadow.
        if [ -d /usr/local/share/dotnet ]; then PATH="$PATH:/usr/local/share/dotnet"; fi

        # PMG is managed by `pmg setup`, not by Nix. Both halves are required
        # and not interchangeable: the ~/.pmg/bin shims must PREPEND to win
        # over the npm/pip/yarn/uv that Nix and the system also put on PATH,
        # while .pmg.rc re-points the same commands for interactive use.
        # Guarded like gcloud above, so a host without pmg is unaffected.
        if [ -d "$HOME/.pmg/bin" ]; then PATH="$HOME/.pmg/bin:$PATH"; fi
        if [ -f "$HOME/.pmg.rc" ]; then source "$HOME/.pmg.rc"; fi
      ''
      # sc.features.terminalTmux: a new Terminal.app window opens into tmux.
      # After everything else in ~/.zshrc, because it runs tmux in the
      # foreground and whatever followed would wait for the detach. The file
      # says why it is a shell hook and how every failure ends at a prompt.
      (lib.mkIf osConfig.sc.features.terminalTmux
        (lib.mkAfter (builtins.readFile ./terminal-tmux.zsh)))
      ];
    };

    fzf.enable = true;
    zoxide.enable = true;
    direnv = {
      enable = true;
      nix-direnv.enable = true;
    };
  };
}
