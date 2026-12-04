# Selective VPN (2026-09-19): only the declared apps and sites leave through a
# NordVPN server (NordLynx = WireGuard); everything else EXITS directly. One
# root launchd daemon runs sing-box: a TUN inbound takes every connection the
# route table hands it, route rules send the listed apps (by executable path)
# and sites (by domain suffix) into a USERSPACE WireGuard endpoint, and the
# rest goes out `direct` on the physical interface. That rest still PASSES
# THROUGH sing-box's userspace stack and its sniff step: only the excluded
# ranges (NetBird's 100.64.0.0/10 overlay, private and link-local ranges)
# bypass it, while NetBird's own transport to its public peers and relay goes
# through it. So a sing-box that hangs (alive, not forwarding; KeepAlive
# cannot see that) takes the Mac offline; the recovery is
# `sudo launchctl bootout system/<owner.labelPrefix>.selective-vpn`.
# There is no NordVPN app. The measured facts and the design reasons are in
# .claude/rules/selective-vpn.md; the user explainer is the "Selective Tunnel"
# artifact linked from README.md.
#
# The WireGuard private key is the only secret. It never enters the store: root
# activation reads it in the USER context (only the user can read the age key
# in iCloud) and writes /var/db/selective-vpn/private.key 0600; the daemon adds
# it, and the server Nord recommends at start, to the secret-free template
# rendered here.
{ config, lib, pkgs, username, userHome, scriptsDir, owner, ... }: let
  cfg = config.sc.selectiveVpn;

  stateDir = "/var/db/selective-vpn";
  label = "${owner.labelPrefix}.selective-vpn";
  dnsPort = 53535;

  # The daemon writes /etc/resolver/<site> as ROOT, so a site is a path
  # component: this is the path-injection guard, and the daemon re-checks it
  # with the same pattern before every write.
  siteRegex = "^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$";
  badSites = lib.filter (s: builtins.match siteRegex s == null) cfg.sites;
  badApps = lib.filter (a: lib.hasInfix "\n" a) cfg.apps;

  # An app is matched by the path of the executable that owns the socket. A
  # bundle's helpers (Electron renderers, XPC services, login items) live
  # inside the bundle, so a prefix on the bundle covers them all.
  appRegexes = lib.concatMap (a:
    if lib.hasPrefix "/" a
    then [ "^${lib.escapeRegex a}" ]
    else [
      "^/Applications/${lib.escapeRegex a}\\.app/"
      "^${lib.escapeRegex userHome}/Applications/${lib.escapeRegex a}\\.app/"
    ]) cfg.apps;

  # IPv6 to a listed app or site is REFUSED rather than tunnelled: the NordLynx
  # client address is IPv4-only (10.5.0.2/32), so an IPv6 flow could only leave
  # direct, i.e. leak. A refused connection makes Happy Eyeballs fall back to
  # the IPv4 address, which the next rule tunnels.
  appRules = lib.optionals (cfg.apps != [ ]) [
    { process_path_regex = appRegexes; ip_version = 6; action = "reject"; }
    { process_path_regex = appRegexes; action = "route"; outbound = "nord"; }
  ];
  siteRules = lib.optionals (cfg.sites != [ ]) [
    { domain_suffix = cfg.sites; ip_version = 6; action = "reject"; }
    { domain_suffix = cfg.sites; action = "route"; outbound = "nord"; }
  ];

  # sing-box 1.14 syntax (1.11+ rule actions, 1.12+ DNS servers), each field
  # checked against the v1.14.0 docs on 2026-09-19. `sing-box check` validates
  # field NAMES (an unknown key fails) but not enum VALUES (dns_mode "bogus"
  # passes), so the enums were checked against the 1.14.0 source: dns_mode is
  # `enum:"disabled,native,hijack"`. The PLACEHOLDER values are replaced by the daemon (jq); the
  # template itself would fail `sing-box check` on the key, which is the point:
  # an unrendered template can never run.
  base = {
    # No `output`: stderr goes to the daemon's log, and a config-driven output
    # path would be an arbitrary-file-write for whoever can edit the config.
    log.level = "warn";

    dns = {
      servers = [
        # Nord's resolver, reached THROUGH the tunnel, so a listed site is
        # resolved from the VPN server's vantage point (geo-DNS answers match
        # the exit).
        { type = "udp"; tag = "nord-dns"; server = "103.86.96.100"; detour = "nord"; }
        # The system resolver, for the one thing sing-box itself may need to
        # resolve (a direct connection whose destination is a name, see
        # default_domain_resolver below). 1.14 requires a resolver to be named
        # once more than one DNS server exists.
        { type = "local"; tag = "local"; }
      ];
      # Only queries arriving on dns-in reach the DNS module, and only a listed
      # site's /etc/resolver file points there, so every other lookup on the
      # Mac is still answered by the system resolver as before.
      final = "nord-dns";
      # The tunnel is IPv4-only (see the reject rules): answering AAAA would
      # hand an app an address it can only reach by leaking.
      strategy = "ipv4_only";
      # An app that connects to an IP this module answered for still matches
      # the site rule when its TLS name is hidden (ECH) or absent.
      reverse_mapping = true;
    };

    inbounds = [
      {
        type = "tun";
        tag = "tun-in";
        # IPv6 as well, so a listed site cannot bypass the rules over IPv6.
        address = [ "172.19.0.1/30" "fdfe:dcba:9876::1/126" ];
        auto_route = true;
        # strict_route is documented only for Linux (unsupported networks
        # unreachable, ICMP) and Windows (multihomed DNS leak); on macOS it
        # changes nothing this design depends on, and its Linux meaning --
        # everything unsupported is made unreachable -- is the opposite of
        # "leave everything else alone". Off.
        strict_route = false;
        # 1.14 added dns_mode, and its DEFAULT is `hijack`, which on Apple
        # platforms sets the TUN's native interface DNS -- i.e. takes over
        # every lookup on the Mac. This design resolves only the listed sites
        # (through /etc/resolver), so it is disabled explicitly.
        dns_mode = "disabled";
        # NetBird's overlay (100.64.0.0/10 on utun100) and every private,
        # link-local and multicast range stay on the normal route table:
        # sing-box never sees them, so a listed app can still reach the fleet
        # and the LAN. NetBird's own transport to its public peers and relay
        # is NOT in these ranges and does pass through sing-box (to direct).
        route_exclude_address = [
          "100.64.0.0/10"
          "10.0.0.0/8"
          "172.16.0.0/12"
          "192.168.0.0/16"
          "169.254.0.0/16"
          "224.0.0.0/4"
          "fe80::/10"
          "fc00::/7"
          "ff00::/8"
        ];
      }
      {
        # The per-site resolver files (/etc/resolver/<site>) point here.
        # Loopback only: nothing off this Mac can query through the tunnel.
        type = "direct";
        tag = "dns-in";
        listen = "127.0.0.1";
        listen_port = dnsPort;
      }
    ];

    endpoints = [
      {
        type = "wireguard";
        tag = "nord";
        # Userspace: no second utun, no privilege needed for the tunnel itself,
        # and nothing that could collide with NetBird's utun100.
        system = false;
        # NordLynx hands every client this address; the server NATs it.
        address = [ "10.5.0.2/32" ];
        mtu = 1420;
        private_key = "PLACEHOLDER";
        peers = [
          {
            address = "PLACEHOLDER";
            port = 51820;
            public_key = "PLACEHOLDER";
            allowed_ips = [ "0.0.0.0/0" ];
            persistent_keepalive_interval = 25;
          }
        ];
      }
    ];

    outbounds = [ { type = "direct"; tag = "direct"; } ];

    route = {
      # Binds `direct` and the WireGuard socket to the physical interface, so
      # neither loops back into the TUN.
      auto_detect_interface = true;
      # A direct connection whose destination is a NAME (not the TUN case,
      # where the destination is always an IP; the local-proxy test harness)
      # is resolved by the system resolver, never through the tunnel.
      default_domain_resolver = "local";
      rules = [
        { inbound = "dns-in"; action = "hijack-dns"; }
        # Recovers the TLS SNI / HTTP Host so domain_suffix can match.
        { action = "sniff"; }
      ] ++ appRules ++ siteRules;
      final = "direct";
    };
  };

  baseJson = pkgs.writeText "selective-vpn-base.json" (builtins.toJSON base);

  # The daemon's OWN store path: the script and the one library it sources.
  # `${scriptsDir}` changes whenever ANY file in scripts/ does, and the plist
  # names this path, so every unrelated commit restarted the daemon (a
  # listed-sites-go-direct gap each time). Single files taken from scriptsDir
  # by path are copied on their own and keyed by their content. The script
  # resolves lib/ from beside its real path, which this layout keeps.
  daemon = pkgs.runCommand "selective-vpn-daemon" { } ''
    install -Dm755 ${builtins.path { path = scriptsDir + "/selective-vpn-daemon.sh"; name = "selective-vpn-daemon.sh"; }} $out/bin/selective-vpn-daemon.sh
    install -Dm644 ${builtins.path { path = scriptsDir + "/lib/log.sh"; name = "log.sh"; }} $out/bin/lib/log.sh
  '';
in {
  options.sc.selectiveVpn = {
    enable = lib.mkEnableOption "the selective VPN (listed apps and sites through NordVPN, everything else direct)";
    country = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "DE";
      description = "ISO country code of the NordVPN exit. null = Nord's recommendation for this Mac's location.";
    };
    apps = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "Telegram" "/opt/tool/bin/" ];
      description = ''
        Apps whose connections leave through the VPN. A bare name is a bundle
        in /Applications or ~/Applications ("Telegram" = Telegram.app and
        everything inside it); an entry starting with "/" is an absolute path
        prefix of the executable. Safari cannot be listed this way: its
        traffic is sent by com.apple.WebKit.Networking, so list its sites.
      '';
    };
    sites = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "bbc.co.uk" ];
      description = "Domain suffixes (lower case) whose connections leave through the VPN, from every app.";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = badSites == [ ];
          message = "sc.selectiveVpn.sites: not a lower-case domain name: ${lib.concatStringsSep ", " (map builtins.toJSON badSites)} (each becomes a file under /etc/resolver, written as root)";
        }
        {
          assertion = badApps == [ ];
          message = "sc.selectiveVpn.apps: an entry contains a newline";
        }
      ];
      warnings = lib.optional (lib.elem "Safari" cfg.apps)
        "sc.selectiveVpn.apps lists Safari, which never matches: Safari's traffic is sent by com.apple.WebKit.Networking. List the sites instead.";

      # For the `selective-vpn` CLI (status reads the declared lists from it).
      environment.etc."selective-vpn/base.json".source = baseJson;

      launchd.daemons.selective-vpn = {
        # nix-darwin's `script` wraps this in a wait for /nix/store, which a
        # RunAtLoad daemon needs at boot.
        script = "exec ${pkgs.bash}/bin/bash ${daemon}/bin/selective-vpn-daemon.sh";
        serviceConfig = {
          Label = label;
          RunAtLoad = true;
          # Runs only while the key exists, and is restarted whenever it exits:
          # no key (never set, or removed by activation) = no daemon, with no
          # launchctl bookkeeping.
          KeepAlive.PathState."${stateDir}/private.key" = true;
          ThrottleInterval = 30;
          # NOT ProcessType = Background: this daemon carries live traffic for
          # the listed apps and sites. The background band is for SCHEDULED
          # jobs (CLAUDE.md, "Every scheduled job runs in the background band").
          EnvironmentVariables = {
            # NOT the user's home: root's curl read ~/.curlrc (a write-out,
            # proxy or output there is root's) and root's jq sourced ~/.jq
            # (redefining builtins rewrote the root-only config), both
            # reproduced in the PR #21 review. /var/root is root's own.
            HOME = "/var/root";
            # The STORE path, not /etc/selective-vpn/base.json: editing the
            # lists changes this plist, and nix-darwin reloads a daemon whose
            # plist changed. A constant /etc path would leave the old config
            # running until the next reboot.
            SVPN_BASE = "${baseJson}";
            SVPN_COUNTRY = if cfg.country == null then "" else cfg.country;
            # Store tools by absolute path, and a PATH of system directories
            # only: nothing a user process can write is on root's PATH.
            SING_BOX = "${pkgs.sing-box}/bin/sing-box";
            CURL = "${pkgs.curl}/bin/curl";
            JQ = "${pkgs.jq}/bin/jq";
            PATH = "/usr/bin:/bin:/usr/sbin:/sbin";
          };
          # The script owns, rotates and writes /var/log/selective-vpn.log
          # itself. Both logs are in /var/log, root-only: a root daemon that
          # appends to (and launchd that opens) a path in a user-owned
          # directory follows whatever symlink the user put there.
          StandardOutPath = "/dev/null";
          StandardErrorPath = "/var/log/selective-vpn.launchd.log";
        };
      };

      # The key, from secrets.env.age, after the main root block (1100) and
      # before the hosts' mkAfter blocks (1500) and pending (1600).
      system.activationScripts.postActivation.text = lib.mkOrder 1300 ''
        echo "Selective VPN: syncing the NordVPN key..."
        install -d -m 755 -o root -g wheel ${stateDir}
        # In the USER context: the age key lives in the user's iCloud, which
        # root cannot read (TCC). `sudo -H` sets HOME; the libraries are
        # sourced from the store copy of scripts/, and sc_seed_path puts
        # /etc/profiles/per-user/<user>/bin (age) on PATH, as restore-secrets
        # does. The key only ever travels through this command substitution
        # and a 0600 file: never argv, never echoed.
        #
        # Exit 3 = the secrets could not be decrypted at all (age key evicted,
        # iCloud not signed in yet). That is NOT "the key was removed": the
        # last good key stays and the daemon keeps running; only a secrets
        # file that decrypts and lacks NORD_WG_PRIVATE_KEY turns it off.
        svpnRc=0
        svpnKey=$(sudo -H -u ${username} ${pkgs.bash}/bin/bash -c \
          '. ${scriptsDir}/lib/paths.sh; . ${scriptsDir}/lib/secrets.sh; sc_seed_path; secrets_load >/dev/null 2>&1 || exit 3; printf "%s" "''${NORD_WG_PRIVATE_KEY-}"' \
          2>/dev/null) || svpnRc=$?
        if [ "$svpnRc" -ne 0 ]; then
          echo "  WARNING: secrets.env.age could not be decrypted (rc=$svpnRc): the NordVPN key was left as it is"
        elif [ -n "$svpnKey" ]; then
          ( umask 077; printf '%s\n' "$svpnKey" > ${stateDir}/private.key.new )
          if cmp -s ${stateDir}/private.key.new ${stateDir}/private.key; then
            rm -f ${stateDir}/private.key.new
          else
            chown root:wheel ${stateDir}/private.key.new
            chmod 600 ${stateDir}/private.key.new
            mv -f ${stateDir}/private.key.new ${stateDir}/private.key
            echo "  key updated"
            # A running daemon holds the old key in its rendered config.
            if launchctl print system/${label} >/dev/null 2>&1; then
              launchctl kickstart -k system/${label} 2>/dev/null || true
            fi
          fi
        else
          if [ -e ${stateDir}/private.key ]; then
            rm -f ${stateDir}/private.key
            echo "  NORD_WG_PRIVATE_KEY is not in secrets.env.age: key removed, daemon stopped"
          fi
          # PathState stops restarting it; this ends the current run.
          launchctl kill TERM system/${label} 2>/dev/null || true
        fi
        unset svpnKey svpnRc
      '';
    })

    # Turned off: nothing may be left behind. launchd unloads the daemon itself
    # (its plist is gone), and the daemon's exit trap removes its resolver
    # files; this catches a daemon that died without running the trap. Only a
    # file whose FIRST line is the daemon's marker is removed.
    (lib.mkIf (!cfg.enable) {
      system.activationScripts.postActivation.text = lib.mkOrder 1300 ''
        if [ -d ${stateDir} ]; then
          rm -rf ${stateDir}
          echo "Selective VPN: off, state removed"
        fi
        for f in /etc/resolver/*; do
          [ -f "$f" ] || continue
          if [ "$(head -n 1 "$f" 2>/dev/null)" = "# selective-vpn: written by selective-vpn-daemon.sh, removed on exit" ]; then
            rm -f "$f"
          fi
        done
      '';
    })
  ];
}
