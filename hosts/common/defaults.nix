# macOS system.defaults, shared by both hosts.
#
# Animations are a per-host choice (appearance.zeroAnimations below). `defaults
# write` persists across generations, so a host that opts out cannot simply
# stop declaring the keys — the zeroed values earlier generations wrote would
# survive. The opt-out therefore writes the stock value back where one is
# documented, and `defaults delete`s the keys whose stock state is "key
# absent" (the postActivation block at the bottom).
{ config, lib, pkgs, username, userHome, paths, scriptsDir, ... }: let
  zeroAnim = config.appearance.zeroAnimations;

  # The duration keys whose STOCK state is "key absent" — ONE table drives both
  # sides of the toggle: written (zeroed) when zeroAnimations is on, deleted
  # idempotently on every switch when it is off. Add a key here and both sides
  # stay in lockstep. All are plain `defaults` domains (none TCC-gated), so
  # they live in CustomUserPreferences; NSGlobalDomain deletes need `-g`.
  durationKeys = {
    "com.apple.dock" = [
      "expose-animation-duration"   # Mission Control / App Expose
      "springboard-show-duration"   # Launchpad show/hide/page transitions
      "springboard-hide-duration"
      "springboard-page-duration"
    ];
    NSGlobalDomain = [
      "NSToolbarFullScreenAnimationDuration"
      "NSBrowserColumnAnimationSpeedMultiplier"
      "QLPanelAnimationDuration"    # Quick Look open/close
    ];
  };
  zeroedDomain = domain:
    lib.optionalAttrs zeroAnim (lib.genAttrs durationKeys.${domain} (_: 0.0));
  deleteCmds = lib.concatStringsSep "\n      " (lib.flatten (lib.mapAttrsToList
    (domain: map (key:
      let d = if domain == "NSGlobalDomain" then "-g" else domain;
      in "if defaults delete ${d} ${key} >/dev/null 2>&1; then deleted=$((deleted + 1)); fi"))
    durationKeys));

  # TextEdit as a plain-text scratchpad (2026-09-07): new documents are plain
  # UTF-8 (encoding 4), so a pasted snippet never comes back as RTF with smart
  # quotes. Read at launch.
  #
  # Written from activation rather than from CustomUserPreferences (2026-09-12).
  # TextEdit is sandboxed, so its domain is a file inside
  # ~/Library/Containers/com.apple.TextEdit/Data/... and writing it needs Full
  # Disk Access — the same class of failure the universalaccess block below
  # documents, and worse here: nix-darwin's user-defaults step runs under set -e
  # BEFORE home-manager and every activation step, so on a terminal without FDA
  # the write aborted the ENTIRE switch (nix-switch.log 2026-09-07: "Could not
  # write domain .../Containers/com.apple.TextEdit/...; exiting", rc 1) before
  # the in-activation FDA helper could even prompt. As an activation step it
  # reads each key first, writes only what differs (so a granted Mac does
  # nothing on every later switch) and a refusal costs one warning line. That
  # warning needs no new `pending` item: pending-setup.sh already names the
  # refused container with `grant-fda` as the remedy (scripts/lib/
  # disk-access.sh), which is the same one thing to do. universalaccess stays where it
  # is: its bootstrap-only caveat is documented and its keys are not this cheap
  # to re-derive.
  textEditKeys = {
    RichText                  = 0;
    PlainTextEncoding         = 4;
    PlainTextEncodingForWrite = 4;
  };
  textEditCmds = lib.concatStringsSep "\n      " (lib.mapAttrsToList (key: value:
    "if [ \"$(defaults read com.apple.TextEdit ${key} 2>/dev/null)\" != \"${toString value}\" ]; then"
    + " defaults write com.apple.TextEdit ${key} -int ${toString value} || textEditFailed=1; fi")
    textEditKeys);

  # Safari web apps (Safari > File > Add to Dock): the list is a host's own
  # (sc.safariWebApps below); what is done with it is here and in
  # scripts/safari-web-apps.sh.
  inherit (config.sc) safariWebApps;
in {
  options.sc.safariWebApps = lib.mkOption {
    type = lib.types.listOf (lib.types.submodule {
      options = {
        name = lib.mkOption { type = lib.types.str; description = "The bundle's file name, and so its Dock path and what the window and menu bar show."; };
        url  = lib.mkOption { type = lib.types.str; description = "The https address the app opens."; };
        uuid = lib.mkOption { type = lib.types.str; description = "Uppercase UUID. It makes the bundle id, which keys the app's cookies and storage: keep it and the logins survive a rewrite."; };
        icon = lib.mkOption { type = lib.types.path; description = "The bundle's .icns."; };
      };
    });
    default = [ ];
    description = ''
      Safari web apps written by every switch into ~/Applications and pinned
      right after Safari in the Dock, in this order (2026-10-26;
      scripts/safari-web-apps.sh has how and the measurements). Empty by
      default: which sites a Mac keeps as apps is its owner's, so the list
      is set from the host layer.
    '';
  };

  options.appearance.zeroAnimations = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = ''
      Zero the listed macOS animation durations
      (window/scroll/Dock/Launchpad/Quick Look) and turn on Reduce
      Transparency; Reduce Motion is on regardless. Off = stock animations,
      including a cleanup of previously-written zeroed keys on every switch.
    '';
  };

  config = {
  # name<TAB>url<TAB>UUID<TAB>icon per line: what safari-web-apps.sh writes
  # from and pending-setup.sh checks against, read as data, never sourced.
  environment.etc."system-config/safari-web-apps.tsv".text =
    lib.concatMapStrings (a: "${a.name}\t${a.url}\t${a.uuid}\t${a.icon}\n") safariWebApps;
  assertions = map (a: {
    assertion = builtins.match "[^/\t\r\n']+" a.name != null
      && builtins.match "https://[^\t\r\n' ]+" a.url != null
      && builtins.match "[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}" a.uuid != null;
    message = "safariWebApps: \"${a.name}\" needs a name with no slash, tab, line break or single quote, an https URL with none of those or a space, and an uppercase UUID";
  }) safariWebApps ++ [{
    assertion = let names = map (a: a.name) safariWebApps;
      in lib.length (lib.unique names) == lib.length names;
    message = "safariWebApps: a name is listed twice (it would pin two tiles at one path)";
  } {
    assertion = let ids = map (a: a.uuid) safariWebApps;
      in lib.length (lib.unique ids) == lib.length ids;
    message = "safariWebApps: a UUID is listed twice (two apps would share one bundle id and its logins)";
  } {
    # The apps are made by the activation block below, which is
    # sc.features.macosDefaults: a list with it off would silently do nothing.
    assertion = safariWebApps == [ ] || config.sc.features.macosDefaults;
    message = "sc.safariWebApps is set but sc.features.macosDefaults is off: the web apps are made by its activation step";
  }];

  # sc.features.macosDefaults (hosts/common/sc.nix): these defaults and the
  # activation block below. Off, a switch writes no preference of its own.
  # The Dock, the trackpad and the screenshot settings are three further
  # toggles inside it (macosDock, macosTrackpad, macosScreenshots), because
  # those are the groups a person most often wants to keep as they are.
  # mkMerge keeps the merged result identical when all are on.
  system.defaults = lib.mkIf config.sc.features.macosDefaults (lib.mkMerge [ {
    NSGlobalDomain = {
      NSAutomaticSpellingCorrectionEnabled = false;
      # The rest of the auto-text family: none of it belongs in a terminal/IDE
      # workflow, and each one is a per-keystroke text-checker pass.
      NSAutomaticCapitalizationEnabled    = false;
      NSAutomaticDashSubstitutionEnabled  = false;
      NSAutomaticPeriodSubstitutionEnabled = false;
      NSAutomaticQuoteSubstitutionEnabled = false;
      InitialKeyRepeat = 12;
      KeyRepeat = 1;
      # 0.2 is the documented stock resize time.
      NSWindowResizeTime = if zeroAnim then 0.001 else 0.2;
      NSDocumentSaveNewDocumentsToCloud = false;
      NSNavPanelExpandedStateForSaveMode  = true;
      NSNavPanelExpandedStateForSaveMode2 = true;
      "com.apple.swipescrolldirection"    = true;   # Natural scrolling
      "com.apple.mouse.tapBehavior"       = 1;       # Tap to click (complements trackpad.Clicking)
      AppleInterfaceStyle                 = "Dark";
      # Setup Assistant's "Auto" appearance sets this true, and while it is
      # true macOS rewrites AppleInterfaceStyle by time of day, so the Dark
      # above never held on the freshly bootstrapped work Mac (2026-10-26).
      AppleInterfaceStyleSwitchesAutomatically = false;
      AppleIconAppearanceTheme = "RegularDark";     # Dark system icons (Sequoia+; may need logout)
      ApplePressAndHoldEnabled = false;             # Key-repeat instead of press-and-hold
      NSAutomaticWindowAnimationsEnabled  = !zeroAnim;
      NSScrollAnimationEnabled            = !zeroAnim;   # zero = instant scroll, no easing
      # The focus ring's pulse when Tab moves between controls. Same family as
      # the two above and the durationKeys table, so it follows the same option
      # rather than being a separate choice; it is a TYPED option, so the stock
      # value (true) is written back on an opt-out host and it needs no entry in
      # durationKeys. Measured on the personal Mac 2026-09-20: the key was absent, i.e.
      # stock. Reversal: appearance.zeroAnimations = false.
      NSUseAnimatedFocusRing              = !zeroAnim;
      AppleICUForce24HourTime             = true;
      AppleShowScrollBars                 = "WhenScrolling";
      NSStatusItemSpacing                 = 6;
      NSStatusItemSelectionPadding        = 2;
      # Developer text input and dialogs (2026-09-07). Full keyboard access so
      # Tab reaches every control and a Save/Don't Save sheet never needs the
      # mouse; inline predictions off (macOS 14+ grey completions overtype what
      # was meant, the same family as the auto-text keys above); Ctrl+Cmd-drag
      # to move a window from anywhere inside it, the lever for a screen full
      # of terminals; the print dialog expanded, like the save panel.
      AppleKeyboardUIMode                 = 3;
      NSAutomaticInlinePredictionEnabled  = false;
      NSWindowShouldDragOnGesture         = true;
      PMPrintingExpandedStateForPrint     = true;
      # Spring loading (2026-09-20): hold a dragged item over a folder and it
      # opens, so a file reaches a nested destination in one drag instead of a
      # drag, a window, and a second drag. This is a DELAY, not an animation, so
      # it is deliberately NOT gated on zeroAnimations -- an opt-out host wants
      # the fast drag too. Measured on the personal Mac that day: enabled was already 1
      # (Apple's default, pinned here so it cannot drift) and the delay was the
      # stock 0.5 s, which is long enough that the folder feels unresponsive
      # and people give up and open a window. 0.1 s is short enough to feel
      # immediate and still long enough not to fire on a drag passing over a
      # folder on its way somewhere else. Reversal: delete these two lines and
      # run `defaults delete -g com.apple.springing.delay` once (stock is "key
      # absent"), or set the delay back to 0.5.
      "com.apple.springing.enabled"       = true;
      "com.apple.springing.delay"         = 0.1;
    };

  } (lib.mkIf config.sc.features.macosDock {
    dock = {
      autohide            = true;
      # Minimised windows collapse into their app's icon instead of sprouting
      # per-window Dock tiles (Jeff Su "First 18 Things", dVxMrVJ58as).
      minimize-to-application = true;
      orientation         = "bottom";
      # Pinned: left unmanaged, the size drifts per-host (a stray drag of the
      # Dock divider rewrites tilesize) and the two Macs stop matching.
      tilesize            = 48;
      show-recents        = false;
      mru-spaces          = false;
      "autohide-delay"          = 0.0;   # kept on both hosts — delay, not animation
      "autohide-time-modifier"  = if zeroAnim then 0.0 else 1.0;   # 1.0 = stock speed
      mineffect           = "scale";
      launchanim          = !zeroAnim;
      # expose-animation-duration lives in durationKeys (top of file), not here.
      "static-only"       = false;
      # The Dock half of spring loading (see NSGlobalDomain above): a drag held
      # over a Dock tile activates that app or opens that folder, which is what
      # makes the Dock a drop target rather than a launcher. Measured absent on
      # the personal Mac 2026-09-20. Reversal: `defaults delete com.apple.dock
      # enable-spring-load-actions-on-all-items` (stock is "key absent").
      enable-spring-load-actions-on-all-items = true;
      showhidden          = true;
      wvous-br-corner     = 14;   # Quick Note hot corner
      "expose-group-apps"         = true;
      showAppExposeGestureEnabled     = true;
      showMissionControlGestureEnabled = true;
      showLaunchpadGestureEnabled     = true;
      showDesktopGestureEnabled       = true;
      # The Downloads stack, declared: the DRIVE folder every download ends up in
      # (downloads-sweep), addressed by path — the stock tile is an alias to the
      # original ~/Downloads inode and showed a "?" folder from the day that
      # directory was replaced (2026-09-05). Sort/display/fan-out are stock.
      persistent-others = [
        { folder = { path = paths.driveDownloads; arrangement = "date-added"; displayas = "stack"; showas = "fan"; }; }
      ];
      # The pinned apps, declared (2026-09-07), in this order on both Macs; a
      # host appends its own with lib.mkAfter. Finder is the Dock's own first
      # tile and is not listed. Third-party tiles name manifest-installed apps,
      # so a fresh Mac shows a "?" for each until install-apps has run and the
      # Dock next restarts.
      persistent-apps = [
        "/System/Applications/System Settings.app"   # beside Finder, both hosts (2026-09-10)
        # The REAL bundle, not /Applications/Safari.app: that path is a symlink
        # into the App cryptex (Safari ships there since macOS 13) and the Dock
        # badges a symlink tile with the alias arrow (the personal Mac, 2026-09-07).
        "/System/Cryptexes/App/System/Applications/Safari.app"
      ] ++ map (a: "${userHome}/Applications/${a.name}.app") safariWebApps ++ [
        "/System/Applications/Siri AI.app"
        "/Applications/Gemini.app"
        "/System/Applications/Notes.app"
        "/System/Applications/Mail.app"
        "/System/Applications/Phone.app"
        "/System/Applications/Messages.app"
        "/System/Applications/FaceTime.app"
        "/Applications/Xcode.app"
        "/Applications/Reveal.app"
        "/System/Applications/Utilities/Terminal.app"
        "/Applications/TablePro.app"
        "/System/Applications/iPhone Mirroring.app"
      ];
    };
  }) {
    finder = {
      AppleShowAllExtensions        = true;
      FXPreferredViewStyle          = "Nlsv";   # List view
      # Search the CURRENT folder by default, not the whole Mac; new windows
      # open at ~/Documents, which finder-tree.nix makes a symlink into this
      # host's filing tree, so they land in the tree either way. (Jeff Su
      # "First 18 Things", dVxMrVJ58as.)
      FXDefaultSearchScope          = "SCcf";
      NewWindowTarget               = "Documents";
      AppleShowAllFiles             = true;
      ShowExternalHardDrivesOnDesktop = true;
      ShowHardDrivesOnDesktop       = false;
      ShowRemovableMediaOnDesktop   = true;
      ShowPathbar                   = true;
      ShowStatusBar                 = true;
      FXEnableExtensionChangeWarning = false;
      _FXSortFoldersFirst           = true;
      CreateDesktop                 = true;
      QuitMenuItem                  = true;
      # The full POSIX path in the window title (2026-09-07), so the path is
      # copyable and ~/Documents is told apart from the tree it links into.
      # Trash empties itself after 30 days, the same bounded stance as nix-gc.
      # The list view's default icon size is NOT here: it lives in nested View
      # Options dicts a typed option cannot reach, so home/finder.nix patches it.
      _FXShowPosixPathInTitle       = true;
      FXRemoveOldTrashItems         = true;
    };

  } (lib.mkIf config.sc.features.macosTrackpad {
    trackpad = {
      Clicking                          = true;
      TrackpadRightClick                = true;
      TrackpadThreeFingerDrag           = false;
      ActuateDetents                    = true;
      TrackpadThreeFingerTapGesture     = 0;
      TrackpadThreeFingerVertSwipeGesture = 2;
    };
  }) (lib.mkIf config.sc.features.macosScreenshots {
    screencapture = {
      location        = "${userHome}/Pictures/Screenshots";
      type            = "png";
      disable-shadow  = true;
      show-thumbnail  = true;
      include-date    = true;
    };

    # macOS 26 split the capture save location into two NEW keys
    # (location-screenshot / location-screenrecording) and IGNORES the legacy
    # `location` that screencapture.location writes (verified 2026-08-03: with
    # only `location` set, captures fall back to Desktop). nix-darwin has no
    # option for them, so write them directly — referencing the option above,
    # so a host's mkForce propagates and the three keys cannot drift apart.
    CustomUserPreferences."com.apple.screencapture" = {
      "location-screenshot"      = config.system.defaults.screencapture.location;
      "location-screenrecording" = config.system.defaults.screencapture.location;
    };
  }) {
    loginwindow = {
      GuestEnabled          = false;
      DisableConsoleAccess  = true;
    };

    # Reduce Motion / Reduce Transparency. Stock is false, so the opt-out host
    # writes Reduce Transparency false back and needs no cleanup. On macOS,
    # SwiftUI's accessibilityPrefersCrossFadeTransitions follows Reduce Motion
    # alone (Apple documentation checked 2026-10-15); there is no separate Mac
    # toggle.
    # CAVEAT, and the reason this block
    # used to be absent: com.apple.universalaccess is FDA-gated and nix-darwin's
    # user-defaults step runs BEFORE this repo's activation scripts, so on a
    # terminal without Full Disk Access the first `darwin-rebuild switch` aborts
    # with "Could not write domain com.apple.universalaccess; exiting" before the
    # in-activation FDA helper can prompt. Bootstrap-only: on a fresh Mac grant
    # FDA before the first switch, or comment this block out for that one run.
    universalaccess = {
      reduceMotion       = true;       # fleet-wide, not tied to zeroAnim; FDA-gated (caveat above)
      # Opaque menus, sidebars, Dock, Notification Centre. The price is a gray
      # menu bar: macOS 27 paints it a fixed #202020 over the #000000 wallpaper
      # (sampled 2026-10-26), and no wallpaper or accent colour changes that.
      # The owner chose to keep it that way (2026-10-26) over turning this off
      # or adding a menu bar tint app; do not propose either again.
      reduceTransparency = zeroAnim;
    };

    # Stage Manager is the fleet's desktop switcher (2026-09-23); Command-
    # backtick stays macOS's next-window-of-this-app (2026-09-26).
    WindowManager = {
      GloballyEnabled                   = true;
      EnableStandardClickToShowDesktop  = false;   # no accidental desktop-reveal recomposite
      # Tiled windows (macOS 15+ edge tiling) meet edge to edge: the margin is
      # decoration on a screen of terminals (2026-09-07).
      EnableTiledWindowMargins          = false;
      # No widgets on the desktop, in Stage Manager or not (2026-09-26); the
      # ones already placed are removed by scripts/desktop-widgets-clear.sh.
      StandardHideWidgets               = true;
      StageManagerHideWidgets           = true;
    };

    # Battery percentage beside the icon (2026-09-07): the number, not a guess
    # from a 20-pixel glyph, when a Mac runs the fleet unplugged.
    controlcenter.BatteryShowPercentage = true;

    # Activity Monitor: all processes, busiest first, window open; read at launch, no FDA.
    ActivityMonitor = {
      ShowCategory   = 100;
      SortColumn     = "CPUUsage";
      SortDirection  = 0;   # descending
      OpenMainWindow = true;
    };

    spaces.spans-displays = false;
    SoftwareUpdate.AutomaticallyInstallMacOSUpdates = true;

    CustomUserPreferences = {
      "com.apple.Spotlight".MenuItemHidden = 1;

      # No .DS_Store on network or USB volumes (2026-09-07): view metadata
      # written into every shared folder is litter for everyone else who mounts
      # it. Local volumes and the cloud mounts (FileProvider, local to macOS)
      # still get theirs, which is where the Finder view state above lives.
      "com.apple.desktopservices" = {
        DSDontWriteNetworkStores = true;
        DSDontWriteUSBStores     = true;
      };
      # TextEdit's three keys used to live here; they are written from the
      # activation block at the bottom of this file instead (2026-09-12), for
      # the reason recorded beside textEditKeys at the top.

      # Require the password immediately after sleep / screensaver kicks in
      # (Jeff Su "First 18 Things" lock-screen item).
      "com.apple.screensaver" = {
        askForPassword      = 1;
        askForPasswordDelay = 0;
      };

      # Animation kill-switches with no typed nix-darwin option; the duration
      # keys come from the durationKeys table at the top of the file.
      "com.apple.finder" = {
        DisableAllAnimations = zeroAnim;

        # Hide the tags UI (neither key has a typed option). ShowRecentTags
        # removes the sidebar's Tags section, an empty FavoriteTagNames clears
        # the coloured row from the File and right-click menus. Tags already on
        # files are NOT deleted — this hides the UI only. Finder reads both at
        # launch, so the first switch needs a one-off `killall Finder`.
        ShowRecentTags   = false;
        FavoriteTagNames = [ ];
      };
      "com.apple.dock" = zeroedDomain "com.apple.dock";
      NSGlobalDomain = zeroedDomain "NSGlobalDomain" // {
        # Language & Region (Jeff Su "First 18 Things"): metric units and a
        # Monday week start (gregorian weekday 2), pinned so a macOS update or
        # stray locale change can't drift them.
        AppleFirstWeekday    = { gregorian = 2; };
        AppleMetricUnits     = 1;
        AppleMeasurementUnits = "Centimeters";
        AppleTemperatureUnit = "Celsius";

        # WebKit's own autocorrect switch (Safari and its web apps: Slack,
        # Jira). On 2026-10-30 the work Mac had NSAutomaticSpellingCorrectionEnabled
        # = 0 and AppKit reported correction off, no app domain set either key,
        # and Safari and the Slack web app still corrected English and Hinglish
        # as typed. No typed nix-darwin option. WebKit reads it at app launch,
        # so a running Safari or web app needs a relaunch to pick it up.
        WebAutomaticSpellingCorrectionEnabled = false;
      };
    };
  } ]);

  # Root and user-context steps alike are idempotent and harmless to re-run:
  # the root Power Nap and Time Machine writes (read first), the sandboxed
  # TextEdit keys (see textEditKeys above), the shared wallpaper, and opt-out
  # cleanup that deletes the duration keys earlier generations wrote (stock
  # state "key absent"). The cleanup runs on EVERY switch of an opt-out host — a one-shot
  # stamp would make the toggle one-way (zeroed -> stock -> zeroed would skip
  # the second cleanup); deleting an absent key is a cheap no-op, and
  # Dock/Finder are bounced only when something was actually removed.
  system.activationScripts.postActivation.text = lib.mkIf config.sc.features.macosDefaults (lib.mkAfter (''
    # Measured 2026-09-20: System Events' still-image API updates WallpaperKit's
    # live choice on macOS 27. It targets every desktop System Events exposes;
    # inactive Spaces need a live check after switching (2026-10-15). System
    # Events needs the logged-in user's Aqua bootstrap, not root's switch context.
    launchctl asuser "$(id -u ${username})" sudo -H -u ${username} bash \
      ${scriptsDir}/set-image-wallpaper.sh \
      "${userHome}/Pictures/Wallpapers/solid-000000.png" --generate-solid 000000 || true

    # Writing AppleInterfaceStyle changes nothing on screen until the next
    # login; System Events (the wallpaper's same Automation grant) switches the
    # live appearance. Read first, so a Mac already dark makes no call.
    launchctl asuser "$(id -u ${username})" sudo -H -u ${username} /usr/bin/osascript \
      -e 'tell application "System Events"' -e 'tell appearance preferences' \
      -e 'if not dark mode then set dark mode to true' -e 'end tell' -e 'end tell' \
      >/dev/null 2>&1 || true

    # The built-in display on "More Space", the largest Retina-scaled mode it
    # offers (1680x1050 on the work Mac's panel), set permanently through
    # CoreGraphics in the user's session. A no-op once it is current, and on a
    # Mac with no built-in display online.
    launchctl asuser "$(id -u ${username})" sudo -H -u ${username} \
      ${pkgs.display-more-space}/bin/display-more-space || true

    # ── Safari web apps (safariWebApps above, scripts/safari-web-apps.sh) ─────
    # In the user's own session like the wallpaper: lsregister talks to that
    # user's LaunchServices. After nix-darwin wrote and restarted the Dock, so
    # the script's own Dock restart is what turns a new app's "?" tile into it.
    launchctl asuser "$(id -u ${username})" sudo -H -u ${username} bash \
      ${scriptsDir}/safari-web-apps.sh /etc/system-config/safari-web-apps.tsv || true

    # ── pmset on battery and AC (root, no FDA; read first, write on a difference)
    # Power Nap off: a Mac asleep away from the dock stops waking for mail,
    # iCloud and updates: less battery, nothing synced until it wakes.
    # Disk sleep at the stock 10 min (issue #268): normal use keeps the power
    # saving, and Stay Awake's `caffeinate -dims` holds PreventDiskIdle while
    # it is on (KVM, agents), which overrides this timer; the personal Mac had 0 set by
    # hand. pmset, not nix-darwin's power.sleep.harddisk, whose systemsetup is
    # FDA-gated on macOS 27 and would fail the switch.
    # Undo: sudo pmset -a powernap 1; sudo pmset -a disksleep 0 (until the next
    # switch writes 10 again).
    sc_pmset_want() {
      local scope
      for scope in b c; do
        if /usr/bin/pmset -g custom | /usr/bin/awk -v s="$scope" -v k="$1" -v v="$2" '
            /^Battery Power:/ { cur = "b" } /^AC Power:/ { cur = "c" }
            cur == s && $1 == k && $2 != v { found = 1 }
            END { exit !found }'; then
          /usr/bin/pmset "-$scope" "$1" "$2" || echo "  WARNING: pmset $1 $2 failed (-$scope), skipped"
        fi
      done
    }
    sc_pmset_want powernap 0
    sc_pmset_want disksleep 10

    # ── No "back up to this disk?" prompt on a new drive (system domain, root) ─
    # Here, not CustomSystemPreferences: the plist is TCC-protected, and a refused
    # write in nix-darwin's unguarded defaults step would abort the switch.
    # Undo: sudo defaults delete /Library/Preferences/com.apple.TimeMachine DoNotOfferNewDisksForBackup
    tmPlist=/Library/Preferences/com.apple.TimeMachine
    [ "$(/usr/bin/defaults read "$tmPlist" DoNotOfferNewDisksForBackup 2>/dev/null)" = 1 ] \
      || /usr/bin/defaults write "$tmPlist" DoNotOfferNewDisksForBackup -bool true \
      || echo "  WARNING: Time Machine new-disk prompt not suppressed; likely Full Disk Access (grant-fda) — skipped"

    # ── TextEdit's sandboxed preferences (hosts/common/defaults.nix) ──────────
    sudo -H -u ${username} bash -c '
      textEditFailed=0
      ${textEditCmds}
      [ "$textEditFailed" = 0 ] \
        || echo "  WARNING: TextEdit preferences need Full Disk Access (grant-fda) — skipped"
    '
  '' + lib.optionalString zeroAnim ''

    # ── Zeroed animations: bounce Dock and Finder ONCE (PR #30 review, F8) ────
    # The opt-OUT branch below relaunches both when it deletes a key, and the
    # opt-IN path had no counterpart: com.apple.finder DisableAllAnimations and
    # the springboard duration keys are read at LAUNCH, so the switch that
    # first turns this on delivered partial parity until the next logout, which
    # is exactly the half-applied state this whole change set out to remove.
    #
    # Stamped rather than unconditional, because this repo does not bounce two
    # apps on every switch for nothing; and removed again by the opt-out branch,
    # so the toggle stays two-way (zeroed -> stock -> zeroed re-bounces).
    #
    # ACCEPTED COST (PR #30 delta review, D5): the stamp does not exist yet on a
    # host that was ALREADY zeroed, so the first switch after this lands bounces
    # Dock and Finder once there too -- on the work Mac, which has been zeroed
    # for months and needs nothing. One relaunch, once, closing whatever Finder
    # windows are open mid-switch. Seeding the stamp by reading every declared
    # key back would be more code and more ways to be wrong than the thing it
    # saves.
    sudo -H -u ${username} bash -c '
      stamp="$HOME/.cache/system-config/zero-animations.applied"
      if [ ! -f "$stamp" ]; then
        /bin/mkdir -p "$(/usr/bin/dirname "$stamp")"
        /usr/bin/touch "$stamp"
        /usr/bin/killall Dock 2>/dev/null || true
        /usr/bin/killall Finder 2>/dev/null || true
        echo "  Zeroed animations applied (Dock/Finder relaunched so the launch-read keys take)"
      fi
    '
  '' + lib.optionalString (!zeroAnim) ''

    # ── Restore stock animations (appearance.zeroAnimations = false) ──────────
    sudo -H -u ${username} bash -c '
      /bin/rm -f "$HOME/.cache/system-config/zero-animations.applied"
      deleted=0
      ${deleteCmds}
      if [ "$deleted" -gt 0 ]; then
        killall Dock 2>/dev/null || true
        killall Finder 2>/dev/null || true
        echo "  Stock animations restored ($deleted zeroed duration keys removed; Dock/Finder relaunched)"
      fi
    '
  ''));
  };
}
