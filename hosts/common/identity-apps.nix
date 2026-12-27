# The identity apps (sc.features.identities; docs/permissions.md): one
# `<name>.app` per entry of sc.identities, and a table of them for the scripts.
#
#   $out/Applications/<name>.app   Info.plist, the icon, and
#                                  helpers/identity-host.c as its executable
#   $out/identities.tsv            key <TAB> bundle id <TAB> flags <TAB> name, a
#                                  line each (flags: `restricted`, `sessions`,
#                                  comma separated, or `-`)
#
# Not a module: a function, so that the system side (paths-env.nix, which
# tells the scripts where this is) and the home side (activation.nix, which
# installs it) get the same derivation without one module reading an option
# the other declares. It answers null where the toggle is off or the package
# set has no identity-host (somebody else's `pkgs`).
#
# NOTHING HERE IS SIGNED. The store copy is only the source:
# scripts/identity-install.sh copies each app to /Applications/Fleet and signs
# that copy with this Mac's local identity, which a build cannot reach. An
# ad hoc signature made here would be useless anyway: its requirement is the
# cdhash, so a grant made to it would die at the next build
# (scripts/lib/local-codesign.sh has the measurement).
#
# THE ICON. An .svg is rendered by librsvg at the seven sizes an icon file
# holds and packed by helpers/icns-pack.py; /usr/bin/iconutil does not exist
# inside a build. An .icns is taken as it is.
#
# A RESTRICTED IDENTITY (sc.identities.<key>.restricted; `fleet` as shipped)
# gets an executable of its own, compiled with the list of what it may run
# (helpers/identity-host.c says why the list is in the executable). The list
# is read off the launchd agents themselves, so it cannot drift from them:
# every enabled agent whose arguments begin `identity-run <key>` gives the rest
# of its arguments and its EnvironmentVariables. Each command must be a file in
# the store, which is why hosts/common/home/services.nix names those agents'
# scripts by store path; an agent that names one anywhere else stops the
# build here. One more line is the folder check of `privacy grant <key>
# --check`, which has to read inside the app. Contents/Resources/
# allowed-commands is the same list for a person to read; the app does not
# read it. Both sides pass the same agents (the system side through
# home-manager's users), so both get the same derivation. Because the scripts'
# store path changes with every change to this repository, so does this app:
# it is signed again at that switch, with the same requirement.
#
# build-digest: a digest of the bundle's own files, inside the bundle. The
# installer compares the store's with the installed copy's, which is how an
# installed app whose content did not change is left untouched (signing
# rewrites the executable, so the files themselves cannot be compared).
{ lib, pkgs, sc, agents ? { }, scriptsDir ? null }:
if !(sc.features.identities && pkgs ? identity-host) then null else
let
  orElse = d: v: if v == null then d else v;
  wrapped = key: lib.concatMap (a:
    let
      c = a.config or { };
      pa = orElse [ ] (c.ProgramArguments or null);
    in lib.optional ((a.enable or false) && lib.length pa > 2
        && lib.hasSuffix "/identity-run" (lib.head pa) && lib.elemAt pa 1 == key)
      { argv = lib.drop 2 pa; env = orElse { } (c.EnvironmentVariables or null); })
    (lib.attrValues agents);
  # The folder check, with and without somebody there to answer macOS
  # (scripts/privacy.sh decides which outside the app, where the terminal is).
  commandsOf = key: wrapped key ++ lib.optionals (scriptsDir != null) [
    { argv = [ "${scriptsDir}/privacy.sh" "probe-folders" key ]; env = { }; }
    { argv = [ "${scriptsDir}/privacy.sh" "probe-folders" key "attended" ]; env = { }; }
  ];
  plain = w: builtins.match "[^[:cntrl:]]*" w != null;
  sealedText = key: lib.concatMapStrings (c:
    assert lib.assertMsg (lib.hasPrefix "${builtins.storeDir}/" (lib.head c.argv))
      "sc.identities.${key} is restricted, and an agent that goes through `identity-run ${key}` runs ${lib.head c.argv}: a restricted app runs only files in the Nix store (name the script by its store path)";
    assert lib.assertMsg (lib.all plain (c.argv ++ lib.attrValues (lib.mapAttrs (_: toString) c.env)))
      "sc.identities.${key}: a command sealed into the app holds a tab, a newline or another control character (${lib.head c.argv})";
    lib.concatStringsSep "\t" c.argv + "\n"
      + lib.concatStrings (lib.mapAttrsToList (n: v: " ${n}=${toString v}\n") c.env))
    (commandsOf key);
  # JSON's string escapes are C's for everything the check above lets through.
  sealedHeader = key: pkgs.writeText "identity-${key}-sealed.h" ''
    static const char sealed_list[] = ${builtins.toJSON (sealedText key)};
  '';
  hostFor = key: id:
    if id.restricted then pkgs.identity-host.overrideAttrs (_: { sealedHeader = sealedHeader key; })
    else pkgs.identity-host;
  flagsOf = id: let f = lib.optional id.restricted "restricted" ++ lib.optional id.claudeSessions "sessions";
    in if f == [ ] then "-" else lib.concatStringsSep "," f;
  usage = name: what: "A program running in ${name} wants ${what}.";
  plist = id: pkgs.writeText "Info.plist" (lib.generators.toPlist { escape = true; } {
    CFBundleExecutable = id.name;
    CFBundleIdentifier = id.bundleId;
    CFBundleName = id.name;
    CFBundleDisplayName = id.name;
    CFBundlePackageType = "APPL";
    CFBundleInfoDictionaryVersion = "6.0";
    CFBundleShortVersionString = "1.0.0";
    CFBundleVersion = "1";
    CFBundleIconFile = "AppIcon";
    LSMinimumSystemVersion = "13.0";
    # Never in the Dock: it hosts a command and draws nothing.
    LSUIElement = true;
    # macOS shows these when a hosted program first asks, and refuses without
    # asking where the responsible app declares none (Terminal carries the
    # same set for the same reason).
    NSAppleEventsUsageDescription = usage id.name "to control another app";
    NSDesktopFolderUsageDescription = usage id.name "to use files on your Desktop";
    NSDocumentsFolderUsageDescription = usage id.name "to use files in your Documents folder";
    NSDownloadsFolderUsageDescription = usage id.name "to use files in your Downloads folder";
    NSRemovableVolumesUsageDescription = usage id.name "to use files on a removable volume";
    NSNetworkVolumesUsageDescription = usage id.name "to use files on a network volume";
    NSFileProviderDomainUsageDescription = usage id.name "to use files kept by a cloud storage app";
    NSSystemAdministrationUsageDescription = usage id.name "to change system settings";
    NSLocalNetworkUsageDescription = usage id.name "to find and reach devices on your local network";
    NSCalendarsUsageDescription = usage id.name "to use your calendars";
    NSRemindersUsageDescription = usage id.name "to use your reminders";
    NSContactsUsageDescription = usage id.name "to use your contacts";
    NSPhotoLibraryUsageDescription = usage id.name "to use your photo library";
    NSCameraUsageDescription = usage id.name "to use the camera";
    NSMicrophoneUsageDescription = usage id.name "to use the microphone";
    NSBluetoothAlwaysUsageDescription = usage id.name "to use Bluetooth";
  });
  sizes = [ 16 32 64 128 256 512 1024 ];
  # By path, not as a build input: an input brings librsvg's headers and
  # those of everything it links (a dozen -dev outputs fetched to draw three
  # pictures, measured 2026-12-28).
  rsvg = "${lib.getBin pkgs.librsvg}/bin/rsvg-convert";
  icon = id:
    if lib.hasSuffix ".icns" (toString id.icon) then ''
      cp ${id.icon} "$app/Contents/Resources/AppIcon.icns"
    '' else ''
      ${lib.concatMapStringsSep "\n" (s: ''${rsvg} -w ${toString s} -h ${toString s} ${id.icon} -o "icon-${toString s}.png"'') sizes}
      ${pkgs.python3}/bin/python3 ${../../helpers/icns-pack.py} "$app/Contents/Resources/AppIcon.icns" \
        ${lib.concatMapStringsSep " " (s: "${toString s}=icon-${toString s}.png") sizes}
    '';
  app = key: id: ''
    app="$out/Applications/"${lib.escapeShellArg "${id.name}.app"}
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    install -m755 ${hostFor key id}/bin/identity-host "$app/Contents/MacOS/"${lib.escapeShellArg id.name}
    install -m644 ${plist id} "$app/Contents/Info.plist"
    ${lib.optionalString id.restricted ''install -m644 ${pkgs.writeText "allowed-commands" (sealedText key)} "$app/Contents/Resources/allowed-commands"''}
    ${icon id}
    ( cd "$app" && find . -type f | LC_ALL=C sort | while IFS= read -r f; do
        printf '%s  %s\n' "$(sha256sum < "$f" | cut -d' ' -f1)" "$f"
      done | sha256sum | cut -d' ' -f1 ) > build-digest
    install -m644 build-digest "$app/Contents/Resources/build-digest"
    printf '%s\t%s\t%s\t%s\n' ${lib.escapeShellArgs [ key id.bundleId (flagsOf id) id.name ]} >> "$out/identities.tsv"
  '';
in pkgs.runCommand "fleet-identities" { meta.platforms = lib.platforms.darwin; } ''
  mkdir -p "$out/Applications"
  : > "$out/identities.tsv"
  ${lib.concatStrings (lib.mapAttrsToList app sc.identities)}
''
