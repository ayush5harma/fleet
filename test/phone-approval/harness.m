/*
 * The test binary of helpers/pam_fleet_approve.m: the module's own source,
 * compiled in, so its static functions can be called with a scratch state
 * root owned by the runner. The shipped module has no way to move the root;
 * only this binary does. The audit log goes to stderr instead of syslog.
 * test/phone-approval/module.sh builds and drives it.
 */
/* Before the module: its PAM_* macros must follow the SDK's enum. */
#include <security/pam_appl.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <syslog.h>

static void harness_syslog(int priority, const char *format, ...) {
  va_list ap;
  va_start(ap, format);
  fprintf(stderr, "LOG %s ", priority == LOG_NOTICE ? "notice" : "other");
  vfprintf(stderr, format, ap);
  fprintf(stderr, "\n");
  va_end(ap);
}
#define syslog harness_syslog
#define openlog(ident, option, facility) ((void)(ident))
#define closelog() ((void)0)
#include "../../helpers/pam_fleet_approve.m"

static volatile sig_atomic_t caught;
static void remember(int sig) { caught = sig; }

static long slurp(const char *path, char *out, size_t cap) {
  int fd = open(path, O_RDONLY);
  long n;
  if (fd < 0) return -1;
  n = fa_slurp(fd, out, cap);
  close(fd);
  return n;
}

static long long now_ms(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static const char *own_home(void) {
  struct passwd *pw = getpwuid(getuid());
  return pw != NULL ? pw->pw_dir : NULL;
}

/* ask ROOT LIFETIME [UID]: steps 2 to 8 as pam_sm_authenticate runs them.
 * HARNESS_SIGNALS=sudo sets signals up as sudo has them during PAM (INT and
 * QUIT blocked), =caught catches all four, as sudo's front end does. */
static int ask(int argc, char **argv) {
  const char *root = argv[2], *mode = getenv("HARNESS_SIGNALS");
  int lifetime = atoi(argv[3]), lockfd, i;
  uid_t owner = getuid(), uid = argc > 4 ? (uid_t)strtoul(argv[4], NULL, 10) : getuid();
  long long start = now_ms();
  static struct fa_self self;
  struct fa_facts facts;
  enum fa_result r;
  enum fa_gathered got;
  sigset_t block, pending;

  if (mode != NULL && strcmp(mode, "sudo") == 0) {
    /* sudo's front end has its handler in place before the policy blocks
     * them; a background job here would otherwise start with INT ignored,
     * which macOS discards even while blocked. */
    signal(SIGINT, remember);
    signal(SIGQUIT, remember);
    sigemptyset(&block);
    sigaddset(&block, SIGINT);
    sigaddset(&block, SIGQUIT);
    sigprocmask(SIG_BLOCK, &block, NULL);
  }
  if (mode != NULL && strcmp(mode, "caught") == 0)
    for (i = 0; i < FA_NSIGNALS; i++) signal(fa_signals[i], remember);

  lockfd = fa_ready(root, owner, uid);
  if (lockfd < 0) {
    printf("result=skipped ms=%lld\n", now_ms() - start);
    return 1;
  }
  if ((got = fa_gather(&self, "testhost", "tester", own_home(), &facts)) != FA_GATHERED) {
    printf("result=%s ms=%lld\n", fa_result_name(got == FA_OTHER_NAME ? FA_NOT_SUDO : FA_CANNOT_READ),
           now_ms() - start);
    return 1;
  }
  /* A Ctrl+C that came before the module looked at anything. */
  if (getenv("HARNESS_PRESIGNAL") != NULL) raise(SIGINT);
  r = fa_ask(root, owner, uid, lifetime, lockfd, &facts);
  close(lockfd);
  sigpending(&pending);
  printf("result=%s ms=%lld int-pending=%d caught=%d\n", fa_result_name(r), now_ms() - start,
         sigismember(&pending, SIGINT), (int)caught);
  return r == FA_APPROVED ? 0 : 1;
}

static int converse(int n, const struct pam_message **m, struct pam_response **r, void *a) {
  (void)n; (void)m; (void)r; (void)a;
  return PAM_CONV_ERR;
}

int main(int argc, char **argv) {
  static char req[FA_REQUEST_CAP], rsp[FA_MAX_RESPONSE + 1];
  const char *cmd = argc > 1 ? argv[1] : "";
  char who[42];

  /* A program name no file can give: an empty one. */
  if (getenv("HARNESS_PROGNAME") != NULL) setprogname(getenv("HARNESS_PROGNAME"));
  if (strcmp(cmd, "ask") == 0 && argc >= 4) return ask(argc, argv);

  /* decide ROOT ID REQUEST_FILE EXPIRES NOW RESPONSE_FILE */
  if (strcmp(cmd, "decide") == 0 && argc == 8) {
    long n = slurp(argv[4], req, sizeof req), m = slurp(argv[7], rsp, FA_MAX_RESPONSE);
    enum fa_result r;
    if (n < 0 || m < 0) return 2;
    r = fa_decide(argv[2], getuid(), argv[3], req, (size_t)n, (time_t)atoll(argv[5]), (time_t)atoll(argv[6]),
                  rsp, (size_t)m, who);
    printf("%s %s\n", fa_result_name(r), who);
    return r == FA_APPROVED ? 0 : 1;
  }
  /* readrsp DIR NAME UID */
  if (strcmp(cmd, "readrsp") == 0 && argc == 5) {
    int dir = open(argv[2], O_RDONLY | O_DIRECTORY);
    size_t len = 0;
    enum fa_read got = fa_read_response(dir, argv[3], (uid_t)strtoul(argv[4], NULL, 10), rsp, &len);
    printf("%s %zu\n", got == FA_RSP_NONE ? "none" : got == FA_RSP_READ ? "read" :
           got == FA_RSP_STRANGERS ? "strangers" : "bad", len);
    return 0;
  }
  /* parse TEXT */
  if (strcmp(cmd, "parse") == 0 && argc == 3) {
    struct fa_response r;
    if (!fa_parse_response(argv[2], strlen(argv[2]), &r)) { printf("refused\n"); return 1; }
    printf("%s %s %s %s\n", r.approve ? "approve" : "deny", r.id, r.key, r.sig);
    return 0;
  }
  /* pubkey LINE */
  if (strcmp(cmd, "pubkey") == 0 && argc == 3) {
    char fp[64];
    SecKeyRef key = fa_parse_key(argv[2], strlen(argv[2]), fp);
    if (key == NULL) { printf("refused\n"); return 1; }
    printf("%s\n", fp);
    return 0;
  }
  /* message ID REQUEST_FILE */
  if (strcmp(cmd, "message") == 0 && argc == 4) {
    char msg[256];
    long n = slurp(argv[3], req, sizeof req);
    size_t len = n < 0 ? 0 : fa_message(argv[2], req, (size_t)n, msg, sizeof msg);
    fwrite(msg, 1, len, stdout);
    return len ? 0 : 1;
  }
  /* request ...: the request this process's own command line makes.
   * cut ...: the same after each argument with a comma is split where it
   * stands, as sudo does to --preserve-env=A,B before PAM runs. */
  if (strcmp(cmd, "request") == 0 || strcmp(cmd, "cut") == 0) {
    static struct fa_self self;
    struct fa_facts facts;
    long n;
    int i;
    for (i = 2; strcmp(cmd, "cut") == 0 && i < argc; i++) argv[i][strcspn(argv[i], ",")] = '\0';
    enum fa_gathered got = fa_gather(&self, getenv("HARNESS_HOST"), "tester", own_home(), &facts);
    if (got != FA_GATHERED) {
      printf("%s\n", fa_result_name(got == FA_OTHER_NAME ? FA_NOT_SUDO : FA_CANNOT_READ));
      return 1;
    }
    n = fa_build_request(req, sizeof req, "0123456789abcdef0123456789abcdef",
                         "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef", 100, 160, 501, &facts);
    if (n < 0) return 1;
    fwrite(req, 1, (size_t)n, stdout);
    fa_log("0123456789abcdef0123456789abcdef", 501, "probe", "", &facts);
    return 0;
  }
  /* options ARG...: what the PAM line's arguments mean */
  if (strcmp(cmd, "options") == 0) {
    const char *host = fa_host_option(argc - 2, (const char **)argv + 2);
    printf("%d %s\n", fa_timeout(argc - 2, (const char **)argv + 2), host ? host : "-");
    return 0;
  }
  /* pam SERVICE: the exported entry point, with a real handle */
  if (strcmp(cmd, "pam") == 0 && argc == 3) {
    struct pam_conv conv = { converse, NULL };
    pam_handle_t *h = NULL;
    if (pam_start(argv[2], "nobody", &conv, &h) != PAM_SUCCESS) return 2;
    printf("%d %d %d\n", pam_sm_authenticate(h, 0, 0, NULL), pam_sm_authenticate(NULL, 0, 0, NULL),
           pam_sm_setcred(h, 0, 0, NULL));
    pam_end(h, PAM_SUCCESS);
    return 0;
  }
  fprintf(stderr, "usage: see test/phone-approval/harness.m\n");
  return 2;
}
