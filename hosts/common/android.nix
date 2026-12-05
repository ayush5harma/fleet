# Android SDK / NDK / platform-tools — shared by ALL hosts.
#
# Provides `adb`, `fastboot`, `sdkmanager`, the latest platform + build-tools,
# and the NDK everywhere. The genuinely heavy, multi-GB pieces — the emulator
# and a system image — are gated behind `mobile.android.withEmulator` and stay
# OFF by default (the disks run tight). No host currently enables it; the gate
# stays for the day device-less testing needs it again.
#
# `androidenv.androidPkgs` exposes whatever the locked nixpkgs rev ships (a
# `platformVersions` list, a single-element `build-tools` list, an `ndk-bundle`
# derivation); we take the highest of each, so `nix-update` + `nix-switch` roll
# platform, build-tools and NDK forward in lockstep. Latest alone is not enough:
# the SDK must be a SUPERSET of every component the ~/Github checkouts pin, or
# AGP tries to *install* the missing one, dies on the read-only store ("The SDK
# directory is not writable") and takes the whole Gradle import — and an
# editor's Java classpath — with it. Hence the legacy pins below, which include
# the talkback pins (NDK 21.4.7075529 is the UNPATCHED ask, DF_patches/0004
# moves it to 29; both stay so the import works either side of that patch).
#
# The SDK comes from `pkgsAndroid`, the main nixpkgs imported without the
# overlay (flake.nix, input `nixpkgs-android`, which follows `nixpkgs` since
# 2026-10-26). It is unfree and never cached, so a switch that moves nixpkgs
# rebuilds it locally, multi-GiB; "latest" below is the latest nixpkgs ships.
{ pkgs, pkgsAndroid, lib, config, ... }: let
  cfg = config.mobile.android;

  androidPkgs      = pkgsAndroid.androidenv.androidPkgs;
  latestPlatform   = toString (lib.foldl' (a: b: if b > a then b else a) 0 androidPkgs.platformVersions);
  latestBuildTools = lib.removePrefix "android-sdk-build-tools-" (builtins.head androidPkgs.build-tools).name;
  latestNdk        = lib.removePrefix "android-sdk-ndk-" androidPkgs.ndk-bundle.name;

  # Pinned by checkouts still off the newest release. Drop an entry once no
  # ~/Github project references it — each is a permanent store resident (NDK
  # 21.4 alone is ~780 MiB).
  legacyPlatforms  = [ "36" ];            # talkback: shared.gradle compileSdkVersion 36
  legacyBuildTools = [ "36.0.0" ];        # talkback: flake.nix buildToolsVersions
  legacyNdks       = [ "21.4.7075529" ];  # talkback: braille/{brltty,translate} unpatched

  androidSdk = pkgsAndroid.androidenv.composeAndroidPackages ({
    platformVersions   = lib.unique ([ latestPlatform ]   ++ legacyPlatforms);
    buildToolsVersions = lib.unique ([ latestBuildTools ] ++ legacyBuildTools);
    includeNDK         = true;
    ndkVersions        = lib.unique ([ latestNdk ]        ++ legacyNdks);
    # platform-tools (adb/fastboot) and cmdline-tools (sdkmanager): no flag needed.
    extraLicenses = [
      "android-googletv-license"
      "android-sdk-arm-dbt-license"
      "android-sdk-license"
      "android-sdk-preview-license"
      "google-gdk-license"
      "intel-android-extra-license"
      "intel-android-sysimage-license"
      "mips-android-sysimage-license"
    ];
  } // lib.optionalAttrs cfg.withEmulator {
    # The multi-GB extras — opt-in per host, currently enabled NOWHERE.
    #
    # NOT usable for rooting: that rewrites ramdisk.img IN PLACE inside the
    # system-image directory (Magisk's own cpio sequence, deliberately NOT
    # rootAVD) and everything here lands in the read-only Nix store, so a
    # rooted emulator needs its own writable SDK root under ~/.local/share and
    # this option stays off for it (the retired photo pipeline's rooted tablet
    # was built that way). Still the right switch for an ordinary, unrooted,
    # device-less test emulator.
    #
    # google_apis, NOT google_apis_playstore: the Play-Store images since API
    # 30 carry stronger verified-boot/Play-Integrity that resists ramdisk
    # patching and defeats device spoofing. google_apis still ships Google Play
    # SERVICES (so Google Photos backup works); only the Play Store app is
    # absent. arm64 runs natively on Apple Silicon via HVF.
    includeEmulator     = true;
    includeSystemImages = true;
    systemImageTypes    = [ "google_apis" ];
    abiVersions         = [ "arm64-v8a" ];
  });

  sdkRoot = "${androidSdk.androidsdk}/libexec/android-sdk";
in {
  options.mobile.android = {
    withEmulator = lib.mkEnableOption
      "the Android emulator + system image (multi-GB; currently no host)";
  };

  # sc.features.androidSdk (hosts/common/sc.nix); the SDK above is lazy, so
  # a Mac with it off never builds it.
  config = lib.mkIf config.sc.features.androidSdk {
    environment.systemPackages = [
      pkgs.android-tools     # standalone adb/fastboot on PATH, so no shell has
                             # to prepend platform-tools/ for the basics
      androidSdk.androidsdk
    ];

    environment.variables = {
      ANDROID_HOME     = sdkRoot;
      ANDROID_SDK_ROOT = sdkRoot;
      ANDROID_NDK_ROOT = "${sdkRoot}/ndk/${latestNdk}";
    };
  };
}
