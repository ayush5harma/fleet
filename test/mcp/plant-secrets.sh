# shellcheck shell=bash
# Credential-shaped sentinels and the scan for them, shared by the MCP suites
# (test/mcp and test/agentic-clis source this file).
#
# Until 2026-11-30 the generator decrypted the GitHub token and the Prometheus
# login and wrote them into the files of all four clients. "The age key was
# unreachable, so nothing real could land there" proved nothing about a Mac whose
# key IS reachable, so the suites now do the opposite: plant a readable secrets
# file full of these values, run the generator, and look for any of them (or any
# credential SHAPE) in any file under the scratch HOME.
SENTINEL_GH='ghp_''0123456789abcdefghijklmnopqrstuvwxyzAB'
SENTINEL_PROM_URL='https://prom.sentinel.example.invalid:9090'
SENTINEL_PROM_USER='sentinel-prom-user'
SENTINEL_PROM_PASS='Sentinel-Prom-Pass-9f3a1c'
SENTINEL_GRAFANA='glsa_SentinelGrafanaToken0123456789abcdef'
SENTINEL_AWS='AKIA''SENTINELSENTINEL'

# plant_secrets <dir>: <dir>/key.txt (an age identity) and <dir>/secrets.env.age
# holding the sentinels under the names the real file uses. Status 1 without age.
plant_secrets() {
  command -v age >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1 || return 1
  mkdir -p "$1" || return 1
  rm -f "$1/key.txt" "$1/secrets.env.age"
  age-keygen -o "$1/key.txt" >/dev/null 2>&1 || return 1
  printf 'GH_TOKEN=%s\nPROM_URL=%s\nPROM_USERNAME=%s\nPROM_PASSWORD=%s\nGRAFANA_SERVICE_ACCOUNT_TOKEN=%s\nAWS_ACCESS_KEY_ID=%s\n' \
    "$SENTINEL_GH" "$SENTINEL_PROM_URL" "$SENTINEL_PROM_USER" "$SENTINEL_PROM_PASS" "$SENTINEL_GRAFANA" "$SENTINEL_AWS" \
    | age -r "$(age-keygen -y "$1/key.txt")" -o "$1/secrets.env.age"
}

# credential_leaks <tree>: one line per problem, empty when the tree is clean. A
# problem is a planted value, a credential shape (GitHub, Grafana, AWS, Slack and
# Anthropic tokens, an age or PEM private key, a literal bearer value), one of
# the Prometheus variable names, or GH_TOKEN anywhere except in mcp-remote's own
# `${GH_TOKEN}` placeholder, which is a name and not a value.
credential_leaks() {
  grep -rIlE -e "$SENTINEL_GH" -e "$SENTINEL_PROM_URL" -e "$SENTINEL_PROM_USER" -e "$SENTINEL_PROM_PASS" \
    -e "$SENTINEL_GRAFANA" -e "$SENTINEL_AWS" "$1" 2>/dev/null | sed 's/^/a planted value is in /'
  grep -rIlE -e '(ghp|gho|ghs|ghu|ghr)_[A-Za-z0-9]{36}' -e 'github_pat_[A-Za-z0-9_]{20,}' -e 'glsa_[A-Za-z0-9_]{20,}' \
    -e 'AKIA[0-9A-Z]{16}' -e 'xox[baprs]-[A-Za-z0-9-]{10,}' -e 'sk-ant-[A-Za-z0-9_-]{20,}' \
    -e '-----BEGIN [A-Z ]*PRIVATE KEY-----' -e 'AGE-SECRET-KEY-1[A-Z0-9]{20,}' \
    -e 'Bearer [A-Za-z0-9._~+/=-]{20,}' "$1" 2>/dev/null | sed 's/^/a credential shape is in /'
  grep -rIlE 'PROMETHEUS_(PASSWORD|USERNAME|URL)' "$1" 2>/dev/null | sed 's/^/a Prometheus credential name is in /'
  if grep -rIh 'GH_TOKEN' "$1" 2>/dev/null | sed 's/\${GH_TOKEN}//g' | grep -q 'GH_TOKEN'; then
    echo "GH_TOKEN appears outside the \${GH_TOKEN} placeholder"
  fi
}
