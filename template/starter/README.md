# My Macs on fleet

A flake of your own that builds your Macs from
[fleet](https://github.com/ayush5harma/fleet)'s modules. You keep three
things here: who you are, which Macs you have, and what each one overrides.

```sh
mkdir my-macs && cd my-macs
nix flake init -t github:ayush5harma/fleet
git init && git add -A
```

## Fill it in

1. `owner.nix`: your launchd label prefix (reverse DNS, kept for good), time
   zone, where you will clone this repository and its remote, your git
   identity, and optionally your employer's Google account (`workAccount`;
   leave it out when there is none).
2. `registry.nix`: one entry per Mac. The key is the Mac's hostname
   (`scutil --get LocalHostName`); `user` is your short name (`id -un`).
3. `hosts/<hostname>/`: rename `hosts/my-mac/` to match. `default.nix` and
   `home.nix` import everything fleet's Macs share; the comments in each show
   how to pick slices instead. Delete the folder to take the whole set with
   no overrides.

Or let `nix run github:ayush5harma/fleet#init` do all three: it fills in this
Mac and you, and offers fleet's features as a checklist (presets `minimal`,
`recommended`, `everything`), writing the choice into
`hosts/<hostname>/default.nix` between two marker lines it alone rewrites.
`nix run .#init` runs it again later, at the fleet revision your lock pins.

Optional files of your own, read when present: `roles/<role>.nix` (what a
role label turns on; it replaces fleet's role of the same name),
`app-sources.json` (adds to or changes fleet's app list) and
`hosts/<hostname>/app-sources.json` (one Mac's own apps).

Every field is checked when the flake evaluates, and an error names the file
and the field.

## Check and switch

With Nix installed (fleet expects Determinate Nix's daemon):

```sh
nix eval .#darwinConfigurations.<hostname>.system.drvPath   # evaluates
nix flake lock && git add flake.lock                         # as you, not root
# applies, with the nix-darwin revision YOUR flake.lock pins (this flake
# re-exports fleet's darwin-rebuild, naming only the binary caches YOUR hosts
# declare: none until you set sc.cache.substituters)
sudo nix run .#darwin-rebuild -- switch --flake .#<hostname>
```

To build without switching, run
`nix build --no-link .#darwinConfigurations.<hostname>.system`.
`nix flake update fleet` moves fleet and everything it pins.

Your `sc.features.*` choices live in the host's own file,
`hosts/<hostname>/default.nix` (`nix run .#init` writes them there).

## What stays fleet's

The scripts, the shared modules, the roles (`personal`, `work`), the MCP
registry and the published `bootstrap.sh` come from fleet at the revision
your `flake.lock` pins. To change those, fork fleet instead and point the
`fleet` input at your fork.

The commands fleet installs for day-to-day upkeep -- `nix-switch`,
`nix-check`, `tools-update`, `clone-repos`, and its `scripts/bootstrap.sh` --
belong to a fork of the whole repository, not to a starter: they expect the
clone they run from to BE fleet (its `scripts/`, its `repos.json`). From a starter flake,
switch with the `darwin-rebuild` line above; to use those commands, work
from a fork of fleet instead of this starter.
