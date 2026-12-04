#!/usr/bin/env bash
# pam_watchid_local (helpers/pam_watchid_local.m), the Apple Watch line of
# /etc/pam.d/sudo_local. It is compiled here with a STAND-IN for
# LocalAuthentication's LAContext (TestLAContext, defined by the harness and
# picked by PAM_WATCHID_LOCAL_TEST_LA) and called in-process by that harness,
# so nothing raises a real prompt, needs root or touches /etc. Each build pins
# the session flags at compile time (PAM_WATCHID_LOCAL_TEST_ATTRS), and stands
# a file the runner owns in for /dev/console (PAM_WATCHID_LOCAL_TEST_CONSOLE)
# -- the real module has no such switches -- and one build reads the real
# flags of whatever session runs the suite. The PAM user comes from the real
# libpam: the harness opens a handle with pam_start, which reads a policy and
# runs nothing. The bounded-wait cases take about 10 s in all.
# The pending section runs `pending` against a scratch HOME and sudo_local:
# the System Settings switch the Watch needs is named exactly when the Watch
# line is there and this Mac has no Auto Unlock pairing.
# The load check (helpers/pam_watchid_local_load.c) is built here too and
# shown to refuse modules Apple's PAM could not load; the last section runs
# the STORE build of it against the store build of the module each host's
# sudo_local names, which is the binary sudo will load (review round 3, M1).
# That section needs nix; it looks in the default Nix profile too, and
# without one it FAILS rather than skipping. The activation guard is
# test/watch-auth/generations.sh, run at the end.
#
#   bash test/watch-auth/run-all.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SRC="$W/helpers/pam_watchid_local.m"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
# within <name> <ms> <lo> <hi>: the call took between lo and hi milliseconds.
within() { if [ "$2" -ge "$3" ] && [ "$2" -le "$4" ]; then ok "$1 (${2} ms)"; else bad "$1 (${2} ms, want $3-$4)"; fi; }

CC="${CC:-cc}"
command -v "$CC" >/dev/null 2>&1 || { echo "watch-auth: no C compiler ($CC); install the Command Line Tools" >&2; exit 1; }

# OpenPAM's values, as the module sees them.
PAM_SUCCESS=0; PAM_AUTH_ERR=9; PAM_IGNORE=25
# Security/AuthSession.h's bits.
GRAPHIC=0x10; TTY=0x20; REMOTE=0x1000
# The sheet's words after "sudo is trying to", upstream pam_watchid's.
REASON="perform an action that requires authentication"

# The harness: a real PAM handle for $STUB_PAM_USER (empty: none set), then
# dlopen the module and call it the way OpenPAM does, with the PAM line's
# arguments from $STUB_PAM_ARGS (space-separated) and PAM_SILENT when
# $STUB_SILENT is set, as sudo passes it by default, and print the code. Its
# own argv after the symbol becomes the process argv the module's `sudo -A`
# check reads, after "sudo", as if sudo had been run with them. Its
# conversation function prompts nobody: it writes $STUB_CONV_MARK, so the
# suite can see whether the module tried to ask anything. The service has no
# file in /etc/pam.d, so pam_start reads the `other` policy; nothing in it
# runs.
#
# TestLAContext answers as $STUB_LA says and logs each call to $STUB_LA_LOG:
#   none            canEvaluatePolicy NO (no Watch in range, no sensor)
#   approve / deny  the reply: success, or a refusal with no error
#   cancel          the reply: LAErrorUserCancel (Cancel clicked)
#   both            the reply: success AND an error
#   ignore          no reply until invalidate, then LAErrorAppCancel
#   ignore-approve  no reply until invalidate, then success: an approval
#                   landing as the prompt is withdrawn
#   late            invalidate does nothing; success $STUB_LA_LATE s after
#                   the evaluation began, whether anyone is listening or not
#   throw           evaluatePolicy raises an exception
# With $STUB_AFTER set, the harness then ends the PAM handle, dlcloses the
# module, sleeps that long (a late reply lands here) and writes to
# $STUB_PINNED whether the module's image is still mapped.
cat > "$T/harness.m" <<'OBJC'
#import <Foundation/Foundation.h>
#include <crt_externs.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <security/pam_appl.h>

static void note(NSString *line) {
  const char *log = getenv("STUB_LA_LOG");
  if (!log) return;
  FILE *f = fopen(log, "a");
  if (f) { fprintf(f, "%s\n", line.UTF8String); fclose(f); }
}
static NSString *mode(void) { const char *m = getenv("STUB_LA"); return m ? @(m) : @"approve"; }
static NSError *la_error(NSInteger code) { return [NSError errorWithDomain:@"com.apple.LocalAuthentication" code:code userInfo:nil]; }
static dispatch_queue_t q(void) { return dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0); }

@interface TestLAContext : NSObject
@end
@implementation TestLAContext {
  void (^_pending)(BOOL, NSError *);
}
- (BOOL)canEvaluatePolicy:(NSInteger)policy error:(NSError **)error {
  (void)error;
  note([NSString stringWithFormat:@"can policy=%ld", (long)policy]);
  return ![mode() isEqualToString:@"none"];
}
- (void)evaluatePolicy:(NSInteger)policy localizedReason:(NSString *)reason reply:(void (^)(BOOL, NSError *))reply {
  note([NSString stringWithFormat:@"evaluate policy=%ld reason=%@", (long)policy, reason]);
  NSString *m = mode();
  if ([m isEqualToString:@"throw"]) [NSException raise:NSInternalInconsistencyException format:@"stand-in"];
  if ([m isEqualToString:@"approve"]) dispatch_async(q(), ^{ reply(YES, nil); });
  else if ([m isEqualToString:@"deny"]) dispatch_async(q(), ^{ reply(NO, nil); });
  else if ([m isEqualToString:@"cancel"]) dispatch_async(q(), ^{ reply(NO, la_error(-2)); });
  else if ([m isEqualToString:@"both"]) dispatch_async(q(), ^{ reply(YES, la_error(-1)); });
  else if ([m isEqualToString:@"late"]) {
    const char *s = getenv("STUB_LA_LATE");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((s ? atof(s) : 1) * NSEC_PER_SEC)), q(), ^{
      note(@"late reply"); reply(YES, nil); note(@"late reply returned");
    });
  } else _pending = [reply copy];
}
- (void)invalidate {
  note(@"invalidate");
  void (^reply)(BOOL, NSError *) = _pending;
  _pending = nil;
  if (!reply) return;
  BOOL approve = [mode() isEqualToString:@"ignore-approve"];
  dispatch_async(q(), ^{ if (approve) reply(YES, nil); else reply(NO, la_error(-9)); });
}
@end

typedef int (*auth_fn)(pam_handle_t *, int, int, const char **);
typedef double (*timeout_fn)(int, const char **);
static int no_conv(int n, const struct pam_message **m, struct pam_response **r, void *a) {
  (void)n; (void)m; (void)r; (void)a;
  const char *mark = getenv("STUB_CONV_MARK");
  if (mark) { FILE *f = fopen(mark, "w"); if (f) fclose(f); }
  return PAM_CONV_ERR;
}
int main(int argc, char **argv) {
  if (argc < 3) return 2;
  const char *args[16]; int nargs = 0;
  char *spec = strdup(getenv("STUB_PAM_ARGS") ? getenv("STUB_PAM_ARGS") : "");
  for (char *tok = strtok(spec, " "); tok && nargs < 16; tok = strtok(NULL, " ")) args[nargs++] = tok;
  void *h = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
  if (!h) { fprintf(stderr, "%s\n", dlerror()); return 2; }
  if (strcmp(argv[2], "pam_watchid_local_timeout") == 0) {
    timeout_fn t = (timeout_fn)dlsym(h, argv[2]);
    if (!t) return 2;
    printf("%g\n", t(nargs, args));
    return 0;
  }
  struct pam_conv conv = { no_conv, NULL };
  pam_handle_t *pamh = NULL;
  const char *user = getenv("STUB_PAM_USER");
  if (pam_start("watch-auth-test", user && *user ? user : NULL, &conv, &pamh) != PAM_SUCCESS) return 2;
  auth_fn f = (auth_fn)dlsym(h, argv[2]);
  if (!f) { fprintf(stderr, "no %s\n", argv[2]); return 2; }
  char *sudo_argv[32] = { "sudo" }; int sudo_argc = 1;
  for (int i = 3; i < argc && sudo_argc < 31; i++) sudo_argv[sudo_argc++] = argv[i];
  *_NSGetArgv() = sudo_argv; *_NSGetArgc() = sudo_argc;
  struct timespec a, b;
  clock_gettime(CLOCK_MONOTONIC, &a);
  int rc = f(pamh, getenv("STUB_SILENT") ? PAM_SILENT : 0, nargs, args);
  clock_gettime(CLOCK_MONOTONIC, &b);
  printf("%d\n", rc);
  fflush(stdout);
  const char *el = getenv("STUB_ELAPSED");
  if (el) { FILE *e = fopen(el, "w"); if (e) { fprintf(e, "%ld\n", (long)((b.tv_sec - a.tv_sec) * 1000 + (b.tv_nsec - a.tv_nsec) / 1000000)); fclose(e); } }
  pam_end(pamh, PAM_SUCCESS);
  const char *after = getenv("STUB_AFTER");
  if (after) {
    dlclose(h);
    usleep((useconds_t)(atof(after) * 1e6));
    const char *pin = getenv("STUB_PINNED");
    void *still = dlopen(argv[1], RTLD_NOW | RTLD_NOLOAD);
    if (pin) { FILE *p = fopen(pin, "w"); if (p) { fputs(still ? "pinned\n" : "unloaded\n", p); fclose(p); } }
  }
  return 0;
}
OBJC
"$CC" -fobjc-arc -Wall -Werror -o "$T/harness" "$T/harness.m" -framework Foundation -lpam || exit 1

# The console stand-in: a file this runner owns, as /dev/console is owned by
# whoever is logged in at the screen. /dev/null is root's, which is what
# /dev/console is with nobody logged in.
: > "$T/console"
ME=$(id -un)
FLAGS=(-fobjc-arc -Wall -Wextra -Werror -O2 -bundle -fvisibility=hidden)
FRAMEWORKS=(-framework Foundation -framework LocalAuthentication -framework Security)
# build <name> [<pinned attrs> [<pinned tty 1|0> [<console>]]]: the module as
# the overlay builds it, but with the stand-in LAContext and (for the test)
# the session flags, whether sudo has a controlling terminal and the console's
# owner. Pinned builds default to a terminal and a console this runner owns;
# with no attrs the build reads all three for real.
build() {
  local out="$T/mod-$1.so" attrs="${2:-}" tty="${3:-1}" console="${4:-$T/console}"
  local def=(-DPAM_WATCHID_LOCAL_TEST_LA)
  [ -n "$attrs" ] && def+=("-DPAM_WATCHID_LOCAL_TEST_ATTRS=$attrs" "-DPAM_WATCHID_LOCAL_TEST_TTY=$tty"
                           "-DPAM_WATCHID_LOCAL_TEST_CONSOLE=\"$console\"")
  "$CC" "${FLAGS[@]}" "${def[@]}" -o "$out" "$SRC" "${FRAMEWORKS[@]}"
}
# call <module> [env assignments...] [-- harness argv...]: sets RC (the code
# it returns), RAN (whether LocalAuthentication was asked at all), LOG (the
# stand-in's calls, one per line, joined by "; "), MS (how long the call
# took) and ERR (what the module printed). The PAM user is this runner and the line's arguments are
# "timeout=1" unless the assignments say otherwise.
call() {
  local so="$T/mod-$1.so"; shift
  local envs=() extra=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  [ "${1:-}" = -- ] && { shift; extra=("$@"); }
  rm -f "$T/la.log" "$T/elapsed"
  RC=$(env -u SSH_CONNECTION -u SSH_CLIENT -u SSH_TTY STUB_LA_LOG="$T/la.log" STUB_ELAPSED="$T/elapsed" \
         STUB_PAM_USER="$ME" STUB_PAM_ARGS="timeout=1" ${envs[@]+"${envs[@]}"} \
         "$T/harness" "$so" pam_sm_authenticate ${extra[@]+"${extra[@]}"} 2>"$T/stderr")
  if grep -q '^can ' "$T/la.log" 2>/dev/null; then RAN=yes; else RAN=no; fi
  LOG=$(paste -sd ';' "$T/la.log" 2>/dev/null | sed 's/;/; /g')
  MS=$(cat "$T/elapsed" 2>/dev/null || echo -1)
  ERR=$(cat "$T/stderr")
}
# timeout_of <PAM args>: what the module's parser makes of them.
timeout_of() { STUB_PAM_ARGS="$1" "$T/harness" "$T/mod-local.so" pam_watchid_local_timeout; }

echo "================ the module builds the way the overlay builds it ================"
if "$CC" "${FLAGS[@]}" -o "$T/mod-shipped.so" "$SRC" "${FRAMEWORKS[@]}"; then
  ok "the shipped build (no test switches) compiles with -Wall -Wextra -Werror against this SDK"
else bad "the shipped build does not compile"; fi
exports=$(nm -gU "$T/mod-shipped.so" | awk '{print $NF}' | sort | tr '\n' ' ')
is "it exports the two PAM entry points and nothing else" "$exports" "_pam_sm_authenticate _pam_sm_setcred "
libs=$(otool -L "$T/mod-shipped.so" | tail -n +2)
case "$libs" in
  *LocalAuthentication.framework*) ok "it links Apple's LocalAuthentication itself" ;;
  *) bad "LocalAuthentication is not linked: $libs" ;;
esac
case "$libs" in
  *swift*|*/nix/store/*) bad "it links Swift or a store path: $libs" ;;
  *) ok "and nothing else to load: no Swift, no delegate, no store path" ;;
esac
if grep -q TestLAContext "$T/mod-shipped.so"; then bad "the shipped build names the test stand-in"
else ok "the shipped build never names the test stand-in"; fi
if build local "$GRAPHIC|$TTY"; then ok "the test build compiles too"; else bad "the test build does not compile"; fi
build remote    "$GRAPHIC|$TTY|$REMOTE"
build nogui     "$TTY"
build noinfo    "-1"
build notty     "$GRAPHIC|$TTY" 0
build noconsole "$GRAPHIC|$TTY" 1 /dev/null
# The module spells its constants out instead of including the PAM headers
# (nixpkgs' SDK has none); the macOS SDK's own header is the check.
cat > "$T/consts.c" <<'C'
#include <security/pam_modules.h>
_Static_assert(PAM_SUCCESS == 0, "PAM_SUCCESS");
_Static_assert(PAM_AUTH_ERR == 9, "PAM_AUTH_ERR");
_Static_assert(PAM_IGNORE == 25, "PAM_IGNORE");
_Static_assert(PAM_USER == 2, "PAM_USER");
_Static_assert(PAM_SILENT == (-0x7fffffff - 1), "PAM_SILENT");
int main(void) { return 0; }
C
if "$CC" -o "$T/consts" "$T/consts.c" 2>"$T/consts.err"; then ok "the module's PAM codes and PAM_SILENT match the macOS SDK's header"
else bad "the module's PAM codes differ from the SDK's: $(cat "$T/consts.err")"; fi

echo
echo "================ the load check refuses what Apple's PAM could not load ================"
# A sudo_local line whose module will not load fails pam_start for all of
# sudo, NOPASSWD included, so the overlay's install check and activation run
# this check. Here it is shown to tell a loadable module from three that are
# not; the nm and otool checks above pass the first broken one.
LOAD="$T/load"
if "$CC" -Wall -Wextra -Werror -O2 -o "$LOAD" "$W/helpers/pam_watchid_local_load.c"; then
  ok "the load check compiles with -Wall -Wextra -Werror"
else bad "the load check does not compile"; fi
loads() { "$LOAD" "$@" >/dev/null 2>&1; echo $?; }
is "it passes the shipped build" "$(loads "$T/mod-shipped.so")" "0"
# The source with pam_sm_setcred calling a function nothing defines, linked
# so that the link succeeds: dyld refuses it at RTLD_NOW, as sudo would.
sed 's/^  (void)pamh; (void)flags; (void)argc; (void)argv;$/&\
  extern void pam_watchid_local_no_such_symbol(void); pam_watchid_local_no_such_symbol();/' "$SRC" > "$T/unresolved.m"
"$CC" "${FLAGS[@]}" -o "$T/mod-unresolved.so" "$T/unresolved.m" "${FRAMEWORKS[@]}" -Wl,-undefined,dynamic_lookup
is "the unresolved-symbol build still exports just the two entry points" \
   "$(nm -gU "$T/mod-unresolved.so" | awk '{print $NF}' | sort | tr '\n' ' ')" "_pam_sm_authenticate _pam_sm_setcred "
is "but the load check refuses it" "$(loads "$T/mod-unresolved.so")" "1"
sed 's/pam_sm_setcred(/pam_sm_setcred_renamed(/' "$SRC" > "$T/nosetcred.m"
"$CC" "${FLAGS[@]}" -o "$T/mod-nosetcred.so" "$T/nosetcred.m" "${FRAMEWORKS[@]}"
is "a module without pam_sm_setcred is refused" "$(loads "$T/mod-nosetcred.so")" "1"
printf 'not a Mach-O file\n' > "$T/mod-text.so"
is "a file that is not a module is refused" "$(loads "$T/mod-text.so")" "1"
is "and a missing one" "$(loads "$T/no-such-module.so")" "1"
# pam_reattach reads its options through the PAM handle, so the guard and
# pending load and resolve it without calling it (review round 4, L3). The
# stand-ins: one that needs the handle, as pam_reattach does (it answers 99
# to a null one, where pam_reattach would read through it and crash), and
# one with a symbol this macOS lacks, as a dropped libxpc call would leave it.
cat > "$T/handle.c" <<'C'
int pam_sm_authenticate(void *h, int f, int c, const char **v) { (void)f; (void)c; (void)v; return h ? 25 : 99; }
int pam_sm_setcred(void *h, int f, int c, const char **v) { (void)f; (void)c; (void)v; return h ? 25 : 99; }
C
sed 's/return h ? 25 : 99; }$/extern void pam_reattach_no_such_symbol(void); pam_reattach_no_such_symbol(); return 25; }/' \
  "$T/handle.c" > "$T/rbroken.c"
"$CC" -O2 -bundle -o "$T/mod-handle.so" "$T/handle.c"
"$CC" -O2 -bundle -o "$T/mod-rbroken.so" "$T/rbroken.c" -Wl,-undefined,dynamic_lookup
is "--resolve-only passes a module that reads the PAM handle first" "$(loads --resolve-only "$T/mod-handle.so")" "0"
is "which the full check, calling it with a null handle, refuses" "$(loads "$T/mod-handle.so")" "1"
is "--resolve-only refuses a module with a symbol this macOS lacks" "$(loads --resolve-only "$T/mod-rbroken.so")" "1"
is "and a missing one" "$(loads --resolve-only "$T/no-such-module.so")" "1"
is "a stray argument is a usage error" "$(loads --resolve-only "$T/mod-handle.so" extra)" "2"

echo
echo "================ a local graphical session reaches the Watch ================"
call local
is "an approval is PAM_SUCCESS"                "$RC"  "$PAM_SUCCESS"
is "asked as upstream pam_watchid asked: policy 4 (Touch ID or Watch), its reason" \
   "$LOG" "can policy=4; evaluate policy=4 reason=$REASON"
call local STUB_LA=deny
is "a refusal with no error is PAM_AUTH_ERR (sufficient: the next line still runs)" "$RC" "$PAM_AUTH_ERR"
call local STUB_LA=cancel
is "Cancel clicked (an error reply): PAM_IGNORE" "$RC" "$PAM_IGNORE"
call local STUB_LA=both
is "success WITH an error is not an approval: PAM_IGNORE" "$RC" "$PAM_IGNORE"
call local STUB_LA=none
is "no Watch in range and no sensor (canEvaluatePolicy NO): PAM_IGNORE" "$RC" "$PAM_IGNORE"
is "and nothing is evaluated, so nothing is shown" "$LOG" "can policy=4"
call local STUB_LA=throw
is "an exception from LocalAuthentication: PAM_IGNORE, sudo does not crash" "$RC" "$PAM_IGNORE"
call local SSH_TTY=
is "an EMPTY SSH_TTY is not a remote session" "$RAN" "yes"
call local -- -A
is "sudo -A (a helper gives the password): PAM_IGNORE" "$RC"  "$PAM_IGNORE"
is "and LocalAuthentication is never asked"            "$RAN" "no"
call local -- --askpass
is "sudo --askpass: PAM_IGNORE" "$RC" "$PAM_IGNORE"
# Only sudo's own options count, up to the command or `--` (review round 3,
# L1): the command's own -A is not sudo's, and a bundled -kA is.
for c in "-kA true:no" "-k -A true:no" "-u root -A true:no" "-uroot -A true:no" "--user root -A true:no" \
         "--user=root -A true:no" "ls -A:yes" "-k ls -A /var/root:yes" "-- -A:yes" "-u -A true:yes" \
         "-p -A true:yes" "-pA true:yes" "-hA:yes"; do
  read -r -a args <<< "${c%:*}"
  call local -- "${args[@]}"
  if [ "${c##*:}" = yes ]; then
    is "sudo ${c%:*}: not sudo's -A, so the Watch is asked" "$RAN:$RC" "yes:$PAM_SUCCESS"
  else
    is "sudo ${c%:*}: sudo's own -A, so the line stands aside" "$RAN:$RC" "no:$PAM_IGNORE"
  fi
done

echo
echo "================ an unanswered prompt is bounded by timeout= ================"
# Issue #197: ignoring the Watch falls through, never hangs.
call local STUB_LA=ignore
is "nobody answers: PAM_IGNORE"                      "$RC"  "$PAM_IGNORE"
is "the prompt is withdrawn (invalidate)"            "$LOG" "can policy=4; evaluate policy=4 reason=$REASON; invalidate"
within "after timeout=1, not before"                 "$MS" 1000 2500
is "a caller without PAM_SILENT is told why"         "$ERR" "No answer from the Apple Watch in 1 s"
call local STUB_LA=ignore STUB_SILENT=1
is "sudo, which passes PAM_SILENT by default, prints nothing: the sheet closing is the sign" "$ERR" ""
call local STUB_LA=ignore-approve
is "an approval landing as the prompt is withdrawn is thrown away: PAM_IGNORE" "$RC" "$PAM_IGNORE"
call local STUB_LA=ignore STUB_PAM_ARGS="timeout=2"
within "timeout=2 waits 2 s" "$MS" 2000 3500
# A reply that never comes, even after invalidate: the 5 s grace, then on.
# It does come, 2 s later, after the module has returned and been dlclosed.
rm -f "$T/pinned"
call local STUB_LA=late STUB_LA_LATE=8 STUB_AFTER=3 STUB_PINNED="$T/pinned"
is "a reply that never comes: PAM_IGNORE" "$RC" "$PAM_IGNORE"
within "after the timeout plus the 5 s grace" "$MS" 6000 7500
is "the late reply runs after the module returned and sudo survives it" \
   "$(grep -c '^late reply returned$' "$T/la.log" 2>/dev/null)" "1"
is "because the module's image stays mapped after dlclose" "$(cat "$T/pinned" 2>/dev/null)" "pinned"

echo
echo "================ the timeout= argument ================"
for c in "timeout=30:30" "timeout=1:1" "timeout=600:600" "timeout=2.5:2.5" ":30" "timeout=:30" \
         "timeout=0:30" "timeout=0.5:30" "timeout=601:30" "timeout=-5:30" "timeout=nan:30" \
         "timeout=inf:30" "timeout=30s:30" "reason=x:30" "timeout=5 timeout=7:7" "timeout=7 timeout=x:30"; do
  is "'${c%:*}' is ${c##*:} s" "$(timeout_of "${c%:*}")" "${c##*:}"
done

echo
echo "================ anything remote falls straight through ================"
for v in SSH_CONNECTION SSH_CLIENT SSH_TTY; do
  call local "$v=192.0.2.1 50000 192.0.2.2 22"
  is "$v set: PAM_IGNORE"                         "$RC"  "$PAM_IGNORE"
  is "$v set: LocalAuthentication is never asked" "$RAN" "no"
done
call remote
is "a session sshd flagged remote: PAM_IGNORE" "$RC"  "$PAM_IGNORE"
is "and LocalAuthentication is never asked"    "$RAN" "no"
call nogui
is "a session with no graphic access: PAM_IGNORE" "$RC"  "$PAM_IGNORE"
is "and LocalAuthentication is never asked"       "$RAN" "no"
call noinfo
is "flags that cannot be read count as remote" "$RC"  "$PAM_IGNORE"
is "and LocalAuthentication is never asked"    "$RAN" "no"
call notty
is "no controlling terminal (Claude's Bash tool, a launchd job): PAM_IGNORE" "$RC" "$PAM_IGNORE"
is "and LocalAuthentication is never asked, so no tap on the wrist"         "$RAN" "no"

echo
echo "================ only the console's own user reaches the Watch ================"
# The policy approves whoever answers on the console's Watch, whatever user
# PAM is asking about, so the module checks that user owns the console.
call local STUB_PAM_USER=root
is "PAM asking for root (targetpw, rootpw): PAM_IGNORE" "$RC"  "$PAM_IGNORE"
is "and LocalAuthentication is never asked"             "$RAN" "no"
call local STUB_PAM_USER=nobody
is "PAM asking for another account (su, then sudo): PAM_IGNORE" "$RC"  "$PAM_IGNORE"
is "and LocalAuthentication is never asked"                     "$RAN" "no"
call local STUB_PAM_USER=no-such-user-197
is "a PAM user with no passwd entry: PAM_IGNORE" "$RC" "$PAM_IGNORE"
rm -f "$T/conv"
call local STUB_PAM_USER= STUB_CONV_MARK="$T/conv"
is "no PAM user at all: PAM_IGNORE"         "$RC"  "$PAM_IGNORE"
is "and LocalAuthentication is never asked" "$RAN" "no"
# pam_get_user would prompt "login:" here and keep the answer as PAM_USER for
# every later line; the guard only reads the item sudo set.
is "and the guard never prompts for a user" "$([ -e "$T/conv" ] && echo yes || echo no)" "no"
call noconsole STUB_PAM_USER=root
is "nobody at the console (root owns it), even for root: PAM_IGNORE" "$RC"  "$PAM_IGNORE"
is "and LocalAuthentication is never asked"                          "$RAN" "no"
is "setcred has nothing to establish" \
   "$(env STUB_PAM_USER="$ME" "$T/harness" "$T/mod-local.so" pam_sm_setcred)" "$PAM_IGNORE"

echo
echo "================ the real flags of this session ================"
# No pinned flags: SessionGetInfo, /dev/tty and /dev/console answer (the
# stand-in still answers for LocalAuthentication). The expectation comes from
# the same questions asked by a separate probe, so the suite is right in a GUI
# terminal, over ssh, in Claude's Bash tool and in CI alike, and says which
# one it ran in. This proves the real build reads them, not that the answers
# are right; the pinned builds above are the logic.
build real
cat > "$T/probe.c" <<'C'
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>
#include <sys/stat.h>
#include <Security/AuthSession.h>
int main(void) {
  SecuritySessionId s; SessionAttributeBits a = 0; struct stat c;
  int fd = open("/dev/tty", O_RDONLY | O_NOCTTY);
  if (fd < 0) { puts("without a controlling terminal"); return 0; }
  close(fd);
  if (stat("/dev/console", &c) != 0 || c.st_uid == 0 || c.st_uid != getuid()) { puts("not the console user's"); return 0; }
  if (SessionGetInfo(callerSecuritySession, &s, &a) != errSessionSuccess) { puts("unreadable"); return 0; }
  puts((a & sessionIsRemote) ? "remote" : (a & sessionHasGraphicAccess) ? "local" : "nogui");
  return 0;
}
C
"$CC" -Wall -Werror -o "$T/probe" "$T/probe.c" -framework Security
kind=$("$T/probe")
call real   # with the SSH_* variables cleared, so only the flags decide
if [ "$kind" = local ]; then
  is "this session is local and graphical: LocalAuthentication is asked" "$RAN" "yes"
else
  is "this session is $kind: PAM_IGNORE" "$RC" "$PAM_IGNORE"
fi

echo
echo "================ pending names the one switch no flake can flip ================"
# The whole of scripts/pending-setup.sh, in a scratch HOME (no Auto Unlock
# pairing record unless the case writes one) against a scratch sudo_local.
# Only the Apple Watch item is examined; pending must exit 0 every time.
PSH="$W/scripts/pending-setup.sh"
mkdir -p "$T/home"
# store <dir> <module>: a stand-in store path laid out as the overlay's, the
# module beside the load check.
store() { mkdir -p "$1/lib/pam" "$1/libexec"; cp "$2" "$1/lib/pam/pam_watchid_local.so"; cp "$LOAD" "$1/libexec/pam_watchid_local_load"; }
store "$T/store-ok" "$T/mod-shipped.so"
store "$T/store-broken" "$T/mod-unresolved.so"
mkdir -p "$T/store-rok/lib/pam" "$T/store-rbroken/lib/pam"
cp "$T/mod-handle.so" "$T/store-rok/lib/pam/pam_reattach.so"
cp "$T/mod-rbroken.so" "$T/store-rbroken/lib/pam/pam_reattach.so"
printf 'auth       optional       %s/lib/pam/pam_reattach.so ignore_ssh\nauth       sufficient     %s/lib/pam/pam_watchid_local.so timeout=30\nauth       sufficient     pam_tid.so\n' \
  "$T/store-rok" "$T/store-ok" > "$T/full.pam"
printf 'auth       optional       %s/lib/pam/pam_reattach.so ignore_ssh\nauth       sufficient     %s/lib/pam/pam_watchid_local.so timeout=30\nauth       sufficient     pam_tid.so\n' \
  "$T/store-rbroken" "$T/store-ok" > "$T/rbroken.pam"
printf 'auth       sufficient     %s/lib/pam/pam_watchid_local.so timeout=30\n' "$T/store-ok" > "$T/watch.pam"
printf 'auth       sufficient     %s/lib/pam/pam_watchid_local.so timeout=30\n' "$T/store-broken" > "$T/broken.pam"
printf 'auth       sufficient     /nix/store/x-pam-watchid-local-2.0.0/lib/pam/pam_watchid_local.so\n' > "$T/missing.pam"
printf 'auth       sufficient     pam_tid.so\n' > "$T/nowatch.pam"
# A stand-in for /run/current-system: the generation's activate, which names
# the load check its guard ran, and the sudo_local it renders.
mkdir -p "$T/sys/etc/pam.d"
printf 'if ! %s/libexec/pam_watchid_local_load %s/lib/pam/pam_watchid_local.so; then sudoLocalWatchLoads=0; fi\n' \
  "$T/store-ok" "$T/store-ok" > "$T/sys/activate"
pending() {   # pending <sudo_local> [<rendered>]: sets PRC, PITEM (the Watch item, if any), PLEFT (the password-only item) and PLOCK (the locked-out one)
  local out
  rm -f "$T/sys/etc/pam.d/sudo_local"
  [ -n "${2:-}" ] && cp "$2" "$T/sys/etc/pam.d/sudo_local"
  out=$(env HOME="$T/home" PENDING_SUDO_LOCAL="$1" PENDING_SYSTEM="$T/sys" bash "$PSH" 2>&1); PRC=$?
  PITEM=$(printf '%s\n' "$out" | grep -A1 'Use Apple Watch to unlock your applications and your Mac' || true)
  PLEFT=$(printf '%s\n' "$out" | grep -A1 'sudo asks only for the password' || true)
  PLOCK=$(printf '%s\n' "$out" | grep -A1 'sudo is locked out' || true)
}
pending "$T/watch.pam"
is "a Watch sudo_local and no pairing: pending exits 0" "$PRC" "0"
case "$PITEM" in
  *'turn on "Use Apple Watch to unlock your applications and your Mac" once'*) ok "and names the switch in macOS 27's own words" ;;
  *) bad "the Watch item is missing or reworded: '$PITEM'" ;;
esac
case "$PITEM" in
  *x-apple.systempreferences:com.apple.preferences.password*) ok "and gives the command that opens the pane" ;;
  *) bad "no command to open Touch ID & Password: '$PITEM'" ;;
esac
is "and no password-only item while the file is there" "$PLEFT" ""
is "nor a locked-out one while its module loads" "$PLOCK" ""
# A module that stops loading after the switch (a macOS update): every sudo
# fails, so pending gives the way back that does not need sudo.
for c in broken:"its module does not load" missing:"its module is not there"; do
  pending "$T/${c%%:*}.pam"
  case "$PLOCK" in
    *"osascript -e 'do shell script \"/bin/rm -f /etc/pam.d/sudo_local\" with administrator privileges'"*)
      ok "${c#*:}: pending says sudo is locked out and gives the administrator-dialog repair" ;;
    *) bad "${c#*:}: no locked-out item with the repair: '$PLOCK'" ;;
  esac
  is "${c#*:}: and exits 0" "$PRC" "0"
done
pending "$T/full.pam"
is "every line's module loads (pam_reattach resolved, not called): no locked-out item" "$PLOCK" ""
pending "$T/rbroken.pam"
case "$PLOCK" in
  *"sudo is locked out: $T/store-rbroken/lib/pam/pam_reattach.so, which /etc/pam.d/sudo_local names, does not load"*'osascript'*)
    ok "a pam_reattach that stopped loading: pending names it and gives the same repair" ;;
  *) bad "no locked-out item naming a broken pam_reattach: '$PLOCK'" ;;
esac
pending "$T/nowatch.pam"
is "a host with the Watch line off: no Watch item" "$PITEM" ""
is "nor a password-only item: the line is off by choice" "$PLEFT" ""
# What activation leaves when the module will not load: no sudo_local at all
# (hosts/common/sudo.nix, review round 4, H1), while the generation renders one.
pending "$T/absent.pam" "$T/broken.pam"
case "$PLEFT" in
  *"the Apple Watch module does not load on this Mac, so activation removed /etc/pam.d/sudo_local"*'watchIdSudo = false'*)
    ok "sudo_local removed by activation: pending says sudo is on the password alone, and the two ways back" ;;
  *) bad "no password-only item for a removed sudo_local whose module does not load: '$PLEFT'" ;;
esac
is "and no locked-out item: a missing sudo_local is stock macOS" "$PLOCK" ""
is "and exits 0" "$PRC" "0"
pending "$T/absent.pam" "$T/watch.pam"
case "$PLEFT" in
  *'/etc/pam.d/sudo_local is missing'*'its modules load now'*'nix-switch --no-update'*) ok "removed while its module loads (by hand, or before a fix): pending says a switch links it again" ;;
  *) bad "no password-only item for a missing sudo_local whose module loads: '$PLEFT'" ;;
esac
pending "$T/absent.pam" "$T/rbroken.pam"
case "$PLEFT" in
  *"$T/store-rbroken/lib/pam/pam_reattach.so does not load on this Mac, so activation removed"*'--resolve-only'*)
    ok "removed for a pam_reattach that does not load: pending names it and the command that says why" ;;
  *) bad "no password-only item naming a broken pam_reattach: '$PLEFT'" ;;
esac
pending "$T/absent.pam"
is "no sudo_local and none rendered (a generation that manages none): no item" "$PLEFT" ""
mkdir -p "$T/home/Library/Sharing/AutoUnlock"
cat > "$T/home/Library/Sharing/AutoUnlock/pairing-records.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>Pairing ID</key><string>00000000-0000-0000-0000-000000000000</string></dict></plist>
PLIST
pending "$T/watch.pam"
is "a Mac with an Auto Unlock pairing: silent" "$PITEM" ""
is "and still exits 0" "$PRC" "0"

echo
echo "================ each host's sudo_local: the Watch, then Touch ID, then the password ================"
# The file each host's configuration renders, which is what the switch will
# install (issue #197's first acceptance criterion). The password is not a
# line here: Apple's /etc/pam.d/sudo includes sudo_local first and then runs
# pam_smartcard and pam_opendirectory, so every line in this file must be
# optional or sufficient, or it could refuse a correct password. A Mac whose
# shell has no nix on PATH still has the default profile's; with neither,
# this FAILS: it holds the only load test of the binary sudo will load.
command -v nix >/dev/null 2>&1 || PATH="$PATH:/nix/var/nix/profiles/default/bin"
if ! command -v nix >/dev/null 2>&1; then
  bad "no nix on PATH or in /nix/var/nix/profiles/default/bin: the per-host sudo_local checks and the store build's load test did not run"
elif ! . "$W/test/lib/hosts.sh"; then
  bad "the host registry could not be read: the per-host sudo_local checks and the store build's load test did not run"
else
  modpaths=""
  for host in $REG_HOSTS; do
    pam=$(cd "$W" && nix eval --raw ".#darwinConfigurations.\"$host\".config.environment.etc.\"pam.d/sudo_local\".text" 2>/dev/null)
    if [ -z "$pam" ]; then bad "$host: nix eval produced no sudo_local"; continue; fi
    order=$(printf '%s\n' "$pam" | awk '$1 == "auth" { n = split($3, p, "/"); printf "%s:%s%s ", $2, p[n], ($4 != "" ? "+" $4 : "") }')
    is "$host: reattach (ssh ignored), Watch (30 s bound), Touch ID, in that order" "$order" \
       "optional:pam_reattach.so+ignore_ssh sufficient:pam_watchid_local.so+timeout=30 sufficient:pam_tid.so "
    is "$host: no line that can refuse a correct password" \
       "$(printf '%s\n' "$pam" | grep -cE '^[a-z]+[[:space:]]+(required|requisite)' || true)" "0"
    case "$pam" in
      *' /nix/store/'*'-pam-watchid-local-'*'/lib/pam/pam_watchid_local.so'*) ok "$host: the Watch line names the guarded module by store path" ;;
      *) bad "$host: the Watch line is not the store path of pam_watchid_local.so" ;;
    esac
    modpaths="$modpaths $(printf '%s\n' "$pam" | awk '$3 ~ /pam_watchid_local[.]so$/ { print $3 }')"
    rpaths="${rpaths:-} $(printf '%s\n' "$pam" | awk '$3 ~ /pam_reattach[.]so$/ { print $3 }')"
  done
  # The Watch line is a few seconds of stdenv's clang, not a Swift toolchain
  # on every Mac on every nixpkgs bump (PR #215 review round 2, N1), and the
  # module needs nothing from the store when sudo loads it. pam_reattach's
  # ignore_ssh loop stays inside its array (review L1).
  drv=$(cd "$W" && nix eval --raw ".#darwinConfigurations.\"$REG_PERSONAL\".pkgs.pam-watchid-local.drvPath" 2>/dev/null)
  if [ -n "$drv" ]; then
    is "the Watch module's build closure holds no Swift" "$(nix-store -qR "$drv" | grep -ci swift)" "0"
    out=$(nix build --no-link --print-out-paths "$drv^out" 2>/dev/null)
    if [ -n "$out" ]; then
      is "and its runtime closure is the module alone" "$(nix-store -qR "$out" | wc -l | tr -d ' ')" "1"
      so="$out/lib/pam/pam_watchid_local.so"
      is "both hosts' Watch line names this build" "$modpaths" " $so $so"
      # The store binary is nixpkgs' clang and SDK, not this runner's: the
      # one sudo loads. Only ever called with SSH_CONNECTION set, which the
      # guard answers first, so the real LocalAuthentication is never asked.
      "$out/libexec/pam_watchid_local_load" "$so" 2>"$T/storeload.err"
      is "the store build loads and answers, by the store's own load check" "$?" "0"
      is "and by this suite's" "$(loads "$so")" "0"
      for rso in $rpaths; do
        if "$out/libexec/pam_watchid_local_load" --resolve-only "$rso" 2>"$T/storeload.err"; then
          ok "the pam_reattach a host names loads and resolves, by the store load check"
        else bad "the pam_reattach a host names does not load: $(cat "$T/storeload.err")"; fi
      done
      for fn in pam_sm_authenticate pam_sm_setcred; do
        is "under a real libpam handle, its $fn answers a remote session PAM_IGNORE" \
           "$(env SSH_CONNECTION="192.0.2.1 1 192.0.2.2 22" STUB_PAM_USER="$ME" "$T/harness" "$so" "$fn" 2>/dev/null)" "$PAM_IGNORE"
      done
    else bad "the flake's pam-watchid-local does not build"; fi
  else bad "the flake has no pam-watchid-local"; fi
  post=$(cd "$W" && nix eval --raw ".#darwinConfigurations.\"$REG_PERSONAL\".pkgs.pam-reattach.postPatch" 2>/dev/null)
  case "$post" in
    *'sizeof(ssh_env_vars) / sizeof(ssh_env_vars[0])'*) ok "the flake's pam_reattach bounds its ignore_ssh loop by the array's length" ;;
    *) bad "pam_reattach still reads past ssh_env_vars" ;;
  esac
  # The per-host reversal, and the trap the assertion closes. Evaluated on
  # the personal Mac alone: the toggle and the assertion live in hosts/common.
  off=$(cd "$W" && nix eval --raw ".#darwinConfigurations.\"$REG_PERSONAL\"" --apply \
    'c: (c.extendModules { modules = [ { sc.features.watchIdSudo = false; } ]; }).config.environment.etc."pam.d/sudo_local".text' 2>/dev/null)
  order=$(printf '%s\n' "$off" | awk '$1 == "auth" { n = split($3, p, "/"); printf "%s:%s ", $2, p[n] }')
  is "watchIdSudo = false: the Watch line goes, Touch ID and the password stay" "$order" \
     "optional:pam_reattach.so sufficient:pam_tid.so "
  flag=$(cd "$W" && nix eval --raw ".#darwinConfigurations.\"$REG_PERSONAL\"" --apply \
    'c: (c.extendModules { modules = [ { security.pam.services.sudo_local.touchIdAuth = true; } ]; }).config.system.build.toplevel.drvPath' 2>&1)
  case "$flag" in
    *'Failed assertions'*'Use sc.features.watchIdSudo'*) ok "a nix-darwin sudo_local flag set again is an evaluation error, not a silent no-op" ;;
    *) bad "setting security.pam.services.sudo_local.touchIdAuth did not fail the assertion" ;;
  esac
fi

echo
echo "================ the activation guard, across generations ================"
# Its own script (it needs nix and builds its own fixtures); run here so that
# this suite is the whole of the Watch line's evidence.
if bash "$W/test/watch-auth/generations.sh"; then ok "test/watch-auth/generations.sh"
else bad "test/watch-auth/generations.sh (its output above names the case)"; fi

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
