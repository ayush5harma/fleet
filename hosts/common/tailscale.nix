# Tailscale: the PERSONAL mesh (2026-09-26), beside the corporate NetBird.
#
# Why a second mesh. NetBird on this fleet is the employer's (management and
# signal on its servers, supplemental DNS for its internal domain): the
# work network, and not a place for personal devices. The personal route was
# built on Tailscale instead -- a spare Pixel at home is the relay that
# SSH-unlocks FileVault after a smart-plug cold boot (the ISP's router has no VPN
# server and the line is behind CGNAT, so only an outbound-only mesh reaches in),
# and the iPhone reaches the Pixel over it. This puts the Mac on the same
# tailnet, so the phone has one fixed 100.x address for it at home and away.
#
# Coexistence with NetBird, measured on the personal Mac before this was written:
# NetBird's utun100 holds an address in a /16 overlay inside 100.64.0.0/10 and
# routes that /16; tailscaled routes all of 100.64.0.0/10. Longest prefix
# wins, so NetBird peers keep NetBird and every other 100.64/10 address goes to Tailscale. The one collision is a tailnet
# node assigned an address inside NetBird's /16; the admin console can re-address
# such a node. selective-vpn already excludes 100.64.0.0/10 from sing-box.
#
# DNS is left alone on purpose: `overrideLocalDns` would make 100.100.100.100 the
# Mac's only resolver and take NetBird's supplemental resolvers with it. MagicDNS
# names are not needed here; the phone uses the 100.x address.
#
# This is nixpkgs' open-source tailscaled (a root launchd daemon, kernel utun),
# not the App Store/standalone GUI app -- do not install either beside it. Sign-in
# is one manual step after the first switch: `sudo tailscale up --accept-dns=false`,
# then open the URL it prints.
{ config, lib, ... }:
{
  imports = [ ./launchd-names.nix ];   # names the tailscaled daemon
  config = lib.mkIf config.sc.features.tailscale {
    services.tailscale.enable = true;
  };
}
