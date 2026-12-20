Closes #

## What changed

One short paragraph, and why: what was wrong or missing.

## How it was verified

The commands you ran and what they showed, not only that they exited 0. For a
change that alters what a Mac does, say whether you built the host
(`nix build --no-link .#darwinConfigurations.<host>.system`) and whether you
switched a Mac, and what you saw.

## Which suites ran

The `test/<area>/run-all.sh` of each area you touched, with their summary
lines; `bash -n` and `shellcheck -S warning -x` on changed shell scripts;
`statix check` and `deadnix` on changed Nix files.

```
```

## Not verified

What you could not check, and why.

## Checklist

- [ ] The diff keeps to one task.
- [ ] No secret, host name, person, account or employer appears (see
      CONTRIBUTING.md, "No secrets, no personal details").
- [ ] A new script is `git add`ed (a flake copies tracked files only).
- [ ] No emoji in code, comments, documentation or commit messages.
