# My Macs on fleet

A flake of your own that builds your Macs from
[fleet](https://github.com/ayush5harma/fleet)'s modules. You keep three
things here: who you are, which Macs you have, and what each one overrides.
[Your own settings](https://github.com/ayush5harma/fleet/blob/main/docs/own-flake.md)
in fleet's documentation describes every file, with an example of each.

```sh
mkdir -p ~/Github/my-macs && cd ~/Github/my-macs
nix flake init -t github:ayush5harma/fleet
git init -b main
```

## Fill it in

1. `owner.nix`: your launchd label prefix (reverse DNS, kept for good), time
   zone, where this folder is under your home folder (`repoDir`), your git
   identity, and optionally its git remote (`repoUrl`) and your employer's
   Google account (`workAccount`). Delete the line of an optional field you do
   not have.
2. `registry.nix`: one entry per Mac. The key is the Mac's hostname
   (`scutil --get LocalHostName`); `user` is your short name (`id -un`).
3. `hosts/<hostname>/`: rename `hosts/my-mac/` to match. `default.nix` and
   `home.nix` import everything fleet's Macs share; the comments in each show
   how to pick slices instead. Delete the folder to take the whole set with
   no overrides.
4. `git add -A`, now and after every new or renamed file: Nix reads only the
   files git knows, so a folder you renamed and did not add is ignored without
   a word.

`nix run github:ayush5harma/fleet#init` offers fleet's features as a checklist
(presets `minimal`, `recommended`, `everything`) and writes the choice into
`hosts/<hostname>/default.nix` between two marker lines. It names what is on and
what you turned off, and you may add and change lines there yourself. In
this folder it adds this Mac to `registry.nix` and `hosts/` when it is missing,
and leaves `owner.nix` for you to edit. Delete the example then: the `my-mac`
entry in `registry.nix` and `hosts/my-mac/`. Run in an
empty folder instead, it writes all of these files, filled in for this Mac and
you; read them before the first switch. `nix run .#init` runs it again later,
at the fleet revision your lock pins.

Optional files of your own, read when present: `roles/<role>.nix` (what a
role label turns on; it replaces fleet's role of the same name),
`app-sources.json` (adds to or changes fleet's app list),
`hosts/<hostname>/app-sources.json` (one Mac's own apps), `repos.json` (the
repositories to keep cloned) and `secrets.env.age` (made by `secrets-init`).

Every field is checked when the flake evaluates, and an error names the file
and the field.

## Check and switch

With Nix installed (fleet expects Determinate Nix's daemon):

```sh
git add -A
nix eval .#darwinConfigurations.<hostname>.system.drvPath   # evaluates
nix flake lock && git add flake.lock                         # as you, not root
git commit -m "My Macs"      # a new Mac: git first asks for your name and address
# applies, with the nix-darwin revision YOUR flake.lock pins (this flake
# re-exports fleet's darwin-rebuild, naming only the binary caches YOUR hosts
# declare: none until you set sc.cache.substituters)
sudo nix run .#darwin-rebuild -- switch --flake .#<hostname>
```

To build without switching, run
`nix build --no-link .#darwinConfigurations.<hostname>.system`.

After that first switch, edit, `git add` any new file and use fleet's
commands. They work on the folder `repoDir` names:

```sh
nix-check                 # every Mac still evaluates
nix-switch --no-update    # activate exactly what flake.lock pins
nix-switch                # also move fleet and the rest to their newest versions
```

`tools-update` and `clone-repos` work from this folder too.

## Keep it somewhere

Either push it to a private git remote and name that in `repoUrl`, or keep no
git host: leave `repoUrl` out and set both of these in
`hosts/<hostname>/default.nix`:

```nix
sc.features.bootstrapCopy = true;   # publishes bootstrap.sh into iCloud
sc.features.flakeBundle = true;     # publishes this folder into iCloud
```

Each `nix-switch` then publishes the last commit into
`Documents/[90] System/Flake/` in iCloud Drive. The bundle includes
`secrets.env.age` if you have one, and the age key is in iCloud Drive too, so
key and encrypted file share one cloud account. A private git remote avoids
that.

## Get it back

On a fresh or erased Mac, with `bootstrapCopy` on, sign in to iCloud and run:

```sh
bash "$HOME/Library/Mobile Documents/com~apple~CloudDocs/Documents/[03] Reference Docs/bootstrap.sh"
```

It installs Nix, clones this folder from `repoUrl` or from the bundle a
switch published in iCloud, and switches. The account's short name must equal `user`.

## What stays fleet's

The scripts, the shared modules, the roles (`personal`, `work`), the MCP
registry and `bootstrap.sh` come from fleet at the revision your `flake.lock`
pins. Your registry and owner file are written into the published copy of
`bootstrap.sh`. `nix flake update fleet` moves fleet and everything it pins. To
change what is fleet's, fork it and point the `fleet` input at your fork.
