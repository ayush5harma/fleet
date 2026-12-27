# My Macs on fleet

This folder is your settings: who you are, which Macs you have, and what each
one overrides. Every Mac builds itself from it with
[fleet](https://github.com/ayush5harma/fleet). It is plain files in iCloud
Drive, with no git repository, so a change made on one Mac is on the others as
soon as iCloud has synced it.

| File | What it says |
| --- | --- |
| `owner.nix` | What is true of you on every Mac: git identity, time zone, and under `cloud` where fleet keeps its own files in iCloud Drive |
| `registry.nix` | One entry for each Mac. The key is the Mac's name (`scutil --get LocalHostName`), `user` your short name (`id -un`) |
| `hosts/<Mac>/default.nix` | What that Mac gets: `sc.features.<name> = true;` turns a feature on |
| `hosts/<Mac>/home.nix` | Your own programs and dotfiles on that Mac |
| `flake.nix`, `flake.lock` | Where fleet comes from, and the exact version of it |

Optional files, read when present: `roles/<role>.nix`, `app-sources.json`,
`hosts/<Mac>/app-sources.json`, `repos.json` and `secrets.env.age` (made by
`secrets-init`). [Your own settings](https://github.com/ayush5harma/fleet/blob/main/docs/own-flake.md)
describes each, with an example.

## The first switch

```sh
C="$HOME/Library/Mobile Documents/com~apple~CloudDocs/System/Config"   # the path of THIS folder; change it if yours is elsewhere
sudo nix run "$C#darwin-rebuild" -- switch --flake "$C#$(scutil --get LocalHostName)"
```

## After that

```sh
nix-check                 # every Mac still evaluates; changes nothing
nix-switch --no-update    # apply this folder as it is
nix-switch                # also move fleet and the rest to their newest versions
```

Edit a file, then run one of the last two. `nix run "$C#init" -- --dir "$C"`
offers the features as a checklist again.

## Another Mac, or this one erased

Turn `sc.features.bootstrapCopy` on and switch once: `bootstrap.sh` then sits
in the folder `cloud.bootstrap` names, and running it on the other Mac sets
that Mac up from this folder. Add the Mac to `registry.nix` first, or run
`nix run "$C#init" -- --dir "$C" --host <its name>` on this one.

## Keep in mind

- Whoever can change this folder decides what runs as root on your Macs: that
  is everyone signed in to your Apple Account.
- There is no history here. Copy the folder before a large change, or keep the
  settings in a private git repository instead (that page has the route).
- Never make it a git repository inside iCloud Drive, and never put a password
  in it: `secrets-init` makes the one encrypted file for those.
- Nix copies this whole folder into its store, which every account on the Mac
  can read. Keep the age key and certificates beside it, not in it.
