# The Android components the maintainer's checkouts still pin, for the two
# shipped roles only (2026-12-27: until then every Mac with androidSdk on
# downloaded them, NDK 21.4 alone ~780 MiB). Drop an entry once no checkout
# names it.
{ lib, ... }: {
  imports = [ ../common/android.nix ];

  # The NDK is the UNPATCHED ask of one checkout and its patch moves it to 29;
  # both stay so the import works either side of that patch.
  mobile.android = {
    extraPlatforms = lib.mkDefault [ "36" ];
    extraBuildTools = lib.mkDefault [ "36.0.0" ];
    extraNdks = lib.mkDefault [ "21.4.7075529" ];
  };
}
