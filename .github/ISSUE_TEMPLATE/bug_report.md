---
name: Bug report
about: Something fleet did, or failed to do, on a Mac
title: ""
labels: bug
---

Do not report a vulnerability here: see SECURITY.md (private reporting).

**What happened, and what you expected**

**How to reproduce it**

The route you took (the bootstrapper, the starter flake, a fork), the preset
and toggles on, and the command you ran.

**Where it stopped**

The error text, or the step of `nix-switch` it failed in. The full output of a
switch is in `~/.cache/system-config/nix-switch.log`. Remove anything private
(paths with your name, account addresses, tokens) before pasting.

**Your Mac**

- macOS version:
- Apple silicon model:
- fleet revision (`git rev-parse HEAD` in your clone, or the commit your
  `flake.lock` pins for `fleet`):
- Determinate Nix version (`nix --version`):

**Anything else you tried**
