# labelPrefix: the owner's reverse-DNS prefix (hosts/owner.nix), under which
# this configuration names what it builds itself. No default: a bundle built
# under a prefix nobody declared would be somebody else's name.
{ labelPrefix }:
final: prev: {
  # No `libplist.overrideAttrs { doCheck = false; }` any more (removed
  # 2026-10-07). nixpkgs already ships libplist with doCheck = false, so the
  # override produced the very same store path and did nothing -- but the day
  # nixpkgs turned the checks on, it would have forked libplist and every
  # dependant (libimobiledevice is in both closures) off cache.nixos.org and
  # compiled the chain on each Mac. An override that can only ever cost a
  # local build is not worth keeping for a failure nobody has seen here.

  # Puts the built-in display on "More Space" (helpers/display-more-space.m),
  # run by the switch's post-activation in the user's session.
  display-more-space = prev.stdenv.mkDerivation {
    pname = "display-more-space";
    version = "1.0.0";
    src = ../helpers/display-more-space.m;
    dontUnpack = true;
    buildPhase = ''
      $CC -fobjc-arc -framework Foundation -framework CoreGraphics "$src" -o display-more-space
    '';
    installPhase = ''
      install -Dm755 display-more-space "$out/bin/display-more-space"
    '';
    meta.platforms = prev.lib.platforms.darwin;
  };

  # Clamshell audio routing (helpers/audio-route.m), run straight from the
  # store: setting a default audio device needs no TCC grant, so there is no
  # code requirement to keep stable across rebuilds.
  # The bundle exists for LSUIElement (no Dock icon under NSApplication); the
  # bin link is for `audio-route --status` from a shell.
  # Its identifier is the declared label prefix's, like its agent's label
  # (hosts/common/home/services.nix). Until 2026-12-04 a prefix was typed
  # here; the declared one equals it, so the derivation did not change
  # (issue #365).
  audio-route = prev.stdenv.mkDerivation {
    pname = "audio-route";
    version = "1.0.0";
    src = ../helpers/audio-route.m;
    dontUnpack = true;
    buildPhase = ''
      $CC -fobjc-arc -fblocks -framework AppKit -framework CoreAudio -framework IOKit \
        "$src" -o audio-route
    '';
    # The routing policy is a pure function; its cases run without touching
    # the audio HAL, so a policy regression fails the build.
    doCheck = true;
    checkPhase = ''
      ./audio-route --self-test
    '';
    installPhase = ''
      app="$out/Applications/Audio Route.app"
      mkdir -p "$app/Contents/MacOS" "$out/bin"
      cp audio-route "$app/Contents/MacOS/audio-route"
      ln -s "$app/Contents/MacOS/audio-route" "$out/bin/audio-route"
      cat > "$app/Contents/Info.plist" <<'PLIST'
      <?xml version="1.0" encoding="UTF-8"?>
      <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
      <plist version="1.0"><dict>
        <key>CFBundleExecutable</key><string>audio-route</string>
        <key>CFBundleIdentifier</key><string>${labelPrefix}.audio-route</string>
        <key>CFBundleName</key><string>Audio Route</string>
        <key>CFBundlePackageType</key><string>APPL</string>
        <key>CFBundleShortVersionString</key><string>1.0.0</string>
        <key>LSMinimumSystemVersion</key><string>15.0</string>
        <key>LSUIElement</key><true/>
      </dict></plist>
      PLIST
    '';
    # Seal the bundle after the Darwin fixup's linker-signing.
    postFixup = ''
      /usr/bin/codesign --force --deep --sign - --timestamp=none \
        "$out/Applications/Audio Route.app"
    '';
    meta = with prev.lib; {
      description = "Route default audio to Bluetooth, USB or the display while the lid is closed";
      license = licenses.mit;
      platforms = platforms.darwin;
      mainProgram = "audio-route";
      maintainers = [ ];
    };
  };

  # Starts a program as its own responsible process for macOS privacy checks
  # (helpers/disclaim-exec.c says why and what was measured). claude-launch
  # runs Claude Code through it, so a session in a tmux pane answers to
  # ClaudeCode.app's own signature instead of to the tmux binary in the store.
  # The helper's own signature does not matter: it replaces itself with the
  # program it starts.
  disclaim-exec = prev.stdenv.mkDerivation {
    pname = "disclaim-exec";
    version = "1.0.0";
    src = ../helpers/disclaim-exec.c;
    dontUnpack = true;
    buildPhase = ''
      $CC -O2 -Wall -Wextra -Werror "$src" -o disclaim-exec
    '';
    installPhase = ''
      install -Dm755 disclaim-exec "$out/bin/disclaim-exec"
    '';
    meta = with prev.lib; {
      description = "Exec a program as its own responsible process for macOS privacy checks";
      license = licenses.mit;
      platforms = platforms.darwin;
      mainProgram = "disclaim-exec";
      maintainers = [ ];
    };
  };

  # The executable of every identity app (helpers/identity-host.c says why and
  # what was measured; hosts/common/identity-apps.nix builds the apps). It
  # stays alive as the parent of the tool it hosts, so its own signature is
  # the identity: the copy in an installed app is signed with this Mac's local
  # identity by scripts/identity-install.sh, never used from the store.
  identity-host = prev.stdenv.mkDerivation {
    pname = "identity-host";
    version = "1.0.0";
    src = ../helpers/identity-host.c;
    dontUnpack = true;
    # A header that defines sealed_list, for the app of a restricted identity
    # (hosts/common/identity-apps.nix overrides it): that build runs only the
    # commands in it. Without one this runs whatever it is given.
    sealedHeader = null;
    buildPhase = ''
      $CC -O2 -Wall -Wextra -Werror ''${sealedHeader:+-DIDENTITY_SEALED -include "$sealedHeader"} "$src" -o identity-host
    '';
    # What the apps rely on, on the bytes that ship: a usage error is 64 and a
    # hosted program's status comes back.
    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck
      rc=0; $out/bin/identity-host 2>/dev/null || rc=$?
      [ "$rc" = 64 ] || { echo "usage exit was $rc, not 64" >&2; exit 1; }
      rc=0; $out/bin/identity-host /bin/sh -c 'exit 7' 2>/dev/null || rc=$?
      if [ -n "''${sealedHeader:-}" ]; then
        [ "$rc" = 126 ] || { echo "a sealed build answered $rc to a command that is not on its list, not 126" >&2; exit 1; }
      else
        [ "$rc" = 7 ] || { echo "a hosted exit 7 came back as $rc" >&2; exit 1; }
      fi
      runHook postInstallCheck
    '';
    installPhase = ''
      install -Dm755 identity-host "$out/bin/identity-host"
    '';
    meta = with prev.lib; {
      description = "Host a program as the child of a process that is its own responsible process for macOS privacy checks";
      license = licenses.mit;
      platforms = platforms.darwin;
      mainProgram = "identity-host";
      maintainers = [ ];
    };
  };

  # Adds one generic-password Keychain item from STDIN (helpers/keychain-put.m)
  # for claude-auth --restore: `security -i` cuts a command line past about
  # 4 KB (measured 2026-10-26) and `security add-generic-password -X` would
  # put the secret in argv. A few seconds of clang.
  keychain-put = prev.stdenv.mkDerivation {
    pname = "keychain-put";
    version = "1.0.0";
    src = ../helpers/keychain-put.m;
    dontUnpack = true;
    buildPhase = ''
      $CC -fobjc-arc -framework Foundation -framework Security "$src" -o keychain-put
    '';
    installPhase = ''
      install -Dm755 keychain-put "$out/bin/keychain-put"
    '';
    meta = with prev.lib; {
      description = "Add a generic-password Keychain item whose password arrives on stdin";
      license = licenses.mit;
      platforms = platforms.darwin;
      mainProgram = "keychain-put";
      maintainers = [ ];
    };
  };

  # pam_reattach 1.3's ignore_ssh loop runs to sizeof(ssh_env_vars), 24 on
  # arm64, over a three-element array: an out-of-bounds read inside setuid
  # sudo, harmless today only because the overrun lands in zero padding of
  # this link (PR #215 review, L1). Bound it by the element count;
  # --replace-fail stops the build if upstream ever changes the line.
  pam-reattach = prev.pam-reattach.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace src/pam.c --replace-fail \
        'i < sizeof(ssh_env_vars);' 'i < sizeof(ssh_env_vars) / sizeof(ssh_env_vars[0]);'
    '';
  });

  # A sudo the owner's phone may approve (helpers/pam_fleet_approve.m,
  # sc.features.phoneApproval, docs/phone-approval.md). Built like the Watch
  # module above all with stdenv's clang and SDK, and checked on the bytes
  # that ship: a module that will not load fails every sudo. The load check is
  # the Watch module's, which the activation guard already runs on every
  # module sudo_local names.
  pam-fleet-approve = prev.stdenv.mkDerivation {
    pname = "pam-fleet-approve";
    version = "1.0.0";
    src = ../helpers/pam_fleet_approve.m;
    dontUnpack = true;
    buildPhase = ''
      $CC -Wall -Wextra -Werror -O2 -bundle -fvisibility=hidden \
        "$src" -o pam_fleet_approve.so \
        -framework Security -framework CoreFoundation
    '';
    installPhase = ''
      mkdir -p $out/lib/pam
      cp pam_fleet_approve.so $out/lib/pam/pam_fleet_approve.so
    '';
    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck
      so=$out/lib/pam/pam_fleet_approve.so
      exports=$(nm -gU "$so" | awk '{print $NF}' | sort | tr '\n' ' ')
      [ "$exports" = "_pam_sm_authenticate _pam_sm_setcred " ] || { echo "unexpected exports: $exports" >&2; exit 1; }
      if grep -q /nix/store "$so"; then echo "store reference in the module" >&2; exit 1; fi
      ${final.pam-watchid-local}/libexec/pam_watchid_local_load "$so"
      runHook postInstallCheck
    '';
    meta.platforms = prev.lib.platforms.darwin;
  };

  # `remote-access approver` from files root alone can change: the owner runs it
  # with sudo, and ~/.local/bin is theirs to write (docs/phone-approval.md).
  # In the system profile only with sc.features.phoneApproval.
  fleet-approver = final.runCommandLocal "fleet-approver" { pname = "fleet-approver"; } ''
    mkdir -p $out/bin $out/libexec/fleet-approver
    cd $out/libexec/fleet-approver
    cp ${../scripts/fleet-approver.sh} fleet-approver
    cp ${../scripts/remote-access.sh} remote-access.sh
    cp -R ${../scripts/lib} lib
    chmod 755 fleet-approver
    ln -s ../libexec/fleet-approver/fleet-approver $out/bin/fleet-approver
  '';

  # The Apple Watch line of /etc/pam.d/sudo_local (hosts/common/sudo.nix): an
  # Objective-C PAM module that asks LocalAuthentication itself, with a bound
  # on the wait, behind a guard that answers PAM_IGNORE for any session that
  # is not a local graphical one with a controlling terminal, or whose PAM
  # user does not own the console (helpers/pam_watchid_local.m says why;
  # test/watch-auth/run-all.sh drives every path against a stand-in
  # LAContext). Until PR #215's second review it dlopen'd nixpkgs'
  # pam_watchid patched for the timeout, which forked that Swift package off
  # cache.nixos.org: 56 extra store paths to build it (1.52 GiB download, 6.1
  # GiB unpacked), again on most nixpkgs bumps. This is stdenv's clang and
  # SDK: nothing outside stdenv to fetch, and nothing
  # in the store at run time but itself.
  pam-watchid-local = prev.stdenv.mkDerivation {
    pname = "pam-watchid-local";
    version = "2.0.0";
    src = ../helpers/pam_watchid_local.m;
    # The load check (helpers/pam_watchid_local_load.c): installCheckPhase below,
    # test/watch-auth, `pending` and sudo.nix's activation guard all run this
    # one binary, on pam_reattach too (`--resolve-only`).
    loader = ../helpers/pam_watchid_local_load.c;
    dontUnpack = true;
    buildPhase = ''
      $CC -fobjc-arc -Wall -Wextra -Werror -O2 -bundle -fvisibility=hidden \
        "$src" -o pam_watchid_local.so \
        -framework Foundation -framework LocalAuthentication -framework Security
      $CC -Wall -Wextra -Werror -O2 "$loader" -o pam_watchid_local_load
    '';
    installPhase = ''
      mkdir -p $out/lib/pam $out/libexec
      cp pam_watchid_local.so $out/lib/pam/pam_watchid_local.so
      cp pam_watchid_local_load $out/libexec/pam_watchid_local_load
    '';
    # Fails the build rather than the next sudo: only the two PAM entry points
    # are exported, LocalAuthentication is linked from /System, the test
    # stand-in is not compiled in, nothing points into the store, and the
    # module loads and answers (review round 3, M1): Apple's PAM fails all of
    # sudo, NOPASSWD rules included, when a module it names will not load,
    # and the nm and otool checks cannot see a symbol that will not resolve
    # (measured: a call to an undefined function linked with
    # `-undefined dynamic_lookup` passes them and fails here). It runs as the
    # install check, after fixupPhase has stripped both binaries and signed
    # them again, so it tests the bytes that ship (review round 4, L2). A
    # failure fails the whole system build on the Mac that builds it, so that
    # Mac keeps the generation it has, which is the safe outcome; the way
    # through is `sc.features.sudoTouchId = false` and
    # `sc.features.watchIdSudo = false` for that host
    # (hosts/common/sudo.nix; `watchIdSudo = false` alone keeps this module
    # in the closure, because the activation guard's load check is built from
    # it, 2026-12-20). A module that stops loading later (a macOS
    # update after the build) is the activation guard's to catch.
    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck
      so=$out/lib/pam/pam_watchid_local.so
      load=$out/libexec/pam_watchid_local_load
      exports=$(nm -gU "$so" | awk '{print $NF}' | sort | tr '\n' ' ')
      [ "$exports" = "_pam_sm_authenticate _pam_sm_setcred " ] || { echo "unexpected exports: $exports" >&2; exit 1; }
      otool -L "$so" | grep -q '^[[:space:]]*/System/Library/Frameworks/LocalAuthentication.framework/'
      if grep -q TestLAContext "$so"; then echo "test stand-in compiled in" >&2; exit 1; fi
      if grep -q /nix/store "$so" "$load"; then echo "store reference in the module" >&2; exit 1; fi
      "$load" "$so"
      runHook postInstallCheck
    '';
    meta = with prev.lib; {
      description = "Apple Watch for sudo, bounded, for the console user's local graphical sessions only; remote sudo falls through to the password";
      license = licenses.mit;
      platforms = platforms.darwin;
      maintainers = [ ];
    };
  };

  # Replace nixpkgs's `nixosOptionsDoc` with an empty-output stub. The original
  # constructs the inner "options.json" via builtins.toFile/builtins.derivation
  # in a way that pulls in the nixpkgs source path without proper Nix string
  # context — which fires this warning every eval:
  #   Using 'builtins.derivation' to create a derivation named 'options.json'
  #   that references the store path '...nixpkgs source...' without a proper context.
  # We never build nix-darwin's manual or read the generated options docs, so
  # returning empty derivations is safe. We additionally disable the consumers
  # of these outputs (`documentation.{doc,man,info}.enable`) below so nothing
  # tries to realize the empty payloads — system man pages from packages
  # remain available via `programs.man.enable` (forced true).
  nixosOptionsDoc = _: {
    optionsCommonMark = final.emptyDirectory;
    optionsJSON       = final.emptyDirectory;
    optionsAsciiDoc   = final.emptyDirectory;
    optionsDocBook    = final.emptyDirectory;
    optionsNix        = { };
  };

  # xcodes, upstream's release zip: the DAY-ONE copy only. Apple retired
  # appstoreconnect.apple.com/olympus/v1/app/config on 2026-09-10, and every
  # xcodes release up to 2.0.3 died on a fresh sign-in decoding the 404's HTML
  # page (measured 2026-09-13 on a factory guest); XcodesOrg/xcodes PR 492
  # fixed it, and until a release carried it this overlay pinned a fork build
  # (the owner's fork of xcodes, branch fleet/2.0.3-pr492). 2.1.0 (2026-09-14)
  # contains that commit (compare 2c6263c...2.1.0: ahead 2, behind 0), is one
  # universal Mach-O at the zip root signed by Developer ID team ZU6GR6B2FY,
  # and replaced the fork on 2026-10-26; 2.2.1 since 2026-12-02 (the hash is
  # the sha256 digest GitHub publishes for that release's xcodes.zip, same
  # team). nixpkgs' Swift 5.10 still cannot build xcodes 2.x, hence a release
  # binary rather than a source build.
  #
  # Pinned, because a Nix source must be: this copy exists for a fresh Mac's
  # first switch, whose fetch-installers and xcode-signin run before
  # tools-update has ever put the latest release in ~/.local/bin. From then on
  # both scripts prefer that copy, which tools-update moves to every new
  # release, so this pin never decides which xcodes a later switch runs.
  xcodes = prev.stdenv.mkDerivation rec {
    pname = "xcodes";
    version = "2.2.1";

    src = prev.fetchurl {
      url = "https://github.com/XcodesOrg/xcodes/releases/download/${version}/xcodes.zip";
      hash = "sha256-t+YKCV3LpCNaRjTmyZbbt7u2XjtYDHnD7X61zwLlfOM=";
    };

    nativeBuildInputs = [ prev.unzip prev.makeWrapper ];
    sourceRoot = ".";
    dontBuild = true;

    # aria2 on PATH the way nixpkgs' derivation wraps it: without it xcodes
    # falls back to urlSession and says so ("for faster downloads install
    # aria2"), measured 2026-09-13 on the guest's first 3.5 GB download.
    installPhase = ''
      mkdir -p $out/bin
      cp xcodes $out/bin/xcodes
      chmod +x $out/bin/xcodes
      wrapProgram $out/bin/xcodes --prefix PATH : ${prev.aria2}/bin
    '';

    meta = with prev.lib; {
      description = "Manage the Xcodes installed on a Mac (Apple ID sign-in included)";
      homepage = "https://github.com/XcodesOrg/xcodes";
      license = licenses.mit;
      platforms = [ "aarch64-darwin" ];
      maintainers = [ ];
    };
  };

  # imessage-exporter and kubectl-argo-rollouts are not built here any more
  # (2026-10-26): both were upstream release binaries pinned by version and
  # hash, so `nix flake update` never moved them (kubectl-argo-rollouts sat at
  # 1.9.0 against 1.10.1). tools-update.sh installs each one's latest GitHub
  # release into ~/.local/bin, checked against the sha256 digest GitHub
  # publishes for the asset; the exporter only on the hosts that declare the
  # Messages backup.

  # pymobiledevice3 is not built here any more (2026-10-07): tools-update.sh
  # installs the latest PyPI release with `uv tool`, prebuilt wheels and all.
  # The python313 package-set override that used to sit here (pyimg4 with a
  # relaxed asn1 bound, qh3 held at 1.9.4 and rebuilt from Rust, and
  # pymobiledevice3 itself from the former pmd3 input) forked those packages off
  # cache.nixos.org, so every Mac compiled them, and the pin could not move
  # past v9.13.2 for want of nixpkgs dependencies. See the tools-update block.
}
