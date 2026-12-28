{ pkgs, lib, config, ... }: let
  on = config.sc.features;
in {
  # Each group follows its sc.features toggle (hosts/common/sc.nix). The
  # groups are split where a toggle covers only part of one, never
  # reordered: with every toggle on, the list is the one it always was.
  environment.systemPackages = with pkgs; let
    essential = [
      curl wget aria2 git git-lfs gh jq yq tree
      tmux            # Terminal multiplexer
      # The nix-check linters, on PATH so this repo's PostToolUse lint hook
      # (scripts/claude-lint-hook.sh) can run them per edited file.
      shellcheck statix deadnix
      # nix-switch's output layer (scripts/lib/switch-ui.sh): nom draws the
      # build tree on a terminal, nvd prints the version table in the summary.
      # Both are optional there -- a Mac that has not switched to this yet
      # falls back to the plain renderer and `nix store diff-closures`.
      nix-output-monitor nvd
    ];
    modernCli = lib.optionals on.modernCli [
      # Better unix-tool replacements. The long tail (sd, procs, tealdeer,
      # gping, viddy, dust, duf, hyperfine) was cut 2026-08-22 — unused.
      ripgrep fd eza bat delta
      fzf zoxide btop
    ];
    development = lib.optionals on.devToolchains [
      lazygit
      # `gemini-cli` was dropped on 2026-09-21. It is not a preference: nixpkgs
      # marks it REMOVED and every build of both closures printed
      #   Package 'gemini-cli-0.47.0' ... has the following problem: removal:
      #   Unpaid tier and Google AI Pro/Ultra users: Gemini CLI was replaced by
      #   Antigravity CLI.
      # citing Google's own transition notice. `agy` IS that replacement and is
      # already installed here by tools-update.sh on the hosts that declare
      # sc.features.antigravityCli, so nothing is lost by removing it -- and
      # the two share `~/.gemini` (agy's settings live at
      # ~/.gemini/antigravity-cli/), so a signed-in gemini-cli leaves agy's
      # state exactly where it was.
      nodejs go lua luarocks ruby
      nil nixd        # Nix language servers
      cargo rustc     # Rust toolchain
      # JVM toolchain (both hosts). ONE JDK only — a second would collide on
      # bin/java in the system profile. 17 is the build/runtime JDK (every Gradle
      # wrapper and AGP version in ~/Github caps there; JAVA_HOME points at it,
      # shell.nix).
      jdk17
      # The server behind Claude Code's ruby-lsp plugin (claude-dev.nix
      # marketplacePlugins), which needs the binary on PATH; a `gem install`
      # cannot write into the read-only Nix ruby. Pinning keeps both Macs on one.
      ruby-lsp
      # The servers behind the pyright-lsp and typescript-lsp plugins (same
      # list, 2026-12-21). Claude Code's cost page names code intelligence as a
      # way to spend less: one go-to-definition replaces a grep and several
      # file reads. Both were built from this pin and answered an LSP
      # `initialize` with definition, references and hover that day
      # (pyright-langserver 1.1.415, typescript-language-server 6.1.0, which
      # brings its own typescript).
      pyright
      typescript-language-server
    ] ++ [
      age             # Encryption for secrets.env.age
    ] ++ lib.optionals on.devToolchains [
      fastlane        # iOS signing via `fastlane match` (a certificates
                      # repository): wherever iOS builds are signed
      # pymobiledevice3: tools-update.sh (latest PyPI wheels via uv, onto
      # ~/.local/bin) since 2026-10-07, not a source build here.
    ] ++ lib.optionals on.appInstallers [
      # Both belong to the app installers (activation.nix runs install-apps and
      # xcode-signin only under appInstallers); gated 2026-12-20, a host with
      # the toggle off got an App Store CLI and an Xcode downloader for nothing.
      xcodes                # authenticated Xcode downloads through Apple's sign-in
                            # gate (fetch-installers' `xcodes` resolver); sign in
                            # once: xcodes download --latest-prerelease
      mas                   # Mac App Store CLI: the manifest's `mas` resolver
                            # (Apple Configurator, both hosts).
                            # install-apps runs `mas get` as root (mas 7 needs it;
                            # it uses the console user's App Store session);
                            # activation hands it over as MAS_BIN (activation.nix)
    ] ++ lib.optionals on.iosSetup [
      # ios-setup's device tools (scripts/ios-setup.py). Three install tools
      # on purpose: it tries them in turn and believes only the device's own
      # app list. ipatool is used only when a manifest opts in to it.
      libimobiledevice libusbmuxd ideviceinstaller go-ios ipatool
    ] ++ lib.optionals on.devToolchains [
      libimobiledevice libusbmuxd
      ifuse                 # mount an iOS device's FS over FUSE; needs macFUSE at runtime
      scrcpy                # mirror/control an Android device over adb
      # Maven, on BOTH hosts: the `mvn` that shell.nix's shared JAVA_HOME is set
      # up for. personal-Mac-only until 2026-09-01, which left the work host with the
      # env var and no tool.
      maven
      # .NET SDK, on BOTH hosts (2026-12-28): a NUnit suite run from here targets
      # net9.0, and Microsoft's installer had left /usr/local/share/dotnet with
      # the 6.0 runtime and no SDK, so `dotnet test` could not start.
      # shell.nix points DOTNET_ROOT here.
      dotnet-sdk_9
      # NOTE: the Android SDK/NDK + platform-tools are shared by ALL hosts too
      # (hosts/common/android.nix); neither host adds packages of its own.
    ];
    cloud = lib.optionals on.cloudClis [
      kubectl
    ] ++ lib.optionals on.terraform [
      terraform
    ] ++ lib.optionals on.cloudClis [
      # kubectl-argo-rollouts is upstream's latest release binary in
      # ~/.local/bin (scripts/tools-update.sh, since 2026-10-26): its overlay
      # here was pinned at 1.9.0 while upstream shipped 1.10.1.
      # DO NOT add `awscli2` or `google-cloud-sdk*` here: nixpkgs-unstable's
      # Apple libffi aborts allocating an FFI closure trampoline on macOS 27
      # (closures.c:258, NixOS/nixpkgs#541367) — gcloud fails its build check and
      # every `aws` aborts on botocore's cffi import. tools-update.sh installs
      # both from the vendors' bundles; re-test when that issue closes.
      k9s kubectx
    ];
    utilities = [
      rsync rclone p7zip
      # Preserve the UUP converter dependencies installed by a concurrent
      # session on 2026-10-15 when switching back to the current configuration.
    ] ++ lib.optionals on.isoTools [
      cabextract wimlib chntpw cdrkit
    ] ++ lib.optionals on.audioRoute [
      audio-route       # clamshell default-audio routing; `audio-route --status`
    ] ++ lib.optionals (pkgs ? keychain-put) [
      keychain-put      # claude-auth --restore: a Keychain item from stdin, never argv
    ] ++ lib.optionals (pkgs ? disclaim-exec) [
      # Guarded: both helpers come from this flake's overlay, so the `packages`
      # slice taken into another flake without it must still evaluate. Their
      # callers cope with a missing helper (claude-launch starts the session
      # the plain way, claude-auth --restore says it is not installed).
      disclaim-exec     # claude-launch: a session answers to ClaudeCode.app, not to tmux
    ] ++ lib.optionals (on.safariBridge || on.messagesBackup) [
      # ffmpeg/ffprobe, on BOTH hosts: the claude-safari bridge extracts keyframes
      # from a dropped video with it and that panel runs on both machines —
      # without it it degrades to "video saved, no frames". personal-Mac-only until
      # 2026-09-01. The Messages export's media conversion shells out to it too
      # (the other owner), so it follows either toggle (gated 2026-12-20).
      ffmpeg
    ] ++ lib.optionals on.remoteShell [
      mosh            # roaming-friendly remote shell — the iPhone -> tmux path
                      # (Blink/Termius over NetBird) survives cellular/Wi-Fi hops
      qrencode        # `phone-access pair` draws the pairing URL for the app's
                      # camera (516 KB closure with libpng and zlib, 2026-12-28)
    ] ++ [
      gitleaks        # secret scanner, from Nix rather than a corp-installed binary
      # NOTE: mysides (Finder sidebar CLI) is NOT here — the nixpkgs build is
      # x86_64-only ("Bad CPU type" on Apple Silicon without Rosetta); sidebar
      # pins go through LSSharedFileList via pyobjc instead.
    ];
    custom = lib.optionals on.mcpConfigs [
      # elasticsearch-core-mcp-server is gone (2026-10-07). It was compiled
      # from the former esmcp input on every Mac (a Rust build plus an
      # elasticsearch-rs git checkout, the "elasticsearch-9.0.0-alpha.1"
      # derivation -- a crate, never an ES server) for a binary nothing ran:
      # the local Elasticsearch MCP server left every client's config on
      # 2026-08-30 (scripts/generate-mcp-config.sh), and no MCP file on this
      # Mac names it. Re-adding it: upstream elastic/mcp-server-elasticsearch
      # publishes a macos-arm64 release binary, so fetch that rather than
      # compiling the fork again.
      #
      # Grafana MCP, spawned by scripts/mcp-grafana-launcher.sh to query logs
      # (VictoriaLogs / LogsQL) through whichever Grafana a host's registry names.
      # A hand install into ~/.local/bin had gone
      # missing — the launcher exec'ing a nonexistent binary, every client showing
      # the server as failed; from Nix it survives a reformat.
      #
      # v0.15.2+ is REQUIRED: that release added VictoriaLogs support
      # (grafana/mcp-grafana#850); older builds connect fine, then fail every
      # LogsQL query. This pin is 0.17.2. `--version` reports "(devel)" (nixpkgs sets no
      # Go ldflags), so verify support by looking for the endpoint:
      #   strings $(which mcp-grafana) | grep -c 'select/logsql'   # non-zero
      mcp-grafana
    ];
    # imessage-exporter (the Messages backup's readable half) is not here
    # either: since 2026-10-26 scripts/tools-update.sh installs upstream's
    # latest release binary into ~/.local/bin on the hosts that declare
    # `sc.features.messagesBackup`, where the overlay had pinned 4.3.0.
    # NO `codex` HERE, DELIBERATELY, AND THIS COMMENT IS THE REASON.
    #
    # OpenAI's Codex CLI came from nixpkgs for exactly one day: PR #65 added
    # it on 2026-09-20, and on 2026-09-21 the owner moved it to its own
    # upstream release, installed by scripts/tools-update.sh beside agy, the
    # AWS CLI and gcloud. Their standing instruction is that the tools this
    # flake installs are always latest, and nixpkgs is structurally upstream
    # PLUS a packaging cycle. The three numbers that decided it, measured
    # 2026-09-20: upstream published 0.155.1 on 2026-09-18; `nix eval
    # nixpkgs-unstable#codex.version` answered 0.154.0; and a full
    # `nix flake update` to nixpkgs-unstable HEAD still left `codex --version`
    # at 0.154.0.
    #
    # Re-adding it here would put a store `codex` behind the managed
    # ~/.local/bin/codex on systemPath -- two sources for one tool, which is
    # the shape this repo keeps paying for. The full record, including what
    # the move gives up (the flake.lock pin, and the store GC that used to
    # retire the old 302 MB tree), is in the codex block of
    # scripts/tools-update.sh.
  in essential ++ modernCli ++ development ++ cloud ++ utilities ++ custom;
}
