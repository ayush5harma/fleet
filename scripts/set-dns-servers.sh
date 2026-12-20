#!/usr/bin/env bash
# Declare this Mac's DNS resolvers on the network services a host names.
#
# Usage: set-dns-servers.sh [--check] [--services "Wi-Fi,USB 10/100/1000 LAN"] [<server> ...]
#
#   no servers   restore the named services to whatever DHCP hands out
#                ("Empty"), which is also the reversal of a previous run
#   --services   comma-separated service names, exactly as
#                `networksetup -listallnetworkservices` prints them; default
#                "Wi-Fi". A name this Mac does not have (or that is disabled)
#                is reported and skipped, never created.
#   --check      print what would change and write nothing (exit 0 either way)
#
# Run from hosts/common/network.nix's activation block as ROOT, on every
# switch, when `sc.network.dnsServers` is non-empty. Idempotent: it reads each
# service back first and prints only what it actually changed, so a healthy
# switch is silent.
#
# WHY (measured on the personal Mac, 2026-09-20, read-only):
#   - an uncached lookup through the SYSTEM resolver path (dscacheutil, i.e.
#     what every app gets) averaged 255.7 ms over six fresh labels
#   - the same lookups sent straight at one resolver: 1.1.1.1 29.7 ms,
#     the router 32.0 ms, 8.8.8.8 32.0 ms, 9.9.9.9 121.7 ms
#   - of the two ISP resolvers DHCP hands this network, 2401:4900:50:9::7e9
#     answered in 29.7 ms and 2401:4900:50:9::19d in 162.5 ms with one query
#     in three timing out altogether
#   Naming fast anycast resolvers takes the slow, lossy server out of the list,
#   and that is all the change was shown to do: re-measured after the switch
#   (generation 70, 2026-09-20) the system resolver path was still 304.0 ms
#   uncached while each declared resolver answered in 34 to 61 ms and a bare
#   dig through the same order in 33.2 ms. The gap is mDNSResponder's own path
#   (A and AAAA, negative-answer handling, retries), not the upstream; the
#   255.7 ms figure above was taken against a different zone and is not its
#   baseline. Report: ~/.cache/system-config/performance/dns-after-switch.md
#
# WHY A SERVICE LIST rather than every service (PR #30 review, F3): the first
# version wrote all four enabled services on this Mac, including Thunderbolt
# Bridge, which is a link-local service that will never carry a lookup, and
# iPhone USB. A laptop's resolvers are a travelling setting, so the fewer
# services carry the declaration the fewer places have to be undone in a
# strange network. Wi-Fi is the default because it is the one that carries
# internet traffic here; add a service to `sc.network.dnsServices` when it
# genuinely does too.
#
# WHAT THIS DOES NOT TOUCH, and the reason it is safe to run on a Mac in the
# NetBird mesh: `networksetup -setdnsservers` writes the SETUP half of one
# network service's key (Setup:/Network/Service/<service id>/DNS). NetBird's
# match-domain resolvers are separate synthetic services in the dynamic store
# -- `scutil list .*/DNS` on the personal Mac that day returned
# State:/Network/Service/NetBird-Match-0/DNS and
# State:/Network/Service/NetBird-Search-0/DNS beside the Wi-Fi service's own
# key -- so the supplemental resolvers for the employer's internal zone, for
# the mesh's own search domain and for its reverse zone are not in this
# file's reach. `.local` is mDNS and is likewise its own resolver. A
# per-domain `/etc/resolver/<site>` file outranks a service's list as well,
# which is what keeps the selective VPN working once it is armed.
#
# THE COST, and it is not only the sign-in page: on a captive network that
# blocks outbound 53, a declared resolver means macOS's own probe of
# captive.apple.com cannot resolve either, so the sign-in sheet may never
# appear and the symptom is "the internet is broken" with no hint of why.
# The per-incident fix is `sudo networksetup -setdnsservers Wi-Fi Empty`; note
# that the NEXT `nix-switch` re-applies the declaration, so the DURABLE opt-out
# is emptying `sc.network.dnsServers` in the host's own default.nix.

set -uo pipefail

NETWORKSETUP=/usr/sbin/networksetup
CHECK=0
WANT_CSV="Wi-Fi"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --check)    CHECK=1; shift ;;
    # The arity check is not decoration: bash's `shift 2` with one positional
    # parameter left FAILS and shifts NOTHING, so `$1` stays --services and this
    # loop spins for ever with no output at all. Measured 2026-09-20 (PR #30
    # delta review, D3): still running after 4 s, silent. The flake always
    # passes a value; the usage line above is what invites a human to.
    --services)
      [ "$#" -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "  DNS: --services needs a value"; exit 2; }
      WANT_CSV="$2"; shift 2 ;;
    --)         shift; break ;;
    *)          break ;;
  esac
done

SERVERS=("$@")
[ "${#SERVERS[@]}" -eq 0 ] && SERVERS=("Empty")

[ -x "$NETWORKSETUP" ] || { echo "  networksetup not found -- skipping DNS"; exit 0; }

want="${SERVERS[*]}"
changed=0

# The enabled services, once: the header sentence goes, a DISABLED service is
# marked with a leading asterisk and is not a name we may pass back, and blank
# lines go with them. This is a SIMPLIFICATION taken while scoping the write,
# not a bug fix -- the loop it replaced was correct.
#
# The bash 3.2 trap it walked past is worth recording with the premise that
# actually reproduces (PR #30 delta review, D1; measured on /bin/bash
# 3.2.57(1) arm64-apple-darwin26, 2026-09-20). bash 3.2 rejects an
# empty-string `case` pattern when the `case` sits inside a COMMAND
# substitution:
#
#   v="$(while IFS= read -r x; do case "$x" in ''|A*) continue ;; esac
#        done < <(printf 'Ax\nWi-Fi\n'))"
#   -> command substitution: syntax error near unexpected token `newline'
#
# and it does it in the worst possible way: `bash -n` is silent, shellcheck is
# silent, the script exits 0, and the variable captures the raw text of the
# loop body. The SAME loop at top level, fed by a PROCESS substitution, parses
# and runs correctly on the same shell -- which is what this file had, so
# nothing here was ever broken. Avoid the command-substitution form; the
# top-level one is fine.
enabled="$("$NETWORKSETUP" -listallnetworkservices 2>/dev/null \
  | /usr/bin/sed -e '/^An asterisk/d' -e '/^\*/d' -e '/^[[:space:]]*$/d')"

# An EMPTY list means there is nothing to write, and it has to be caught before
# the array exists: `read -r -a` over an empty string leaves WANT_SERVICES
# unset, and on bash 3.2 under `set -u` expanding it aborts with
# "WANT_SERVICES[@]: unbound variable" (measured 2026-09-20, PR #30 delta
# review, D4). `sc.network.dnsServices = [ ]` renders exactly this, and
# network.nix also refuses that combination at evaluation time, so this is the
# second of two gates rather than the only one.
if [ -z "$WANT_CSV" ]; then
  echo "  DNS: no network services named -- nothing to do"
  exit 0
fi

# bash 3.2 is what /bin/bash is here, so split with IFS rather than readarray.
IFS=',' read -r -a WANT_SERVICES <<< "$WANT_CSV"

for svc in "${WANT_SERVICES[@]}"; do
  # Trim the spaces a human may leave around a comma; the names themselves
  # contain spaces, so only the edges are touched.
  svc="${svc#"${svc%%[![:space:]]*}"}"
  svc="${svc%"${svc##*[![:space:]]}"}"
  [ -n "$svc" ] || continue

  if ! printf '%s\n' "$enabled" | /usr/bin/grep -Fxq "$svc"; then
    echo "  DNS: no enabled network service called '$svc' on this Mac -- skipped"
    continue
  fi

  have="$("$NETWORKSETUP" -getdnsservers "$svc" 2>/dev/null | /usr/bin/tr '\n' ' ')"
  have="${have% }"
  # The "none set" answer is a SENTENCE, not a list; normalise it to the same
  # word the caller passes to ask for DHCP.
  case "$have" in
    There\ aren\'t\ any*) have="Empty" ;;
  esac

  [ "$have" = "$want" ] && continue

  if [ "$CHECK" -eq 1 ]; then
    echo "  DNS on '$svc' would change: ${have:-<unreadable>} -> $want"
    changed=$((changed + 1))
    continue
  fi

  if "$NETWORKSETUP" -setdnsservers "$svc" "${SERVERS[@]}" >/dev/null 2>&1; then
    echo "  DNS on '$svc': ${have:-<unreadable>} -> $want"
    changed=$((changed + 1))
  else
    echo "  WARNING: could not set DNS on '$svc' (needs root?) -- left as ${have:-<unreadable>}"
  fi
done

[ "$changed" -eq 0 ] && [ "$CHECK" -eq 1 ] && echo "  DNS already $want on: $WANT_CSV"

exit 0
