#!/usr/bin/env bash
# scripts/mcp-secret-launcher.sh: a server that needs a credential gets it when
# it STARTS, from secrets.env.age, in its environment and nowhere else.
#
# Offline: a scratch age key and a scratch secrets file hold the sentinel values
# of plant-secrets.sh, and the "server" is /usr/bin/env or a shell snippet that
# prints what it was given. Nothing real is read.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LAUNCHER="$W/scripts/mcp-secret-launcher.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin"
# shellcheck source=plant-secrets.sh
. "$W/test/mcp/plant-secrets.sh"
plant_secrets "$T/plant" || { printf '  SKIP  age is not on PATH\n'; printf '  0 passed, 0 failed\n'; exit 77; }

# launch <bash> <profile> <command...>: run the launcher in an empty environment
# but for a PATH, a scratch HOME and the planted key and secrets.
launch() {
  local sh="$1"; shift
  env -i PATH="$PATH" HOME="$T/home" AGE_KEY_FILE="$T/plant/key.txt" SECRETS_ENC="$T/plant/secrets.env.age" \
    SC_PATHS_ENV="$T/none" "$sh" "$LAUNCHER" "$@"
}
mkdir -p "$T/home"

for sh in /bin/bash "$(command -v bash)"; do
  label="$("$sh" -c 'echo bash ${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}')"
  out="$(launch "$sh" github -- /usr/bin/env 2>/dev/null)"
  [ "$(printf '%s\n' "$out" | grep '^GH_TOKEN=')" = "GH_TOKEN=$SENTINEL_GH" ] \
    && ok "$label: github hands the child GH_TOKEN, read from the secrets file" \
    || bad "$label: github did not hand over GH_TOKEN"
  printf '%s\n' "$out" | grep -qE 'PROM|AWS_|GRAFANA' \
    && bad "$label: github also handed over another secret" \
    || ok "$label: only the profile's own secret is handed over (no PROM, AWS or Grafana values)"
  out="$(launch "$sh" prometheus -- /usr/bin/env 2>/dev/null)"
  [ "$(printf '%s\n' "$out" | grep -E '^PROMETHEUS_' | sort | tr '\n' ' ')" = "PROMETHEUS_PASSWORD=$SENTINEL_PROM_PASS PROMETHEUS_URL=$SENTINEL_PROM_URL PROMETHEUS_USERNAME=$SENTINEL_PROM_USER " ] \
    && ok "$label: prometheus hands over the three variables under the server's own names" \
    || bad "$label: prometheus variables wrong: $(printf '%s\n' "$out" | grep -E 'PROM' | head -3)"
  printf '%s\n' "$out" | grep -qE '^(GH_TOKEN|AWS_|GRAFANA)' \
    && bad "$label: prometheus also handed over another secret" \
    || ok "$label: and nothing else"
done

# The command line the child receives is exactly the one given: no value rides on it.
args="$(launch bash github -- /bin/sh -c 'printf "%s|" "$0" "$@"' one two three 2>/dev/null)"
[ "$args" = "one|two|three|" ] && ok "the child's arguments are exactly those given" || bad "the child's arguments changed: $args"
launch bash github -- /bin/sh -c 'ps -o args= -p $$' 2>/dev/null | grep -qF "$SENTINEL_GH" \
  && bad "the token is visible on the child's command line" || ok "the token is not on the child's command line"

# mcp-remote expands ${GH_TOKEN} from its own environment, so the placeholder in
# the generated args needs the variable set in the child, whatever else it is.
out="$(launch bash github -- /bin/sh -c 'printf "%s" "Authorization:Bearer ${GH_TOKEN}"' 2>/dev/null)"
[ "$out" = "Authorization:Bearer $SENTINEL_GH" ] && ok "a \${GH_TOKEN} placeholder expands in the child to the token" || bad "placeholder expansion: $out"

# Rotation is secrets-edit alone: the next start reads the new value.
printf 'GH_TOKEN=ghp_''ROTATEDROTATEDROTATEDROTATEDROTATEDRO\n' | age -r "$(age-keygen -y "$T/plant/key.txt")" -o "$T/plant/secrets.env.age"
launch bash github -- /usr/bin/env 2>/dev/null | grep -q '^GH_TOKEN=ghp_ROTATED' \
  && ok "a rotated secret is picked up at the next start, with no config regenerated" || bad "rotation was not picked up"

# A missing required secret ends the launch, naming the variable and never a value.
printf 'GRAFANA_SERVICE_ACCOUNT_TOKEN=x\n' | age -r "$(age-keygen -y "$T/plant/key.txt")" -o "$T/plant/secrets.env.age"
err="$(launch bash github -- /usr/bin/env 2>&1 >/dev/null)"; rc=$?
[ "$rc" = 1 ] && ok "no GH_TOKEN anywhere: status 1" || bad "no GH_TOKEN: status $rc"
case "$err" in *"no value for GH_TOKEN"*"secrets-edit"*) ok "and the line says which variable and what to do" ;; *) bad "the missing-secret line is unclear: $err" ;; esac
# The environment is a fallback when the key cannot be read, never an override.
out="$(env -i PATH="$PATH" HOME="$T/home" AGE_KEY_FILE="$T/none" SECRETS_ENC="$T/plant/secrets.env.age" SC_PATHS_ENV="$T/none" GH_TOKEN=from-the-environment bash "$LAUNCHER" github -- /usr/bin/env 2>/dev/null | grep '^GH_TOKEN=')"
[ "$out" = "GH_TOKEN=from-the-environment" ] && ok "an unreadable key falls back to the environment's value" || bad "environment fallback: $out"
plant_secrets "$T/plant" >/dev/null
out="$(env -i PATH="$PATH" HOME="$T/home" AGE_KEY_FILE="$T/plant/key.txt" SECRETS_ENC="$T/plant/secrets.env.age" SC_PATHS_ENV="$T/none" GH_TOKEN=stale-from-shell bash "$LAUNCHER" github -- /usr/bin/env 2>/dev/null | grep '^GH_TOKEN=')"
[ "$out" = "GH_TOKEN=$SENTINEL_GH" ] && ok "a readable secrets file beats a stale value in the shell" || bad "secrets file did not win: $out"

# Prometheus's username and password are optional; only the URL is required.
printf 'PROM_URL=https://only-a-url.invalid\n' | age -r "$(age-keygen -y "$T/plant/key.txt")" -o "$T/plant/secrets.env.age"
out="$(launch bash prometheus -- /usr/bin/env 2>/dev/null)"
printf '%s\n' "$out" | grep -qx 'PROMETHEUS_URL=https://only-a-url.invalid' && ! printf '%s\n' "$out" | grep -q 'PROMETHEUS_PASSWORD' \
  && ok "prometheus starts with a URL and no login" || bad "prometheus without a login did not start"

# Usage.
launch bash nosuchprofile -- /usr/bin/env >/dev/null 2>&1; [ "$?" = 2 ] && ok "an unknown profile is status 2" || bad "unknown profile status"
launch bash github >/dev/null 2>&1; [ "$?" = 2 ] && ok "no command is a usage error" || bad "no command status"

# The helpers come from the script's REAL path (~/.local/bin/<name> is a link), never
# from the lib/ beside the link or from a checkout under HOME: what is sourced runs
# in the process that decrypts the secrets.
plant_secrets "$T/plant" >/dev/null
mkdir -p "$T/bin/lib" "$T/copy"
ln -s "$LAUNCHER" "$T/bin/mcp-secret-launcher"
for f in paths.sh secrets.sh; do printf 'touch "%s/planted-%s"\n' "$T" "$f" > "$T/bin/lib/$f"; done
out="$(env -i PATH="$PATH" HOME="$T/home" AGE_KEY_FILE="$T/plant/key.txt" SECRETS_ENC="$T/plant/secrets.env.age" SC_PATHS_ENV="$T/none" \
  bash "$T/bin/mcp-secret-launcher" github -- /usr/bin/env 2>/dev/null | grep '^GH_TOKEN=')"
[ ! -e "$T/planted-paths.sh" ] && [ ! -e "$T/planted-secrets.sh" ] && ok "a lib/ beside the link is never sourced" || bad "code from the lib/ beside the link ran"
[ "$out" = "GH_TOKEN=$SENTINEL_GH" ] && ok "started through a link, the launcher still delivers the secret from the real lib" || bad "through a link: $out"
cp "$LAUNCHER" "$T/copy/mcp-secret-launcher"
mkdir -p "$T/home/Github/system-config/scripts/lib"
for f in paths.sh secrets.sh; do printf 'touch "%s/planted-checkout-%s"\n' "$T" "$f" > "$T/home/Github/system-config/scripts/lib/$f"; done
err="$(env -i PATH="$PATH" HOME="$T/home" AGE_KEY_FILE="$T/plant/key.txt" SECRETS_ENC="$T/plant/secrets.env.age" SC_PATHS_ENV="$T/none" \
  bash "$T/copy/mcp-secret-launcher" github -- /usr/bin/env 2>&1 >/dev/null)"; rc=$?
[ "$rc" = 1 ] && ok "with no lib/ beside the real path the launch stops (status 1)" || bad "no lib beside the real path: status $rc"
case "$err" in *"cannot locate scripts/lib"*) ok "... and says so" ;; *) bad "... and says so ($err)" ;; esac
[ ! -e "$T/planted-checkout-paths.sh" ] && ok "... without falling back to a checkout under HOME" || bad "code from a checkout under HOME ran"

# Under an agy profile HOME is the profile's folder, which has neither the clone nor
# the iCloud key: the declared paths are what is read, and the key under the real
# home. A clone under the real home is NOT found by guessing (2026-12-13).
mkdir -p "$T/profile-home" "$T/real/Github/system-config" "$T/real/Library/Mobile Documents/com~apple~CloudDocs/Documents/[90] System" "$T/declared"
cp "$T/plant/secrets.env.age" "$T/real/Github/system-config/secrets.env.age"
cp "$T/plant/key.txt" "$T/real/Library/Mobile Documents/com~apple~CloudDocs/Documents/[90] System/age-key.txt"
# A copy outside any checkout (a launcher run from this checkout would be
# given this checkout by secrets.sh, which is right and not what is asked here).
mkdir -p "$T/stand/scripts"; cp -R "$W/scripts/lib" "$T/stand/scripts/lib"; cp "$LAUNCHER" "$T/stand/scripts/mcp-secret-launcher.sh"
out="$(env -i PATH="$PATH" HOME="$T/profile-home" AGY_PROFILE_REAL_HOME="$T/real" SC_PATHS_ENV="$T/none" \
  bash "$T/stand/scripts/mcp-secret-launcher.sh" github -- /usr/bin/env 2>"$T/err" | grep '^GH_TOKEN=')"
[ -z "$out" ] && ok "a clone sitting under the real home is not guessed: no secret is delivered" || bad "a guessed checkout under the real home was used: '$out'"
grep -q 'cannot find the checkout that holds secrets.env.age' "$T/err" && ok "... and the launch says what is missing, in one line" || bad "no clear line without a declared checkout: $(cat "$T/err")"
[ "$(wc -l < "$T/err" | tr -d ' ')" = 1 ] && ok "... exactly one" || bad "more than one line on stderr: $(cat "$T/err")"
cp "$T/plant/secrets.env.age" "$T/declared/secrets.env.age"
printf "SC_AGE_KEY='%s'\nSC_SYSTEM_REPO='%s'\n" "$T/plant/key.txt" "$T/declared" > "$T/declared/paths.env"
out="$(env -i PATH="$PATH" HOME="$T/profile-home" SC_PATHS_ENV="$T/declared/paths.env" \
  bash "$LAUNCHER" github -- /usr/bin/env 2>/dev/null | grep '^GH_TOKEN=')"
[ "$out" = "GH_TOKEN=$SENTINEL_GH" ] && ok "the paths declared in paths.env are used whatever HOME is" || bad "profile HOME with declared paths: '$out'"
out="$(env -i PATH="$PATH" HOME="$T/profile-home" SC_PATHS_ENV="$T/declared/paths.env" \
  bash "$LAUNCHER" github -- /usr/bin/env 2>/dev/null | grep -c 'SC_AGE_KEY\|SC_SYSTEM_REPO')"
[ "$out" = 0 ] && ok "the declared paths are not exported to the server" || bad "paths.env values reached the child"

# The registry and the launcher agree: every secret_profile the registry names is
# one the launcher implements, and every server that names one starts through it
# with that profile first.
plant_secrets "$T/plant" >/dev/null
profiles="$(jq -r '.servers[] | select(.secret_profile) | .secret_profile' "$W/mcp-registry.json" | sort -u)"
[ -n "$profiles" ] && ok "the registry names secret profiles ($(printf '%s' "$profiles" | tr '\n' ' '))" || bad "the registry names no secret profile"
for p in $profiles; do
  launch bash "$p" -- /usr/bin/true >/dev/null 2>&1 && ok "profile $p: the launcher implements it" || bad "profile $p: the launcher refuses it"
done
bad_args="$(jq -r '.servers[] | select(.secret_profile) | select((.proxy // .).args[0] != .secret_profile) | .id' "$W/mcp-registry.json")"
[ -z "$bad_args" ] && ok "each such server passes its own profile first" || bad "servers whose launcher profile differs from secret_profile: $bad_args"
nix_profiles="$(sed -n 's/^  secretProfiles = \[\(.*\)\];/\1/p' "$W/checks/mcp-registry.nix" | tr -d '"' | tr ' ' '\n' | grep . | sort | tr '\n' ' ')"
[ "$nix_profiles" = "github prometheus " ] && ok "checks/mcp-registry.nix lists the same profiles as the launcher" || bad "checks/mcp-registry.nix profile list differs: [$nix_profiles]"

printf '  %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
