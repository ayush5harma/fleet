# Safari settings the flake owns.
#
# These cannot go in `system.defaults`: Safari is sandboxed, so its real
# preferences live in ~/Library/Containers/com.apple.Safari/… behind TCC, and
# "Allow remote automation and external agents" is not a preference at all —
# it is applied by `safaridriver --enable`. Both halves therefore run from
# activation: the root half here, the user half in scripts/safari-defaults.sh.
#
# Everything is re-asserted on every rebuild, which is the point: settings set
# by hand (or rewritten by Safari itself, which rewrites its own plist on
# quit) drift back to the declared state at the next switch — that is also
# what makes the null default of safari.userAgent real, since a rebuild
# actively CLEARS any override it finds.
{ lib, config, scriptsDir, username, ... }:
let
  cfg = config.safari;
in {
  options.safari = {
    userAgent = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Global User-Agent override for Safari (CustomUserAgent). DEFAULT NULL:
        nothing is set, a rebuild clears any override in place, and Safari is
        byte-identical to Develop > User Agent > "Default (Automatically
        Chosen)" everywhere — including on the first request of a cold
        launch, which no extension can cover.

        THE CHROME SPOOF IS PER-SITE NOW AND LIVES IN THE EXTENSION. The few
        sites that refuse honest Safari outright (the employer's two
        device-streaming products — both refusals measured 2026-09-01) get the Chrome
        UA at both layers: the request header via a declarativeNetRequest
        rule (Safari 27 rewrites main_frame too — verified by server-side
        echo) and navigator.userAgent via a MAIN-world content script, which
        a strict CSP cannot block. Since 2026-09-12 the extension is the
        `claude-for-safari` input and ITS SITE LIST IS A RUNTIME SETTING
        (the built-in defaults are the list this repo used to carry), so
        adding a site is a change in the extension's own settings, not an
        edit here followed by a rebuild.

        WHY THE GLOBAL SPOOF WAS RETIRED (2026-09-01). It put the Chrome UA
        on the first request of every cold launch, BEFORE the extension's
        rules and scripts exist (measured: a page loaded right after a
        relaunch saw neither). The old model excepted sites back to Safari,
        so that race sent Chrome exactly where Safari was required — and
        Cloudflare binds its cf_clearance token to the issuing UA, so
        claude.ai wedged in a permanent "Just a moment..." challenge loop
        that only clearing the site's data unstuck. Inverted, the same race
        sends Safari where Chrome is wanted: the site shows a visible
        "unsupported browser" that a reload fixes — soft and self-announcing
        instead of sticky and invisible. Two gaps are permanent either way,
        which is why the spoof is confined to sites that demand it:
          - Sec-CH-UA client hints. Real Chrome sends them on every request,
            Safari sends none, and Safari's declarativeNetRequest refuses to
            add them: "The header `sec-ch-ua` is not recognized."
          - The TLS ClientHello (JA3/JA4) and HTTP/2 settings fingerprint,
            which live in the network stack.

        Setting this non-null re-enables the old global override for the
        host (safari-defaults.sh then prefers the weekly-refreshed cached
        Chrome major over the flake pin, never below it). Expect
        Cloudflare-fronted sites to break while it is set.
      '';
    };

    developMenu = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Show the Develop menu and enable the Web Inspector.";
    };

    # Both automation switches follow sc.features.safariAutomation, so a Mac
    # that did not choose it lets no other process drive its Safari.
    remoteAutomation = lib.mkOption {
      type = lib.types.bool;
      default = config.sc.features.safariAutomation;
      defaultText = lib.literalExpression "config.sc.features.safariAutomation";
      description = ''
        "Allow remote automation and external agents" — applied with
        `safaridriver --enable`, which needs root (activation has it) and is
        what lets `safaridriver --mcp` (the `safari` MCP server) drive Safari
        without an authentication prompt per session.
      '';
    };

    appleEventsJavaScript = lib.mkOption {
      type = lib.types.bool;
      default = config.sc.features.safariAutomation;
      defaultText = lib.literalExpression "config.sc.features.safariAutomation";
      description = ''
        "Allow JavaScript from Apple Events". Required by `claude-tab` and the
        claude-safari bridge (both from the `claude-for-safari` input), which
        drive Safari via AppleScript `do JavaScript`; without it those calls
        are refused outright.
      '';
    };

    relaxedSecurity = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        "Disable local file restrictions" and "Disable cross-origin
        restrictions". OFF by default and deliberately so: the second one turns
        the same-origin policy off for EVERY page in the browser you also read
        mail and bank in, not just for local files. Turn it on per host, for a
        reason, and turn it back off.
      '';
    };
  };

  config = lib.mkIf config.sc.features.safariSettings {
    system.activationScripts.postActivation.text = lib.mkAfter ''
      # ── Safari ────────────────────────────────────────────────────────────────
      echo "Applying Safari settings..."
      ${lib.optionalString cfg.remoteAutomation ''
        # `safaridriver --enable` is idempotent and silent when already on. It
        # needs root, which is exactly what activation has — run interactively
        # it would prompt for authentication instead.
        if /usr/bin/safaridriver --enable 2>/dev/null; then
          echo "  remote automation enabled (safaridriver --enable)"
        else
          echo "  WARNING: safaridriver --enable failed — Develop > Allow remote"
          echo "           automation and external agents must be ticked by hand"
        fi
      ''}
      # The preference writes must happen AS THE USER: the container is per-user
      # and cfprefsd resolves the domain per-session. Full Disk Access comes from
      # the terminal running nix-switch (activation.nix checks for it) — the
      # script verifies each write landed rather than trusting the exit code.
      # `env` is not decoration: `sudo -u <user> VAR=value cmd` is refused by a
      # default sudoers (it parses VAR=value as the command name and reports
      # "command not found"), and with the `|| true` below that failure would be
      # SILENT — the settings would simply never apply, which is the exact class
      # of bug this module exists to fix. `env` is unambiguous everywhere.
      sudo -H -u ${username} env \
        SAFARI_USER_AGENT=${lib.escapeShellArg (if cfg.userAgent == null then "" else cfg.userAgent)} \
        SAFARI_DEVELOP_MENU=${if cfg.developMenu then "1" else "0"} \
        SAFARI_APPLE_EVENTS_JS=${if cfg.appleEventsJavaScript then "1" else "0"} \
        SAFARI_TAB_LAYOUT=vertical \
        SAFARI_CLOSE_TABS_DAYS=1 \
        SAFARI_TAB_TOPICS=1 \
        SAFARI_TAB_CREATION=1 \
        SAFARI_COMMAND_CLICK_TABS=1 \
        SAFARI_RELAXED_SECURITY=${if cfg.relaxedSecurity then "1" else "0"} \
        bash ${scriptsDir}/safari-defaults.sh || true
    '';
  };
}
