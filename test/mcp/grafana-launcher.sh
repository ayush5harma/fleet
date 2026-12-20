#!/usr/bin/env bash
# scripts/mcp-grafana-launcher.sh: where it sources its helpers from, and that it
# still finds the token when an agy profile has made HOME a folder with nothing in
# it. Offline: the token is a planted sentinel, and the launcher's preflight talks
# to a throwaway server on 127.0.0.1 that answers 401, which ends the launch before
# anything is exec'd (so the real mcp-grafana never starts) and records which token
# the launcher sent.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LAUNCHER="$W/scripts/mcp-grafana-launcher.sh"
T="$(mktemp -d)"
SERVER_PID=""
trap '[ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin"
# shellcheck source=plant-secrets.sh
. "$W/test/mcp/plant-secrets.sh"
plant_secrets "$T/plant" || { printf '  SKIP  age is not on PATH\n'; printf '  0 passed, 0 failed\n'; exit 77; }
# The launcher stops before the preflight when mcp-grafana is not on its seeded PATH.
if ! bash -c '. "$1/scripts/lib/paths.sh"; sc_seed_path; command -v mcp-grafana' _ "$W" >/dev/null 2>&1; then
  printf '  SKIP  mcp-grafana is not installed here\n'; printf '  0 passed, 0 failed\n'; exit 77
fi

python3 - "$T/port" "$T/seen" "$T/paths" <<'PY' &
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        open(sys.argv[2], "a").write(self.headers.get("Authorization", "") + "\n")
        open(sys.argv[3], "a").write(self.path + "\n")
        self.send_response(401); self.end_headers()
    def log_message(self, *args): pass
server = http.server.HTTPServer(("127.0.0.1", 0), H)
open(sys.argv[1], "w").write(str(server.server_port))
server.serve_forever()
PY
SERVER_PID=$!
for _ in $(seq 100); do [ -s "$T/port" ] && break; sleep 0.05; done
URL="http://127.0.0.1:$(cat "$T/port")/"

# bounded <command...>: with no input and at most 30 s. A launcher that got past
# its preflight has exec'd the real server, which would otherwise sit reading
# this suite's stdin for ever; the alarm survives the exec.
bounded() { perl -e 'alarm 30; exec @ARGV or die "exec: $!\n"' "$@" </dev/null; }
# launch <script> <extra env...>: the launcher in an empty environment but for a PATH and what is given.
launch() {
  local script="$1"; shift
  : > "$T/seen"; : > "$T/paths"
  bounded env -i PATH="$PATH" GRAFANA_URL="$URL" "$@" bash "$script" 2>&1
}
mkdir -p "$T/home"
SENT="Authorization: Bearer $SENTINEL_GRAFANA"

out="$(launch "$LAUNCHER" HOME="$T/home" AGE_KEY_FILE="$T/plant/key.txt" SECRETS_ENC="$T/plant/secrets.env.age" SC_PATHS_ENV="$T/none")"
case "$out" in *"HTTP 401"*) ok "the launcher finds the token and gets as far as the preflight" ;; *) bad "baseline: $out" ;; esac
[ "$(head -n 1 "$T/seen" | tr -d '\r')" = "${SENT#Authorization: }" ] && ok "... sending the token from the secrets file" || bad "the preflight sent '$(cat "$T/seen")'"

# The helpers come from the script's real path, not from a lib/ beside the link or a checkout under HOME.
mkdir -p "$T/bin/lib" "$T/home/Github/system-config/scripts/lib" "$T/copy"
ln -s "$LAUNCHER" "$T/bin/mcp-grafana-launcher"
for f in paths.sh proc.sh secrets.sh; do
  printf 'touch "%s/planted-link-%s"\n' "$T" "$f" > "$T/bin/lib/$f"
  printf 'touch "%s/planted-checkout-%s"\n' "$T" "$f" > "$T/home/Github/system-config/scripts/lib/$f"
done
out="$(launch "$T/bin/mcp-grafana-launcher" HOME="$T/home" AGE_KEY_FILE="$T/plant/key.txt" SECRETS_ENC="$T/plant/secrets.env.age" SC_PATHS_ENV="$T/none")"
ls "$T"/planted-link-* >/dev/null 2>&1 && bad "code from the lib/ beside the link ran" || ok "a lib/ beside the link is never sourced"
case "$out" in *"HTTP 401"*) ok "started through a link, the launcher still works from the real lib" ;; *) bad "through a link: $out" ;; esac
cp "$LAUNCHER" "$T/copy/mcp-grafana-launcher"
out="$(launch "$T/copy/mcp-grafana-launcher" HOME="$T/home" AGE_KEY_FILE="$T/plant/key.txt" SECRETS_ENC="$T/plant/secrets.env.age" SC_PATHS_ENV="$T/none")"
case "$out" in *"cannot locate scripts/lib"*) ok "with no lib/ beside the real path the launch stops and says so" ;; *) bad "no lib beside the real path: $out" ;; esac
ls "$T"/planted-checkout-* >/dev/null 2>&1 && bad "code from a checkout under HOME ran" || ok "... without falling back to a checkout under HOME"

# Under an agy profile HOME is a folder with neither the clone nor the iCloud key.
mkdir -p "$T/profile-home" "$T/real/Github/system-config" "$T/real/Library/Mobile Documents/com~apple~CloudDocs/Documents/[90] System" "$T/declared"
cp "$T/plant/secrets.env.age" "$T/real/Github/system-config/secrets.env.age"
cp "$T/plant/key.txt" "$T/real/Library/Mobile Documents/com~apple~CloudDocs/Documents/[90] System/age-key.txt"
# A copy outside any checkout (run from this one, secrets.sh would be given this
# checkout, which is right and not what is asked here).
mkdir -p "$T/stand/scripts"; cp -R "$W/scripts/lib" "$T/stand/scripts/lib"; cp "$LAUNCHER" "$T/stand/scripts/mcp-grafana-launcher.sh"
out="$(launch "$T/stand/scripts/mcp-grafana-launcher.sh" HOME="$T/profile-home" AGY_PROFILE_REAL_HOME="$T/real" SC_PATHS_ENV="$T/none")"
case "$out" in *"cannot find the checkout that holds secrets.env.age"*) ok "a clone under the real home is not guessed: the launch says what is missing" ;; *) bad "profile HOME, real home named, no declared checkout: $out" ;; esac
case "$out" in *"HTTP 401"*) bad "the token was found by guessing a checkout under the real home" ;; *) ok "... and no token is sent" ;; esac
cp "$T/plant/secrets.env.age" "$T/declared/secrets.env.age"
printf "SC_AGE_KEY='%s'\nSC_SYSTEM_REPO='%s'\n" "$T/plant/key.txt" "$T/declared" > "$T/declared/paths.env"
out="$(launch "$LAUNCHER" HOME="$T/profile-home" SC_PATHS_ENV="$T/declared/paths.env")"
case "$out" in *"HTTP 401"*) ok "the paths declared in paths.env are used whatever HOME is" ;; *) bad "profile HOME, declared paths: $out" ;; esac

# ── Which Grafana, which Vault, and what to tell the operator ───────────────
# The launcher names no deployment. The registry entry that starts it carries
# the address in its env (GRAFANA_URL), with VAULT_ADDR beside it when the
# token may come from a Vault and GRAFANA_TOKEN_HINT for what to do about a
# rejected token; the launcher has no default for any of them.
PLANTED=(HOME="$T/home" AGE_KEY_FILE="$T/plant/key.txt" SECRETS_ENC="$T/plant/secrets.env.age" SC_PATHS_ENV="$T/none")
# The launch that was told nothing stops BEFORE the secrets are opened. The
# probe: an age key that does not exist, which the secrets loader names on
# stderr the moment it is reached (the control run below shows that it does).
NOKEY=(HOME="$T/home" AGE_KEY_FILE="$T/no-such-key" SECRETS_ENC="$T/plant/secrets.env.age" SC_PATHS_ENV="$T/none")
out="$(bounded env -i PATH="$PATH" "${NOKEY[@]}" bash "$LAUNCHER" 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && ok "with no GRAFANA_URL the launch stops" || bad "with no GRAFANA_URL the launcher went on (rc=$rc): $out"
case "$out" in *"GRAFANA_URL is not set"*) ok "... and says the address is missing" ;; *) bad "no GRAFANA_URL: the message does not name it: $out" ;; esac
case "$out" in *"secrets:"*) bad "no GRAFANA_URL: the secrets were opened first: $out" ;; *) ok "... before the secrets are opened" ;; esac
out="$(launch "$LAUNCHER" "${NOKEY[@]}")"
case "$out" in *"secrets: age key missing"*) ok "(control: with an address, that same launch does reach the secrets)" ;; *) bad "the probe for an opened secrets file no longer works: $out" ;; esac
# An address that is no address: a placeholder nobody resolved, a bare host.
for junk in '$grafana_url' 'dash.example.com' 'ftp://dash.example.com/'; do
  out="$(bounded env -i PATH="$PATH" "${NOKEY[@]}" GRAFANA_URL="$junk" bash "$LAUNCHER" 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && case "$out" in *"not an http"*) true ;; *) false ;; esac && case "$out" in *"secrets:"*) false ;; *) true ;; esac; then
    ok "GRAFANA_URL=$junk is refused the same way, before the secrets"
  else
    bad "GRAFANA_URL=$junk (rc=$rc): $out"
  fi
done

out="$(launch "$LAUNCHER" "${PLANTED[@]}")"
case "$out" in *"usually expired"*) ok "a rejected token gets the general advice" ;; *) bad "401, no hint: $out" ;; esac
out="$(launch "$LAUNCHER" "${PLANTED[@]}" GRAFANA_TOKEN_HINT="Ask the quokka desk for the shared token.")"
case "$out" in *"Ask the quokka desk for the shared token."*) ok "... and the deployment's own hint when the entry carries one" ;; *) bad "401 with a hint: $out" ;; esac

# Vault: only when a path is set, and only at the address the entry names. A
# stand-in `vault` in a scratch home's ~/.local/bin (a folder the launcher
# seeds) records the address it was run against and answers with $VAULT_SAYS.
mkdir -p "$T/vhome/.local/bin"
cat > "$T/vhome/.local/bin/vault" <<STUB
#!/bin/bash
printf '%s|%s\n' "\${VAULT_ADDR:-}" "\$*" >> "$T/vault-calls"
[ -n "\${VAULT_SAYS:-}" ] || exit 2
printf '%s\n' "\$VAULT_SAYS"
STUB
chmod +x "$T/vhome/.local/bin/vault"
VAULTED=(HOME="$T/vhome" AGE_KEY_FILE="$T/plant/key.txt" SECRETS_ENC="$T/plant/secrets.env.age" SC_PATHS_ENV="$T/none" GRAFANA_VAULT_PATH="kv/team/token")
sent() { head -n 1 "$T/seen" | tr -d '\r'; }
# A real vault in a system profile would be found ahead of the stand-in.
if [ "$(env -i PATH="$PATH" HOME="$T/vhome" bash -c '. "$1/scripts/lib/paths.sh"; sc_seed_path; command -v vault' _ "$W" 2>/dev/null)" = "$T/vhome/.local/bin/vault" ]; then
  : > "$T/vault-calls"
  out="$(launch "$LAUNCHER" "${VAULTED[@]}")"
  case "$out" in *VAULT_ADDR*) ok "a Vault path with no VAULT_ADDR: the launcher says which variable is missing" ;; *) bad "vault path, no address: $out" ;; esac
  [ ! -s "$T/vault-calls" ] && ok "... asks no Vault" || bad "vault path, no address: vault was run: $(cat "$T/vault-calls")"
  [ "$(sent)" = "${SENT#Authorization: }" ] && ok "... and goes on with the stored token" || bad "vault path, no address: the preflight sent '$(cat "$T/seen")'"

  out="$(launch "$LAUNCHER" "${VAULTED[@]}" VAULT_ADDR="https://vault.example.test")"
  [ "$(cat "$T/vault-calls")" = "https://vault.example.test|kv get -field=token kv/team/token" ] \
    && ok "with VAULT_ADDR the Vault at that address is asked, once" || bad "vault path and address: vault calls were '$(cat "$T/vault-calls")'"
  [ "$(sent)" = "${SENT#Authorization: }" ] && ok "... and a Vault that gives nothing leaves the stored token in use" || bad "vault gives nothing: the preflight sent '$(cat "$T/seen")'"

  out="$(launch "$LAUNCHER" "${VAULTED[@]}" VAULT_ADDR="https://vault.example.test" VAULT_SAYS="from-the-vault")"
  [ "$(sent)" = "Bearer from-the-vault" ] && ok "a token the Vault gives is the one sent" || bad "vault gives a token: the preflight sent '$(cat "$T/seen")'"
  case "$out" in *"came from Vault"*) ok "... and a rejection of it blames the Vault's value, not the stored one" ;; *) bad "vault token rejected: $out" ;; esac
else
  printf '  SKIP  a vault ahead of ~/.local/bin on the seeded PATH: the Vault cases need the stand-in\n'
fi

printf '  %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
