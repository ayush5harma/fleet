# User-level Nix client config: deliberately empty of settings.
#
# Determinate owns /etc/nix/nix.conf and /etc/nix/nix.custom.conf and rewrites
# them on `determinate-nixd upgrade` — never edit those. The flake's settings
# live daemon-side in `determinateNix.customSettings`
# (hosts/common/default.nix; the substituters in hosts/common/cache.nix).
#
# Until 2026-12-12 this file carried the substituters, the download buffer,
# the timeouts and `fallback`. Every one of them is a setting the daemon
# takes from a client only when that client's user is a trusted user, which
# is why the primary user was one on every Mac; a trusted user can have the
# daemon run a program as root (a security review of the public tree). They
# moved to the daemon so the trust could go (sc.features.nixTrustedUser, off
# unless turned on). The file stays managed, so a copy left by an earlier
# generation is replaced and not left asking for settings nothing grants.
_: {
  home.file.".config/nix/nix.conf".text = ''
    # Managed by the system-config flake, and empty on purpose: the Nix
    # daemon takes substituters, buffers and timeouts from its own settings
    # (/etc/nix/nix.custom.conf, written from hosts/common/default.nix and
    # hosts/common/cache.nix), not from this file, unless this user is a
    # trusted user of the daemon (sc.features.nixTrustedUser).
  '';
}
