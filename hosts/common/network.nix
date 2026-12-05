# Network tuning -- declarative and reversible (remove this module and reboot
# to restore macOS defaults; the DNS half has its own one-command reversal).
#
# ── TCP buffer ceilings ──────────────────────────────────────────────────────
# macOS autotunes TCP windows but ships conservative ceilings: stock
# kern.ipc.maxsockbuf is 8 MiB and the autotuning caps
# (net.inet.tcp.autorcvbufmax / autosndbufmax) are 4 MiB. Doubling the ceilings
# lets autotuning grow into long-haul paths; short-RTT LAN traffic is
# unaffected (autotune grows buffers only as far as the path's BDP demands, so
# nothing preallocates memory).
#
# WHY THE NUMBERS STOP HERE (reviewed 2026-09-20 against the XNU source and
# against this link, and deliberately left unchanged). The mechanism is
# `tcp_get_max_rwinscale()` in bsd/netinet/tcp_subr.c: the negotiated window
# scale starts at MAX(net.inet.tcp.win_scale_factor, request_r_scale) and is
# then GROWN while ((TCP_MAXWIN + 1) << scale) < tcp_autorcvbuf_max, capped at
# TCP_MAX_WINSHIFT (14). So win_scale_factor's stock 3 is a FLOOR, not a cap --
# with autorcvbufmax at 8 MiB the scale lands on 7 and the advertised window
# can reach ~8 MiB, which is 516 Mbit/s at 130 ms RTT and 311 Mbit/s at 216 ms.
# The scale is fixed at the handshake and can never be renegotiated, which is
# the one thing worth knowing: raising autorcvbufmax helps only NEW
# connections.
#
# Measured on this link the same day (`networkQuality -v` x3 plus direct
# transfers, all read-only): downlink 70-88 Mbit/s single-stream to a nearby
# Cloudflare POP and 69 Mbit/s over eight parallel streams; uplink 54-63
# Mbit/s; idle RTT 78-129 ms to Apple's Singapore endpoint, 216 ms to Sweden.
# Worst-case BDP is therefore 80 Mbit/s x 0.216 s = 2.16 MB, and the 8 MiB
# ceiling already carries about four times that. Raising it further has no
# basis on this ISP, so it stays.
#
# The receive ceiling is now per host (sc.network.tcpAutoRcvBufMax), because
# the personal Mac moved to a 1 Gbit/s line (2026-10-11, wired USB gigabit adapter,
# networkQuality 763-778 Mbit/s down). Single connections, alternating the
# ceiling: to proof.ovh.net at 166 ms, 16 MiB gave 436 and 404 Mbit/s against
# 370 and 332 at 8 MiB, and no 8 MiB run passed the ~404 Mbit/s that ceiling
# allows at that RTT. To a 70 ms server it changed nothing (medians 308 and
# 309 Mbit/s, inside the run-to-run spread), as expected when the ceiling is
# above the path's BDP. autosndbufmax was not measured and stays 8 MiB.
#
# Rechecked 2026-10-15 on the personal Mac: en8 negotiated 1000baseT full-duplex,
# MTU 1500, no interface errors, and the preferred route was wired.
# `networkQuality -I en8 -M 45 -c` measured 752 Mbit/s down and 466 Mbit/s
# up concurrently, with 71.6 ms idle RTT to Apple's Singapore endpoint.
# This Internet test does not measure LAN capacity or isolate the ISP from
# the server. Existing buffer ceilings exceed this path's bandwidth-delay
# product; no evidence justifies larger buffers or a forced jumbo MTU.
#
# Four knobs were reviewed and REJECTED for the same run, each with its reason,
# so the next person does not re-litigate them:
#   net.inet.tcp.win_scale_factor  Already effective at 7 by the growth loop
#                                  above; raising the floor changes nothing
#                                  while autorcvbufmax is what sizes it.
#   net.inet.tcp.mssdflt (512)     A last-resort fallback, not the wire MSS.
#                                  Our advertised MSS comes from tcp_mssopt(),
#                                  which reads the interface MTU and consults
#                                  mssdflt only when there is no route at all.
#                                  Raising it to 1448 is cargo cult.
#   net.inet.tcp.delayed_ack (3)   XNU has exactly one consumer of this value
#                                  (the DELACK timer in tcp_timer.c) and it
#                                  tests truthiness only -- 1, 2 and 3 are not
#                                  distinguished anywhere. Setting 0 does not
#                                  mean "ack immediately": the delay decision
#                                  belongs to the congestion-control algorithm,
#                                  and 0 only stops the timer flushing it.
#   net.inet.tcp.slowlink_wsize    Engages only behind TF_SLOWLINK, which is
#                                  set for IFT_PPP interfaces between 9600 and
#                                  128000 baud. Dead weight on Wi-Fi.
# Also read and left alone: net.inet.tcp.sack=1, tso=1, doautorcvbuf=1 and
# ecn=1 are already the wanted values, and net.inet.tcp.l4s=0 is Apple's own
# gate on an experimental feature, not ours to flip.
#
# What the measurements DID find is bufferbloat, not a window ceiling:
# responsiveness was "Low" on all three runs (63-102 RPM; HTTP-loaded RTT
# 1.705 s against a 129 ms idle RTT). That queue is in the ISP's equipment and
# no sysctl on this Mac reaches it -- the lever is AQM on the router.
#
# sysctl -w does not survive a reboot, so this is a RunAtLoad launchd daemon
# (root) rather than an activation one-shot: nix-darwin bootstraps it on every
# switch (immediate effect) and launchd re-applies it at boot.
#
# argv[0] is /usr/sbin/sysctl -- a SYSTEM binary -- on purpose. Wrapping this in
# a pkgs.writeShellScript would read better in System Settings > Login Items
# (which labels entries by argv[0], so this one shows up as "sysctl"), but it
# would put a /nix/store path in a boot-time daemon, and /nix is a separate
# APFS volume that may not be mounted yet when launchd fires it. Legibility in
# a settings pane is not worth a boot-order race.
{ config, lib, scriptsDir, owner, ... }: let
  dns = config.sc.network.dnsServers;
  dnsServices = lib.concatStringsSep "," config.sc.network.dnsServices;
in {
  # Resolvers with nowhere to write them is a misconfiguration, and it is worth
  # catching at EVALUATION time rather than as one bash error line in the middle
  # of a switch (PR #30 delta review, D4): the activation gate is `dns != [ ]`
  # alone, so a host that emptied dnsServices would render `--services ''` and
  # the step would abort on an unbound array while `|| true` carried the switch
  # on, leaving DNS silently unapplied.
  assertions = [{
    assertion = dns == [ ] || config.sc.network.dnsServices != [ ];
    message = "sc.network.dnsServers is set but sc.network.dnsServices is empty: name at least one network service (default [ \"Wi-Fi\" ]), or empty dnsServers too.";
  }];

  launchd.daemons.sysctl-net-tuning = lib.mkIf config.sc.features.networkTuning {
    serviceConfig = {
      Label = "${owner.labelPrefix}.sysctl-net-tuning";
      ProgramArguments = [
        "/usr/sbin/sysctl"
        "-w"
        "kern.ipc.maxsockbuf=16777216"
        "net.inet.tcp.autorcvbufmax=${toString config.sc.network.tcpAutoRcvBufMax}"
        "net.inet.tcp.autosndbufmax=8388608"
      ];
      RunAtLoad = true;
    };
  };

  # ── DNS ────────────────────────────────────────────────────────────────────
  # What this buys, measured: DHCP hands this network a second resolver that
  # answers in 162.5 ms and drops one query in three, and the declaration takes
  # it out of the list, so no lookup ever waits on it. What it does NOT buy: the
  # system resolver path (dscacheutil, what apps get) stayed around 300 ms for
  # an uncached name after the switch to Cloudflare (304.0 ms on generation 70,
  # 2026-09-20, against 255.7 ms before), while a bare dig through the same
  # resolvers took 33 ms -- the gap is mDNSResponder's own path, not the
  # upstream. The script carries the numbers, what it does not touch (NetBird's
  # match-domain resolvers live in their own dynamic-store services), the
  # captive-portal cost and the reversal. Scoped to the services `sc.network.dnsServices` names -- Wi-Fi
  # alone by default -- rather than to every enabled one (PR #30 review, F3);
  # a switch RE-APPLIES the declaration, so the durable opt-out is emptying
  # the option, never a one-off `networksetup ... Empty`.
  #
  # Runs as root, on every switch, only where a host declares servers -- and
  # deliberately NOT through `sudo -u <user>` like the rest of this repo's
  # activation steps: setting a network service's DNS needs root, and nothing
  # here touches the user's home.
  system.activationScripts.postActivation.text = lib.mkIf (dns != [ ]) (lib.mkAfter ''
    # ── Declared DNS resolvers (hosts/common/network.nix) ────────────────────
    bash ${scriptsDir}/set-dns-servers.sh --services ${lib.escapeShellArg dnsServices} ${lib.escapeShellArgs dns} || true
  '');
}
