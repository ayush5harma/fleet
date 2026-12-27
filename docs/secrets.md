# Secrets

fleet keeps every credential in one file, `secrets.env.age`, next to
`flake.nix`, encrypted with [age](https://age-encryption.org). The file is
committed; the key that opens it never is.

## The two halves

| Half | Where it lives | Who has it |
| --- | --- | --- |
| `secrets.env.age`, the ciphertext | The repository, beside `flake.nix` (`$SC_SYSTEM_REPO/secrets.env.age`) | Anyone who can read your clone or its remote |
| `age-key.txt`, the age identity | iCloud Drive, `Documents/[90] System/age-key.txt` (`SC_AGE_KEY` in `/etc/system-config/paths.env`) | Every Mac signed in to your iCloud |

The separation is deliberate: the ciphertext travels with git, the key with
iCloud, so neither service alone can read your secrets. The key is never
copied into the repository, the Nix store or a log.

Two choices end that separation, because both put `secrets.env.age` into the
same iCloud Drive as the key: `sc.features.flakeBundle`, which copies your
flake there, and settings kept as a folder in iCloud Drive (`cloud.config`).
Use neither and keep a private git remote if that is not acceptable
([Keep it somewhere](own-flake.md#5-keep-it-somewhere)).

The plaintext format is dotenv: `KEY=VALUE`, one per line, values taken
literally. The loader (`scripts/lib/secrets.sh`) parses the decrypted text
line by line and never evaluates it, so a value containing `$(...)` or a
backtick is stored and exported as text. Keep each value on one line; base64
a multi-line file first (`base64 < file | tr -d '\n'`).
[`secrets.env.example`](../secrets.env.example) lists the keys the shipped
modules read.

## Commands

| Command | What it does |
| --- | --- |
| `secrets-init` | Creates the age key in iCloud Drive if there is none (reusing one that exists), then creates `secrets.env.age` from `secrets.env.example`, or takes the existing file. It fills blank keys from this Mac ([which](#starting-your-own)) and never replaces a value. Plaintext is held in a private temporary directory and overwritten and removed on every exit path. |
| `secrets-edit` | Decrypts into a private temporary directory, opens `$EDITOR`, re-encrypts to the same recipient, and overwrites and removes the plaintext on every exit path. A missing file starts from `secrets.env.example`. |
| `secrets-edit --set KEY=VALUE ...` | Sets keys without an editor. |
| `secrets-edit --set-stdin KEY` | Sets one key from the first line of stdin, so the value never reaches the command line (where `ps` would show it). Prefer it for anything sensitive. |
| `secrets-doctor` | Reports whether the key is present and readable, whether the file decrypts, which variables are set or blank (blank is not a failure), and whether the files made from them are in place. Run it first when anything about secrets looks wrong. |
| `sync-credentials` | Restores, checks and captures the local-only credential files this Mac declares (below). |

All of these are installed on `PATH` by the first switch, and so is `age`, which
they need: make your secrets after it. Each answers `--help`.

## What reads the secrets

- **A switch.** Before anything changes, the `secrets-decrypt` step runs
  `restore-secrets --check` to prove the file decrypts. Later in the same
  switch, `restore-secrets` writes `~/.kube/config` from `KUBECONFIG_B64` and
  this Mac's Claude Code login snapshots (if the file holds any), and
  `sync-credentials` restores the declared credential files a Mac has never
  held.
- **MCP servers.** Servers that need a token (GitHub and Prometheus in the
  shipped registry) start through `mcp-secret-launcher`, which reads the
  token from the file when the server starts. No generated MCP configuration
  holds a secret.
- **The AWS CLI.** `~/.aws/config` uses `credential_process`, which reads the
  AWS keys from the file on demand.

## Local-only credential files

Some tools keep a credential in a file no flake output can recreate (an
`.npmrc`, a tool's login file). Declare each one in a role module or a Mac's
own folder:

```nix
sc.credentials.files = [ { name = "npmrc"; path = ".npmrc"; } ];
```

Each declared file travels as one secret, `CRED_<NAME>_B64` (the base64 of
its exact bytes). The declarations are rendered to
`/etc/system-config/credential-table`, which `sync-credentials` reads:

- every switch restores a declared file this Mac has never held, and never
  overwrites a live one;
- `sync-credentials --capture` stores the live files that changed into
  `secrets.env.age` (one re-encryption, values on stdin only); commit the
  file afterwards;
- `sync-credentials --check` compares the live file with its secret by
  sha256 and prints states only; `pending` reports drift.

`held = false` on a row declares a credential this Mac must not have;
`sc.credentials.dirs` keeps a directory at a mode. None is built in.

## Starting your own

A fork or a starter flake has no `secrets.env.age`: the published repository
carries none. On your first Mac, after its first switch:

```sh
secrets-init                      # mints age-key.txt in iCloud Drive and encrypts secrets.env.example
secrets-edit                      # READ what is in it, then fill in what you use; leave the rest blank
git add secrets.env.age && git commit -m "Add encrypted secrets"
secrets-doctor
```

**`secrets-init` takes some values from this Mac by itself**, for keys that are
still blank: `~/.kube/config`, as `KUBECONFIG_B64`, and whatever the login
Keychain holds under the names fleet used before it had this file
(`mcp-github`, `mcp-elasticsearch`, `mcp-prometheus`, `aws-credentials`,
`kubeconfig`). It prints the name of each key it filled. Look at them in
`secrets-edit` before you commit, above all where the repository is not yours
alone.

Settings kept as a folder in iCloud Drive (`cloud.config`) have no git
repository: leave the `git` line out there.

`secrets-init` writes the key by default to `Documents/[90] System/age-key.txt`
in iCloud Drive, mode 600. Your other Macs get the same key from iCloud; the
bootstrapper waits for it. **Run `secrets-init` once, on one Mac.** On a Mac
that joins an existing set it would mint a second key, which cannot read the
committed file. If the key is not on a Mac yet, wait for iCloud or copy it
from a Mac that has it.

To put the key somewhere else, set `SC_AGE_KEY` to its full path in the shell
that runs `secrets-init`, `secrets-edit` and `secrets-doctor`
(`SC_AGE_KEY=$HOME/keys/age-key.txt secrets-init`); they read it from your
environment, and the last two also take `AGE_KEY_FILE`, which wins. Nothing
else follows it. The switch's own decrypt step, the MCP secret launchers and
every other tool read the path in `/etc/system-config/paths.env`, which the
flake always sets to the iCloud location and has no option to move. So with
the key elsewhere a switch reports no age key and skips what needs secrets
(Claude login snapshots, declared credential files, MCP server tokens), and
`pending` keeps naming it. iCloud is needed for those to work during a
switch, and for the bootstrapper to hand the key to a second Mac.

Back the key up somewhere other than iCloud as well (a password manager, for
example): losing it makes `secrets.env.age` unreadable for good.

## Without secrets

A Mac with no `secrets.env.age`, no key, or neither, still switches:

- the `secrets-decrypt` step treats a missing file or key as "not readable
  yet" and lets the switch continue, and `restore-secrets` skips its work;
- a repository with no `secrets.env.age` at all is reported as having no
  secrets yet (status `none`): the switch prints a short note saying to run
  `secrets-init` on the first Mac only, and `pending` carries one item with
  the same instruction. The file is looked for in the clone the switch runs
  from (`SC_SYSTEM_REPO`, from the environment or `paths.env`);
- with a file but no key, a `SECRETS:` banner names what is missing, and
  `pending` lists it after every switch until both exist;
- `~/.kube/config`, the Claude login snapshots and declared credential files
  are not written, and MCP servers that need a token fail to start.

What does stop a switch is a file that the key on this Mac cannot decrypt (a
different key, or a damaged key or file): the switch refuses before anything
changes, so a wrong key is noticed instead of silently producing empty
configuration. `secrets-doctor` says which; to switch or roll back anyway
while you fix it, create the override file and remove it afterwards:

```sh
sudo touch /var/db/system-config/secrets-gate.off   # a failed decrypt only warns
sudo rm /var/db/system-config/secrets-gate.off      # back to normal
```

## Rules for contributors

- Never commit plaintext, a key, or a token, and never put a secret in a
  command line, a log or a test fixture. Tests use throwaway keys they
  generate themselves.
- A new secret a module needs goes into `secrets.env.example` as an empty
  `KEY=` line with a comment saying what reads it.
- Read a secret through `scripts/lib/secrets.sh` (`secrets_load`,
  `secrets_get`), never by decrypting the file yourself.
