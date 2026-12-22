#!/usr/bin/env bash
# tools-update's parallel group and curl_retry's no-retry rule (#207), lifted
# out of the REAL scripts and driven with stubs:
#   - curl_retry stops after one try on a 403 or 404, still retries a 429, a
#     408 and a network failure, and returns a 200's body;
#   - the toolbox, gcloud and AWS CLI blocks run as one group: together
#     (wall clock well under the sum), each reported under its own header with
#     its duration, a failed block failing the script's `fail` and only its own
#     step, and a TERM, or a Ctrl-C under /bin/bash 3.2 and bash 5, mid-group
#     leaving no installer running.
# Offline: curl, curl_retry, uv and the installed tools are stubs, HOME is a
# scratch directory.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

echo "================ 1. curl_retry: a definitive 4xx is not retried =========="
awk '/^curl_retry\(\) \{/,/^}/' "$W/scripts/lib/installers.sh" >"$T/curl-retry.sh"
[ -s "$T/curl-retry.sh" ] || { bad "could not lift curl_retry"; exit 1; }
cr() {   # cr <answer>: rc, number of curl calls, stdout, stderr
  (
    # shellcheck disable=SC1091
    . "$T/curl-retry.sh"
    sleep() { :; }
    curl() {   # the answer is the last argument, after curl_retry's own flags
      local a; for a; do :; done
      echo x >>"$T/curl.calls"
      case "$a" in
        ok)  echo "the body" ;;
        net) echo "curl: (7) Failed to connect to example.invalid port 443" >&2; return 7 ;;
        *)   echo "curl: (22) The requested URL returned error: $a" >&2; return 22 ;;
      esac
    }
    : >"$T/curl.calls"
    curl_retry 10 "$1" >"$T/cr.out" 2>"$T/cr.err"
    echo "rc=$? calls=$(wc -l <"$T/curl.calls" | tr -d ' ')"
  )
}
is "a 403 is tried once"            "$(cr 403)" "rc=1 calls=1"
says "and curl's message is kept"   "$(cat "$T/cr.err")" "returned error: 403"
saysnt "with no retry notice"       "$(cat "$T/cr.err")" "retrying"
is "a 404 is tried once"            "$(cr 404)" "rc=1 calls=1"
is "a 429 is retried (4 tries)"     "$(cr 429)" "rc=1 calls=4"
is "a 408 is retried (4 tries)"     "$(cr 408)" "rc=1 calls=4"
is "a network failure is retried"   "$(cr net)" "rc=1 calls=4"
is "a 200 succeeds at once"         "$(cr ok)" "rc=0 calls=1"
is "and returns the body"           "$(cat "$T/cr.out")" "the body"
is "no temp file is left"           "$(find "$T" -maxdepth 1 -name 'curl-retry.??????' | wc -l | tr -d ' ')" "0"

echo "================ 2. the tool blocks run as one group ==============="
sed -n '/^# ── Google Cloud Toolbox, gcloud, AWS CLI: one parallel group/,/^echo "  \[parallel\] toolbox, gcloud/p' \
  "$W/scripts/tools-update.sh" >"$T/group.sh"
if grep -q '^par_end' "$T/group.sh" && grep -q '^_tu_aws()' "$T/group.sh"; then
  ok "lifted the group out of the real tools-update.sh ($(wc -l <"$T/group.sh" | tr -d ' ') lines)"
else
  bad "could not lift the group out of tools-update.sh"; printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"; exit 1
fi
H="$T/home"
mkdir -p "$H/.local/bin" "$H/google-cloud-sdk/bin" "$H/.local/share/aws-cli"
printf '#!/bin/sh\necho "toolbox version 1.0.0+binary.darwin.arm64.abc"\n' >"$H/.local/bin/toolbox"
# gcloud's block compares VERSION with the channel's release and only then runs
# `components update`; the stub plays that update (the sleep) and moves VERSION.
printf '1.0.0\n' >"$H/google-cloud-sdk/VERSION"
printf '#!/bin/sh\nsleep "${STEP_SLEEP:-0}"\necho 2.0.0 >"$(dirname "$0")/../VERSION"\n' >"$H/google-cloud-sdk/bin/gcloud"
printf '#!/bin/sh\necho "aws-cli/2.0.0 Python/3.13"\n' >"$H/.local/share/aws-cli/aws"
chmod +x "$H/.local/bin/toolbox" "$H/google-cloud-sdk/bin/gcloud" "$H/.local/share/aws-cli/aws"
sed -n '/^fail_steps=""/,/^# Track a side-project app/p' "$W/scripts/tools-update.sh" >"$T/tufail.sh"
cat >"$T/harness.sh" <<EOF
export HOME="$H"
fail=0
. "$T/tufail.sh"
echo 1.0.0 >"$H/google-cloud-sdk/VERSION"
. "$W/scripts/lib/parallel.sh"
. "$W/scripts/lib/uv-tools.sh"
curl_retry() {
  local url="" out="" prev=""
  for a in "\$@"; do case "\$a" in https://*) url="\$a" ;; esac; [ "\$prev" = -o ] && out="\$a"; prev="\$a"; done
  sleep "\${STEP_SLEEP:-0}"
  case "\$url" in
    *genai-toolbox*) echo '{"tag_name":"v1.0.0"}' ;;
    *CHANGELOG.rst)  printf '2.0.0\n=====\n' ;;
    *) return 1 ;;
  esac
}
download_parallel() { return 1; }
curl() { echo '{"version":"2.0.0"}'; }
uv() { case "\$1 \$2" in "python install") [ -n "\${GC_FAIL:-}" ] && return 1; return 0 ;; "python find") [ -n "\${GC_FAIL:-}" ] || echo /usr/bin/true ;; esac; }
. "$T/group.sh"
echo "fail=\$fail steps=\$fail_steps"
EOF
t0=$(date +%s)
out="$(STEP_SLEEP=2 bash "$T/harness.sh" 2>&1)"
dt=$(( $(date +%s) - t0 ))
says "the script's fail stays 0"    "$out" "fail=0"
for n in "Google Cloud Toolbox" "Google Cloud SDK" "AWS CLI v2"; do
  says "$n has its own header"      "$out" "==> $n"
  d="$(printf '%s\n' "$out" | sed -n "s/^  \[parallel\] $n: \([0-9]*\)s\$/\1/p")"
  if [ -n "$d" ] && [ "$d" -ge 2 ]; then ok "$n reports its own duration (${d}s)"; else bad "$n reports its own duration (got '${d}')"; fi
done
says "each block ran its real check" "$out" "toolbox 1.0.0 already current"
says "... aws"                       "$out" "aws-cli 2.0.0 already current"
says "... gcloud"                    "$out" "gcloud ready"
serial="$(printf '%s\n' "$out" | sed -n 's/.*together, \([0-9]*\)s in series$/\1/p')"
if [ -n "$serial" ] && [ "$serial" -ge 6 ]; then ok "the totals line sums the steps (${serial}s)"; else bad "the totals line sums the steps (got '${serial}')"; fi
if [ "$dt" -le 5 ]; then ok "they overlapped: ${dt} s for 3 x 2 s"; else bad "they ran in series: ${dt} s for 3 x 2 s"; fi

out="$(GC_FAIL=1 bash "$T/harness.sh" 2>&1)"
says "a failed block fails the script" "$out" "fail=1"
says "and the failed step is named" "$out" "steps=Google Cloud SDK"
says "and is named"                    "$out" "[parallel] Google Cloud SDK: FAILED (exit 1)"
says "with its own message"            "$out" "could not resolve a uv Python 3.13 for gcloud"
saysnt "the others are not failed"     "$out" "Google Cloud Toolbox: FAILED"

echo "================ 3. a TERM mid-group leaves no installer running ========"
STEP_SLEEP=30 bash "$T/harness.sh" >"$T/term.out" 2>&1 &
hp=$!
n=0; while [ "$n" -lt 50 ] && ! pgrep -f "$H/google-cloud-sdk/bin/gcloud" >/dev/null; do sleep 0.1; n=$((n + 1)); done
if pgrep -f "$H/google-cloud-sdk/bin/gcloud" >/dev/null; then ok "the gcloud step is running"; else bad "the gcloud step never started"; fi
kill -TERM "$hp"; wait "$hp"; rc=$?
is "the script ends on the TERM"     "$rc" "143"
sleep 0.5
if pgrep -f "$H/google-cloud-sdk/bin/gcloud" >/dev/null; then bad "a step outlived the TERM"; pkill -f "$H/google-cloud-sdk/bin/gcloud"; else ok "no step outlived it"; fi

echo "================ 4. a Ctrl-C mid-group leaves no installer running ======"
descendants() { local c; for c in $(pgrep -P "$1"); do echo "$c"; descendants "$c"; done; }
for SH in /bin/bash bash; do
  mkdir -p "$T/tmp-$$"; rm -rf "$T/tmp-$$"/*
  # Started as a terminal starts it: SIGINT at its default disposition (an `&`
  # from this non-interactive shell would leave it ignored, and the trap
  # under test would never run) and in a process group of its own, which is
  # where the terminal sends a ^C.
  STEP_SLEEP=30 TMPDIR="$T/tmp-$$" /usr/bin/perl -e '$SIG{INT} = "DEFAULT"; setpgrp; exec { $ARGV[0] } @ARGV or exit 127' \
    "$SH" "$T/harness.sh" >"$T/int.out" 2>&1 &
  hp=$!
  n=0; while [ "$n" -lt 50 ] && ! pgrep -f "$H/google-cloud-sdk/bin/gcloud" >/dev/null; do sleep 0.1; n=$((n + 1)); done
  kids="$(descendants "$hp" | tr '\n' ' ')"
  if [ "$(printf '%s\n' $kids | grep -c .)" -ge 8 ]; then ok "$SH: the four steps are running"; else bad "$SH: the four steps are running (pids: $kids)"; fi
  kill -INT -- "-$hp"; wait "$hp"; rc=$?
  is "$SH: the script ends on the Ctrl-C with 130" "$rc" "130"
  sleep 0.3
  left=""; for k in $kids; do kill -0 "$k" 2>/dev/null && left="$left $k"; done
  is "$SH: no step or installer outlived it" "$left" ""
  [ -z "$left" ] || kill $left 2>/dev/null
  says "$SH: an unfinished step is reported as interrupted" "$(cat "$T/int.out")" "[parallel] Google Cloud SDK: interrupted after"
  is "$SH: the steps' scratch directory is gone" "$(ls "$T/tmp-$$" | wc -l | tr -d ' ')" "0"
done

echo "================ 5. a Ctrl-backslash (QUIT) mid-group leaves no installer running"
# #207: QUIT was the one terminal signal the group did not trap, and the script
# died of it at once with the four steps still running as orphans (each sits
# in a process group of its own, so the terminal's QUIT never reaches them).
for SH in /bin/bash bash; do
  mkdir -p "$T/tmp-$$"; rm -rf "$T/tmp-$$"/*
  STEP_SLEEP=30 TMPDIR="$T/tmp-$$" /usr/bin/perl -e '$SIG{QUIT} = "DEFAULT"; setpgrp; exec { $ARGV[0] } @ARGV or exit 127' \
    "$SH" "$T/harness.sh" >"$T/quit.out" 2>&1 &
  hp=$!
  n=0; while [ "$n" -lt 50 ] && ! pgrep -f "$H/google-cloud-sdk/bin/gcloud" >/dev/null; do sleep 0.1; n=$((n + 1)); done
  kids="$(descendants "$hp" | tr '\n' ' ')"
  if [ "$(printf '%s\n' $kids | grep -c .)" -ge 8 ]; then ok "$SH: the four steps are running"; else bad "$SH: the four steps are running (pids: $kids)"; fi
  kill -QUIT -- "-$hp"; wait "$hp"; rc=$?
  is "$SH: the script ends on the QUIT with 131" "$rc" "131"
  sleep 0.3
  left=""; for k in $kids; do kill -0 "$k" 2>/dev/null && left="$left $k"; done
  is "$SH: no step or installer outlived it" "$left" ""
  [ -z "$left" ] || kill $left 2>/dev/null
  says "$SH: an unfinished step is reported as interrupted" "$(cat "$T/quit.out")" "[parallel] Google Cloud SDK: interrupted after"
  is "$SH: the steps' scratch directory is gone" "$(ls "$T/tmp-$$" | wc -l | tr -d ' ')" "0"
done

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
