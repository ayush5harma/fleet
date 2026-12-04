/*
 * pam_watchid_local: the Apple Watch line of /etc/pam.d/sudo_local, only for
 * a sudo typed at this Mac by the user at its console. Built by
 * overlays/default.nix, wired in by hosts/common/sudo.nix, tested by
 * test/watch-auth/run-all.sh.
 *
 * What it asks. LocalAuthentication's "Touch ID or Apple Watch" policy, one
 * sheet (raw value 4: LAPolicyDeviceOwnerAuthenticationWithBiometricsOrWatch,
 * renamed ...OrCompanion in the macOS 15 SDK with the same value), the
 * question nixpkgs' pam_watchid (mostpinkest/pam-watchid, bb9c6ea) asked.
 * That Swift module was the delegate here until PR #215's second review: the
 * bounded wait below had to be patched into it, which forked it off
 * cache.nixos.org, so every Mac downloaded a Swift toolchain (1.52 GiB, 6.1
 * GiB unpacked) to build it again on most nixpkgs bumps. The same few calls
 * in Objective-C are a few seconds of clang.
 *
 *   - canEvaluatePolicy says no (no Watch in range, no sensor reachable, the
 *     System Settings switch off): PAM_IGNORE at once, nothing shown.
 *   - The reply's success with no error is the only PAM_SUCCESS. A reply
 *     with an error (Cancel clicked, the Watch declined) is PAM_IGNORE; a
 *     refusal without one is PAM_AUTH_ERR. Either way the line is
 *     `sufficient`, so Touch ID and the password still follow.
 *   - The wait is bounded by the PAM line's `timeout=` (1 to 600 s, anything
 *     else 30; issue #197: an ignored prompt must not hold sudo). Past it,
 *     -invalidate takes the sheet down (the reply gets LAErrorAppCancel), the
 *     cancelled reply gets up to 5 s more so the sheet is gone before
 *     pam_tid's own, and the answer is PAM_IGNORE without reading the reply:
 *     an approval that lands after the deadline is thrown away. The clock is
 *     the uptime one, so it does not run while the Mac sleeps.
 *   - sudo -A / --askpass: PAM_IGNORE, as upstream did.
 *
 * If it will not load. `sufficient` governs this module's answer, not its
 * loading: Apple's OpenPAM loads every module sudo_local names in pam_start
 * and fails the whole sudo service when one will not load, and sudo calls
 * pam_start before it checks NOPASSWD, so every sudo would fail ("unable to
 * initialize PAM"), the Claude grant and `nix-switch --gui-auth` included
 * (PR #215 review round 3, M1). So the build, test/watch-auth and activation
 * each load the built binary first (pam_watchid_local_load.c; sudo.nix
 * leaves the line out when that fails). If it happens anyway, say after a
 * macOS update, the way back cannot go through sudo, and `pending` prints it:
 *   osascript -e 'do shell script "/bin/rm -f /etc/pam.d/sudo_local" with administrator privileges'
 * The administrator dialog removes the file, OpenPAM reads the missing
 * include as empty, and Apple's password line runs again; then fix the
 * module or set sc.features.watchIdSudo = false, and switch.
 *
 * Why the guard. LocalAuthentication never looks at where the sudo came from
 * or whose it is. A sudo typed over ssh or mosh would put a prompt on the
 * owner's wrist for a command typed somewhere else, and the remote command
 * would block until someone answered it or the wait ran out. So this answers
 * PAM_IGNORE ("not my call, the next line decides") for every session that
 * is not a local graphical one, and a remote sudo goes on to pam_tid, which
 * refuses at once with no UI, and then to the password. Every doubt is a
 * PAM_IGNORE, never an error, because the password stays behind this line.
 *
 * Whose sudo. The policy ignores the user PAM is authenticating: whoever
 * answers on the console's Watch approves. With sudo's defaults that user is
 * the one who typed the command, the owner, so it changes nothing; but under
 * `targetpw` or `rootpw`, or for another account's sudo run inside the
 * owner's session (`su other`, then sudo), the owner's wrist would stand in
 * for that account's password. So the user PAM asks about must own the
 * console (/dev/console, which loginwindow hands to the user whose session
 * is on screen and gives back to root when nobody is logged in), or this
 * line stands aside.
 *
 * Remote means any of these:
 *   - SSH_CONNECTION, SSH_CLIENT or SSH_TTY set in sudo's own environment.
 *     These are the variables pam_reattach's ignore_ssh reads, so the two
 *     lines agree about what a remote session is.
 *   - the caller's security session flagged sessionIsRemote. sshd creates a
 *     new session for each login with that flag (measured 2026-10-21:
 *     attrs=0x5020 under `ssh localhost`, against 0x6030 in a local terminal
 *     and in a tmux pane). mosh-server is started by sshd, so it should
 *     inherit both the flag and the SSH variables; that is inferred, not
 *     measured.
 *   - a session without sessionHasGraphicAccess, or flags that cannot be read.
 * And a sudo with no controlling terminal is not "typed at this Mac" either:
 * Claude's Bash tool, an unattended claude-task, a launchd job. Without this
 * check such a sudo, with the Watch in range, tapped the owner's wrist and
 * then held the tool call until its timeout, where with the lid shut it had
 * failed at once on sudo's own terms (PR review, 2026-10-22). Those callers
 * get their root from the Claude grant's administrator dialog, which the
 * Watch can approve through SecurityAgent.
 *
 * A tmux or zellij server started from a local terminal keeps that terminal's
 * session, so its panes still reach the Watch (pam_reattach fixes their
 * bootstrap namespace first). The same is true of a pane that existed before
 * the server was attached from the phone (remote-shell.md: `tm` starts the
 * session from the local terminal): it has neither the SSH variables nor a remote
 * session, so a sudo typed into it from a phone client reaches the Watch -- a tap on
 * the owner's wrist, and with the lid open the "Touch ID or Apple Watch"
 * sheet on the Mac's screen -- and waits; Ctrl-C in the pane ends the wait.
 * Telling that case apart needs tmux's own client list, which a PAM module
 * running as root must not ask a user's tmux socket for.
 */
#import <Foundation/Foundation.h>
#import <LocalAuthentication/LocalAuthentication.h>
#include <crt_externs.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <math.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>
#include <Security/AuthSession.h>

/* OpenPAM's values (security/pam_constants.h), defined here rather than
 * included: nixpkgs' SDK ships no PAM headers, and the headers it does have,
 * nixpkgs' openpam (on cache.nixos.org, pam_reattach's dependency), are a
 * second PAM implementation's, for a module Apple's libpam loads. Five
 * integers checked against Apple's own header are the smaller dependency:
 * test/watch-auth compares them with the macOS SDK's. */
#define PAM_SUCCESS 0
#define PAM_AUTH_ERR 9
#define PAM_IGNORE 25
#define PAM_USER 2
#define PAM_SILENT (-0x7fffffff - 1)
typedef struct pam_handle pam_handle_t;

/* The sheet reads "sudo is trying to <this>.": upstream pam_watchid's words. */
#define REASON @"perform an action that requires authentication"
#define DEFAULT_TIMEOUT 30.0
#define CANCEL_GRACE 5.0

/* The libpam that loaded this module, whose pam_get_item is looked up rather
 * than linked: nixpkgs' SDK has no libpam to link against. In sudo the dlopen
 * returns the image already loaded. */
#define LIBPAM_DYLIB "/usr/lib/libpam.2.dylib"

#ifdef PAM_WATCHID_LOCAL_TEST_CONSOLE
#define CONSOLE_DEVICE PAM_WATCHID_LOCAL_TEST_CONSOLE   /* test builds only */
#else
#define CONSOLE_DEVICE "/dev/console"
#endif

/* Test builds only: the suite's stand-in class, so no test ever raises a real
 * prompt. The overlay's install check proves the shipped binary never names it. */
#ifdef PAM_WATCHID_LOCAL_TEST_LA
#define CONTEXT_CLASS NSClassFromString(@"TestLAContext")
#else
#define CONTEXT_CLASS [LAContext class]
#endif

#define PAM_WATCHID_LOCAL_EXPORT __attribute__((visibility("default")))

typedef int (*pam_get_item_fn)(const pam_handle_t *, int, const void **);

static int env_set(const char *name) {
  const char *v = getenv(name);
  return v != NULL && *v != '\0';
}

static int session_attrs(SessionAttributeBits *attrs) {
#ifdef PAM_WATCHID_LOCAL_TEST_ATTRS
  /* Test builds only: pin the flags at compile time; -1 means "unreadable". */
  long pinned = (long)(PAM_WATCHID_LOCAL_TEST_ATTRS);
  if (pinned < 0) return 0;
  *attrs = (SessionAttributeBits)pinned;
  return 1;
#else
  SecuritySessionId id;
  return SessionGetInfo(callerSecuritySession, &id, attrs) == errSessionSuccess;
#endif
}

/* Whether sudo has a controlling terminal: /dev/tty opens only then. */
static int controlling_terminal(void) {
#ifdef PAM_WATCHID_LOCAL_TEST_TTY
  /* Test builds only: pin the answer at compile time. */
  return PAM_WATCHID_LOCAL_TEST_TTY;
#else
  int fd = open("/dev/tty", O_RDONLY | O_NOCTTY | O_CLOEXEC);
  if (fd < 0) return 0;
  close(fd);
  return 1;
#endif
}

static int local_graphical_session(void) {
  SessionAttributeBits attrs = 0;
  if (env_set("SSH_CONNECTION") || env_set("SSH_CLIENT") || env_set("SSH_TTY")) return 0;
  if (!controlling_terminal()) return 0;
  if (!session_attrs(&attrs)) return 0;
  if (attrs & sessionIsRemote) return 0;
  return (attrs & sessionHasGraphicAccess) != 0;
}

/* Whether the user PAM is authenticating is the one at the console. Root
 * owning the console means nobody is logged in at it. The user comes from
 * pam_get_item, which only reads what sudo set: pam_get_user would prompt
 * "login:" when nothing is set and keep the answer as PAM_USER for every
 * later line. */
static int pam_user_owns_console(pam_handle_t *pamh) {
  void *libpam = dlopen(LIBPAM_DYLIB, RTLD_NOW | RTLD_LOCAL);
  pam_get_item_fn get_item = libpam ? (pam_get_item_fn)dlsym(libpam, "pam_get_item") : NULL;
  const void *item = NULL;
  const char *user;
  struct passwd pw, *found = NULL;
  char buf[4096];
  struct stat console;
  if (get_item == NULL || get_item(pamh, PAM_USER, &item) != PAM_SUCCESS || item == NULL) return 0;
  user = item;
  if (getpwnam_r(user, &pw, buf, sizeof buf, &found) != 0 || found == NULL) return 0;
  if (stat(CONSOLE_DEVICE, &console) != 0) return 0;
  return console.st_uid != 0 && console.st_uid == found->pw_uid;
}

/* sudo's own options that take an argument (sudo(8), 1.9.17; its getopt
 * string is "+Aa:BbC:c:D:Eeg:Hh::iKklNnPp:R:r:SsT:t:U:u:Vv"). -h takes one
 * only attached (-hhost); alone it is --help. */
#define SUDO_SHORT_WITH_ARG "aCcDgpRrTtUu"
static const char *const sudo_long_with_arg[] = {
  "auth-type", "close-from", "login-class", "chdir", "group", "host", "prompt",
  "chroot", "role", "type", "other-user", "command-timeout", "user", NULL,
};

static int sudo_long_takes_arg(const char *name) {
  for (int i = 0; sudo_long_with_arg[i] != NULL; i++)
    if (strcmp(name, sudo_long_with_arg[i]) == 0) return 1;
  return 0;
}

/* sudo -A takes its password from a helper program, not from this Mac's
 * user: upstream pam_watchid stood aside for it, and so does this. Only
 * sudo's own options are read, up to the command or `--`, so `sudo ls -A`
 * still asks the Watch (review round 3, L1); a bundle like -kA counts, and
 * an option's argument (-u A, -pA) is skipped. Abbreviated long options
 * (--askp) are not recognised: a miss only means the Watch is asked or
 * skipped, never that anything is granted. */
static int askpass_in(int ac, char **av) {
  for (int i = 1; i < ac && av[i] != NULL; i++) {
    const char *a = av[i];
    if (a[0] != '-' || a[1] == '\0' || strcmp(a, "--") == 0) return 0;
    if (a[1] == '-') {
      if (strcmp(a + 2, "askpass") == 0) return 1;
      if (strchr(a, '=') == NULL && sudo_long_takes_arg(a + 2)) i++;
      continue;
    }
    for (const char *c = a + 1; *c != '\0'; c++) {
      if (*c == 'A') return 1;
      if (*c == 'h') break;
      if (strchr(SUDO_SHORT_WITH_ARG, *c) != NULL) {
        if (c[1] == '\0') i++;
        break;
      }
    }
  }
  return 0;
}

static int askpass(void) {
  return askpass_in(*_NSGetArgc(), *_NSGetArgv());
}

/* timeout=<seconds> from the PAM line, 1 to 600; missing, empty, not a
 * number or out of range is the default. The last one wins. */
static double parse_timeout(int argc, const char **argv) {
  double t = DEFAULT_TIMEOUT;
  for (int i = 0; i < argc; i++) {
    if (argv[i] == NULL || strncmp(argv[i], "timeout=", 8) != 0) continue;
    const char *s = argv[i] + 8;
    char *end = NULL;
    double v = strtod(s, &end);
    t = (end != s && *end == '\0' && isfinite(v) && v >= 1 && v <= 600) ? v : DEFAULT_TIMEOUT;
  }
  return t;
}

/* The reply block's code lives in this image, and LocalAuthentication may
 * call it after pam_sm_authenticate has returned (a reply later than the
 * grace below). Marking the image never-unload keeps pam_end's dlclose from
 * unmapping that code under a late reply. Fails only if dyld cannot find the
 * image it is running from; then no evaluation is started. */
static int pin_image(void) {
  Dl_info info;
  if (dladdr((const void *)&pin_image, &info) == 0 || info.dli_fname == NULL) return 0;
  return dlopen(info.dli_fname, RTLD_NOW | RTLD_LOCAL | RTLD_NOLOAD | RTLD_NODELETE) != NULL;
}

static dispatch_time_t after(double seconds) {
  return dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC));
}

static int evaluate(int flags, double timeout) {
  const LAPolicy policy = (LAPolicy)kLAPolicyDeviceOwnerAuthenticationWithBiometricsOrWatch;
  LAContext *context = [[CONTEXT_CLASS alloc] init];
  if (![context canEvaluatePolicy:policy error:NULL] || !pin_image()) return PAM_IGNORE;

  /* __block storage moves to the heap with the copied block, so a reply
   * that arrives after this function returned writes to live memory. */
  dispatch_semaphore_t replied = dispatch_semaphore_create(0);
  __block BOOL success = NO;
  __block NSError *failure = nil;
  [context evaluatePolicy:policy localizedReason:REASON reply:^(BOOL ok, NSError *error) {
    success = ok;
    failure = error;
    dispatch_semaphore_signal(replied);
  }];

  if (dispatch_semaphore_wait(replied, after(timeout)) != 0) {
    [context invalidate];
    (void)dispatch_semaphore_wait(replied, after(CANCEL_GRACE));
    if (!(flags & PAM_SILENT)) fprintf(stderr, "No answer from the Apple Watch in %d s\n", (int)timeout);
    return PAM_IGNORE;   /* the reply, if any, is not read */
  }
  /* The semaphore orders the block's writes before these reads. */
  if (failure != nil) {
    if (!(flags & PAM_SILENT)) fprintf(stderr, "%s\n", failure.localizedDescription.UTF8String ?: "");
    return PAM_IGNORE;
  }
  return success ? PAM_SUCCESS : PAM_AUTH_ERR;
}

PAM_WATCHID_LOCAL_EXPORT int pam_sm_authenticate(pam_handle_t *pamh, int flags, int argc, const char **argv) {
  if (!local_graphical_session() || !pam_user_owns_console(pamh) || askpass()) return PAM_IGNORE;
  @autoreleasepool {
    @try {
      return evaluate(flags, parse_timeout(argc, argv));
    } @catch (id exception) {
      (void)exception;   /* an exception must not take sudo down with it */
      return PAM_IGNORE;
    }
  }
}

PAM_WATCHID_LOCAL_EXPORT int pam_sm_setcred(pam_handle_t *pamh, int flags, int argc, const char **argv) {
  (void)pamh; (void)flags; (void)argc; (void)argv;
  return PAM_IGNORE;
}

#ifdef PAM_WATCHID_LOCAL_TEST_LA
/* Test builds only: the argument parser, for the suite to call directly. */
PAM_WATCHID_LOCAL_EXPORT double pam_watchid_local_timeout(int argc, const char **argv) {
  return parse_timeout(argc, argv);
}
#endif
