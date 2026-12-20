# SSH client config (passphrases stored in macOS Keychain via UseKeychain —
# Keychain is local-only; the private key itself syncs via the iCloud Drive
# ~/.ssh restore below, so a fresh Mac just re-prompts for the passphrase
# once.)
#
# Schema notes for `programs.ssh.settings` (home-manager's current API; the old
# `matchBlocks`/`extraOptions` are deprecated aliases): it is a freeform DAG
# keyed by Host pattern, values use ssh_config(5) directive names, attribute
# names not starting with "Host "/"Match " are auto-prefixed with "Host ", and
# the "*" key renders last as the default block. `enableDefaultConfig = false`
# is REQUIRED here so the module injects no implicit "*" defaults of its own.
{ lib, osConfig, owner, paths, scriptsDir, ... }: {
  # ── Restore ~/.ssh from iCloud Drive ────────────────────────────────────────
  # See CLAUDE.md, "iCloud Drive syncs SSH keys, and every switch restores
  # `~/.ssh` from it". It writes user-owned files into the user's own home, so
  # it belongs here: home.activation already runs AS THE USER and honours
  # --dry-run. Until 2026-09-07 it was a `sudo -H -u <user>` shell inside the
  # root activation, which had to re-create the user context root had just
  # dropped out of.
  #
  # After linkGeneration, which is where it ran relative to the rest of
  # home-manager before the move (the root block runs after the whole user
  # activation). ~/.ssh/config is home-manager's and the script skips it, so the
  # two never fight. It seeds /usr/bin itself, which matters because
  # home-manager's activate script REPLACES PATH with a store-only set.
  # Never fails a switch: the script exits 0 and `|| true` covers the rest.
  #
  # AFTER cloudLayoutMigrate since 2026-09-19: that step moves <iCloud>/SSH
  # into Documents/[90] System/SSH, which is the path this is handed. The
  # script probes the retired root folder too, so either order restores the
  # keys; declaring the order means the usual case is the declared path rather
  # than the fallback.
  # sc.features.sshKeySync: off, ~/.ssh is left as it is.
  home.activation.sshKeysFromICloud = lib.mkIf osConfig.sc.features.sshKeySync (lib.hm.dag.entryAfter [ "cloudLayoutMigrate" ] ''
    $DRY_RUN_CMD bash ${scriptsDir}/sync-ssh-keys.sh ${lib.escapeShellArg paths.sshDir} || true
  '');

  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;
    settings = {
      # Only the defaults for every host live here. A host's own blocks (the
      # work hop and what goes through it) are set from
      # the host layer and merge into this set.
      #
      # ORDER, because ssh takes the first value it meets for each option:
      # home-manager renders the blocks sorted by name in byte order, whichever
      # module set them, with "*" last. A pattern that begins with "*" or "!"
      # therefore sorts ahead of every block named with a letter or a digit,
      # and its User, ProxyCommand and the rest win for any host it matches;
      # a later, more specific block cannot take them back. To put a block
      # ahead of such a pattern give it an edge:
      # lib.hm.dag.entryBefore [ "<the pattern's key>" ] { ... }.
      # test/ssh-config/run-all.sh holds both hosts to this order.
      # IdentityFile only where hosts/owner.nix names a key (`sshKey`): set,
      # it replaces the keys ssh tries by itself, so the fixed id_rsa this
      # carried until 2026-12-12 left a Mac whose key is id_ed25519 offering
      # nothing. Without it ssh keeps its own defaults.
      "*" = lib.optionalAttrs (owner ? sshKey) {
        IdentityFile = owner.sshKey;
      } // {
        AddKeysToAgent = "yes";
        IgnoreUnknown = "UseKeychain";
        UseKeychain = "yes";
      };
    };
  };
}
