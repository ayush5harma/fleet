// identity-host [--detach] PROGRAM [ARG...]
// identity-host --probe [PROGRAM [ARG...]]
//
// Runs PROGRAM as a child and stays alive as its parent, as its own
// "responsible process": the identity macOS privacy (TCC) checks grants
// against, for PROGRAM and for everything PROGRAM starts. It is the executable
// of each identity app fleet builds (hosts/common/identity-apps.nix), so that
// identity is the app's bundle id, name, icon and signature, which stay the
// same when the hosted tool is updated. docs/permissions.md has the whole
// picture.
//
// WHY A PARENT THAT STAYS, and not disclaim-exec (helpers/disclaim-exec.c).
// disclaim-exec replaces itself with the program, so the program's own file is
// what macOS identifies, and for three tools that file's name changes: Claude
// Code's `versions/<x.y.z>` after each update, tmux's store path after each
// rebuild, and /bin/bash for every launchd job. A parent that hosts the tool
// is one file with one name and one signature.
//
// MEASURED (macOS 27.4, 2026-12-27/28, from the privacy daemon's log:
// `log stream --level debug --predicate 'process == "tccd" AND eventMessage
// CONTAINS "SystemPolicyAllFiles"'`, the AUTHREQ_ATTRIBUTION lines):
//   - an ad hoc signed app with a host like this one, started through
//     disclaim-exec and running `/bin/ls ~/Library/Safari`: the request was
//     attributed to the app's identifier, responsible_path its executable;
//   - the same app hosting `tmux -D` (a server in the foreground), and a
//     listing run in a pane of that server: attributed to the app, not to tmux;
//   - this file, built as an app's executable and started with --detach from a
//     process that answered to another app: the pane's listing was attributed
//     to this app (`identifier=com.example.fleet-host-probe`,
//     responsible_path=.../Contents/MacOS/<name>), so the detach, the
//     self-disclaim below and `tmux -D` hold together.
//
// --detach: fork, the parent exits 0, the child becomes a session leader with
// /dev/null on stdin, stdout and stderr. For the tmux server: a launchd agent
// that is reloaded ends what is left in its job's process group, and a server
// in a session of its own is not in it (tmux's own daemon() does the same).
//
// BECOMING ITS OWN RESPONSIBLE PROCESS. A process answers to whatever started
// its ancestors unless it was spawned with the disclaim attribute. Unless
// macOS already holds this very file responsible for it, it re-executes itself
// with `responsibility_spawnattrs_setdisclaim` and POSIX_SPAWN_SETEXEC (same
// pid, same open files). The pid macOS reports does not answer that question.
// Measured on macOS 27.4, 2026-12-31, in a pane of a tmux server that a launchd
// job had started (a bash script that ends in `tmux start-server`, long gone):
// for every process under that server, this host and the program it ran
// included, macOS answered "responsible pid: the process itself, path:
// <store>/bin/bash". The pid said there was nothing to do, so the host did not
// take over and the session answered to that bash. The recorded path is what
// is compared; the same start then read "responsible: the host, path: the
// host's file". The environment variable below carries the pid across
// that one exec so that it cannot loop, and is removed before PROGRAM starts:
// a host started later inside the hosted tool (Claude Code in a pane of the
// hosted tmux) must disclaim for itself. Both functions are exported by
// libSystem and are in no public header, so they are declared here and
// weak-imported; without them this continues as it is.
//
// SIGNALS. SIGTERM, SIGHUP, SIGUSR1 and SIGUSR2 are passed on to PROGRAM
// (launchd stops a job with SIGTERM; tmux reads the two user signals).
// SIGINT and SIGQUIT are ignored here: the terminal sends them to the whole
// foreground group, PROGRAM decides what they mean, and this process has to
// outlive it to report its status. A signal that was already ignored when this
// started (nohup) stays ignored for both. A stop is mirrored only where a
// shell does job control over this process (it is not a session leader): when
// PROGRAM stops, this stops too, so the shell sees its job stopped, and on
// SIGCONT it continues PROGRAM.
//
// --probe: starts /usr/bin/true as a child and exits with its status, so a
// caller can prove the app still runs before it hands a job to it (an app
// whose executable was damaged is killed by the kernel as it starts, and the
// job would be gone with it: scripts/lib/identity.sh asks first and runs the
// job by itself when this does not answer 0). With a PROGRAM, it also answers
// whether this app would run it: 126 where the list below refuses it.
//
// WHAT IS NOT PASSED ON. Every DYLD_* variable is removed before anything is
// started: the installed app is signed with the hardened runtime, which makes
// the loader ignore them for this process, and the hosted program must not
// load somebody else's library under the app's grants either. With --detach
// every open file above stderr is closed: a lock the starter held would
// otherwise last as long as the tmux server (seen with lsof, 2026-12-28).
//
// A SEALED LIST (built with -DIDENTITY_SEALED and a header that defines
// sealed_list; hosts/common/identity-apps.nix does it for an identity declared
// `restricted`, which the `fleet` one is). Any process of the same user can
// start this executable, and what it starts is covered by the app's grants. A
// launchd job's `sh` held none, so an app that ran any command would be a way
// to borrow Full Disk Access. A restricted app therefore runs only the command
// lines compiled into it: the file must be under /nix/store, which the user
// cannot write, and is compared after realpath; every argument must be equal;
// anything else is refused with 126 and one line, and nothing is started. The
// list is in the executable and not in a file beside it because macOS checks
// an executable's pages as they load and a resource file only when somebody
// asks. The environment is not passed on either, since the listed scripts
// find their tools by name: it is rebuilt from the account (HOME, USER,
// LOGNAME, SHELL, TMPDIR), launchd's own PATH, a few harmless variables, and
// the variables sealed beside the command (its agent's EnvironmentVariables).
// The format: a command per line, words separated by tabs; each line that
// follows and starts with a space is one NAME=value for it.
// WHAT THIS DOES NOT STOP: the listed scripts read their settings from the
// home folder, and whoever can use this Mac's signing key through codesign
// can sign another program as this app. docs/permissions.md says so.
//
// Exit status: PROGRAM's, or 128 + the signal that ended it. 64 for a usage
// error, 127 when PROGRAM is not found, 126 when it cannot be started or a
// restricted app refuses it.
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <pwd.h>
#include <signal.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;
extern int responsibility_spawnattrs_setdisclaim(posix_spawnattr_t *attrs, int disclaim)
    __attribute__((weak_import));
extern int responsibility_get_responsible_for_pid(pid_t pid, pid_t *responsible_pid,
                                                  uint64_t *responsible_unique_pid,
                                                  size_t *path_len, char *path)
    __attribute__((weak_import));

#define GUARD "FLEET_IDENTITY_HOST_PID"

static volatile sig_atomic_t child = 0;

static void forward(int sig) {
  if (child > 0) kill((pid_t)child, sig);
}

static void noop(int sig) { (void)sig; }

static int ignored(int sig) {
  struct sigaction old;
  return sigaction(sig, NULL, &old) == 0 && old.sa_handler == SIG_IGN;
}

static void handle(int sig, void (*fn)(int)) {
  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = fn;
  sigemptyset(&sa.sa_mask);
  sigaction(sig, &sa, NULL);
}

// Removed where it stands: the hosted program must not load a library of
// somebody else's choosing under the app's grants.
static void drop_dyld(void) {
  for (;;) {
    char name[256];
    int found = 0;
    for (char **e = environ; e != NULL && *e != NULL; e++) {
      const char *eq = strchr(*e, '=');
      size_t n = eq != NULL ? (size_t)(eq - *e) : 0;
      if (strncmp(*e, "DYLD_", 5) != 0 || n == 0 || n >= sizeof name) continue;
      memcpy(name, *e, n);
      name[n] = '\0';
      found = 1;
      break;
    }
    if (!found || unsetenv(name) != 0) return;
  }
}

#ifdef IDENTITY_SEALED
// Where a sealed command must live. Only test/identities sets another.
#ifndef IDENTITY_STORE
#define IDENTITY_STORE "/nix/store/"
#endif
#define STORE IDENTITY_STORE

// words: splits a line at its tabs, in place. Returns how many.
static int words(char *line, char **out, int max) {
  int n = 0;
  char *w;
  while (n < max && (w = strsep(&line, "\t")) != NULL) out[n++] = w;
  return line == NULL ? n : -1;
}

// sealed_find: is this command line on the list? On a match `resolved` is the
// file to run and the answer points at the lines that follow the command (its
// variables). NULL when it is not on the list.
static const char *sealed_find(char **target, char *resolved) {
  char mine[PATH_MAX];
  int argc = 0;
  while (target[argc] != NULL) argc++;
  if (strchr(target[0], '/') == NULL || realpath(target[0], resolved) == NULL) return NULL;
  if (strncmp(resolved, STORE, sizeof STORE - 1) != 0) return NULL;

  const char *p = sealed_list;
  while (*p != '\0') {
    const char *end = strchr(p, '\n');
    size_t len = end != NULL ? (size_t)(end - p) : strlen(p);
    const char *next = end != NULL ? end + 1 : p + len;
    if (*p != ' ' && len > 0 && len < 16384) {
      char line[16384];
      char *w[256];
      memcpy(line, p, len);
      line[len] = '\0';
      int n = words(line, w, 256);
      int same = n == argc && realpath(w[0], mine) != NULL && strcmp(mine, resolved) == 0 &&
                 strncmp(mine, STORE, sizeof STORE - 1) == 0;
      for (int i = 1; same && i < argc; i++) same = strcmp(w[i], target[i]) == 0;
      if (same) return next;
    }
    p = next;
  }
  return NULL;
}

// The environment a sealed command gets: nothing of the caller's but a few
// variables that cannot change what a script runs.
static void sealed_environment(const char *vars) {
  static const char *const kept[] = {"LANG", "LC_ALL", "LC_CTYPE", "TZ", "TERM", "COMMAND_MODE",
                                     "XPC_SERVICE_NAME", "XPC_FLAGS", "__CF_USER_TEXT_ENCODING",
                                     "SSH_AUTH_SOCK"};
  char *values[sizeof kept / sizeof *kept];
  char tmp[PATH_MAX];
  for (size_t i = 0; i < sizeof kept / sizeof *kept; i++) {
    const char *v = getenv(kept[i]);
    values[i] = v != NULL ? strdup(v) : NULL;
  }
  static char *none[] = {NULL};
  environ = none;
  setenv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin", 1);
  struct passwd *pw = getpwuid(getuid());
  if (pw != NULL) {
    setenv("HOME", pw->pw_dir, 1);
    setenv("USER", pw->pw_name, 1);
    setenv("LOGNAME", pw->pw_name, 1);
    setenv("SHELL", pw->pw_shell, 1);
  }
  if (confstr(_CS_DARWIN_USER_TEMP_DIR, tmp, sizeof tmp) > 0) setenv("TMPDIR", tmp, 1);
  for (size_t i = 0; i < sizeof kept / sizeof *kept; i++) {
    if (values[i] != NULL) setenv(kept[i], values[i], 1);
  }
  while (vars != NULL && *vars == ' ') {
    const char *end = strchr(vars, '\n');
    size_t len = end != NULL ? (size_t)(end - vars) : strlen(vars);
    char *pair = strndup(vars + 1, len - 1);
    char *eq = pair != NULL ? strchr(pair, '=') : NULL;
    if (eq != NULL && eq != pair) {
      *eq = '\0';
      setenv(pair, eq + 1, 1);
    }
    free(pair);
    vars = end != NULL ? end + 1 : vars + len;
  }
}
#endif

// --probe: can this app start a program at all?
static int probe(void) {
  static char *const args[] = {"true", NULL};
  static char *const none[] = {NULL};
  pid_t pid;
  int status;
  int rc = posix_spawn(&pid, "/usr/bin/true", NULL, NULL, args, none);
  if (rc != 0) {
    fprintf(stderr, "identity-host: /usr/bin/true: %s\n", strerror(rc));
    return 126;
  }
  while (waitpid(pid, &status, 0) < 0) {
    if (errno != EINTR) return 126;
  }
  return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}

// 1 when macOS already holds the file at SELF responsible for this process:
// its own pid, and the recorded path is that file. Anything else, a call that
// fails or is not there included, is 0, and costs one re-exec.
static int responsible_is(const char *self) {
  pid_t rpid = 0;
  uint64_t unique = 0;
  char recorded[PATH_MAX] = "";
  size_t len = sizeof recorded;
  struct stat a, b;

  if (responsibility_get_responsible_for_pid == NULL) return 0;
  if (responsibility_get_responsible_for_pid(getpid(), &rpid, &unique, &len, recorded) != 0) return 0;
  if (rpid != getpid()) return 0;
  return stat(recorded, &a) == 0 && stat(self, &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino;
}

// Returns only when the re-exec could not be done, or is not needed.
static void disclaim_self(char **target) {
  char path[PATH_MAX];
  uint32_t size = sizeof path;
  char pid[32];
  posix_spawnattr_t attrs;
  int n = 0;

  if (responsibility_spawnattrs_setdisclaim == NULL) return;
  if (_NSGetExecutablePath(path, &size) != 0) return;
  if (responsible_is(path)) return;
  while (target[n] != NULL) n++;
  char **argv = calloc((size_t)n + 2, sizeof *argv);
  if (argv == NULL) return;
  argv[0] = path;
  memcpy(argv + 1, target, (size_t)n * sizeof *argv);

  snprintf(pid, sizeof pid, "%ld", (long)getpid());
  if (setenv(GUARD, pid, 1) == 0 && posix_spawnattr_init(&attrs) == 0) {
    if (posix_spawnattr_setflags(&attrs, POSIX_SPAWN_SETEXEC) == 0 &&
        responsibility_spawnattrs_setdisclaim(&attrs, 1) == 0) {
      posix_spawn(NULL, path, NULL, &attrs, argv, environ);
    }
    posix_spawnattr_destroy(&attrs);
  }
  unsetenv(GUARD);
  free(argv);
}

int main(int argc, char **argv) {
  int detach = 0, probing = 0;
  char **target = argv + 1;
  if (argc > 1 && strcmp(argv[1], "--detach") == 0) {
    detach = 1;
    target++;
  } else if (argc > 1 && strcmp(argv[1], "--probe") == 0) {
    probing = 1;
    target++;
  }
  if (*target == NULL && !probing) {
    fprintf(stderr, "usage: identity-host [--detach] PROGRAM [ARG...]\n       identity-host --probe [PROGRAM [ARG...]]\n");
    return 64;
  }
  drop_dyld();

#ifdef IDENTITY_SEALED
  char sealed_file[PATH_MAX];
  const char *sealed_vars = NULL;
  if (*target != NULL) {
    sealed_vars = sealed_find(target, sealed_file);
    if (sealed_vars == NULL) {
      fprintf(stderr, "identity-host: refused: %s is not a command this app was built to run\n", target[0]);
      return 126;
    }
    target[0] = sealed_file;
  }
#endif
  if (probing) return probe();

  const char *guard = getenv(GUARD);
  int disclaimed = guard != NULL && atol(guard) == (long)getpid();
  unsetenv(GUARD);

  if (detach) {
    pid_t p = fork();
    if (p < 0) {
      fprintf(stderr, "identity-host: fork: %s\n", strerror(errno));
      return 126;
    }
    if (p > 0) _exit(0);
    setsid();
    int null = open("/dev/null", O_RDWR);
    if (null >= 0) {
      dup2(null, STDIN_FILENO);
      dup2(null, STDOUT_FILENO);
      dup2(null, STDERR_FILENO);
    }
    // Nothing the starter had open stays open in a server that outlives it.
    int top = getdtablesize();
    if (top < 0 || top > 65536) top = 65536;
    for (int fd = STDERR_FILENO + 1; fd < top; fd++) close(fd);
  }

  if (!disclaimed) disclaim_self(target);

  // The signals this process handles for itself are reset for PROGRAM, and
  // held back until its pid is known so that none is lost in between.
  static const int passed[] = {SIGTERM, SIGHUP, SIGUSR1, SIGUSR2};
  static const int stops[] = {SIGTSTP, SIGTTIN, SIGTTOU};
  static const int mine[] = {SIGINT, SIGQUIT};
  sigset_t hold, before, defaults;
  sigemptyset(&hold);
  sigemptyset(&defaults);
  for (size_t i = 0; i < sizeof passed / sizeof *passed; i++) {
    if (ignored(passed[i])) continue;
    sigaddset(&hold, passed[i]);
    handle(passed[i], forward);
  }
  int job_control = getsid(0) != getpid();
  for (size_t i = 0; job_control && i < sizeof stops / sizeof *stops; i++) {
    if (!ignored(stops[i])) handle(stops[i], noop);
  }
  for (size_t i = 0; i < sizeof mine / sizeof *mine; i++) {
    if (ignored(mine[i])) continue;
    sigaddset(&defaults, mine[i]);
    signal(mine[i], SIG_IGN);
  }
  sigprocmask(SIG_BLOCK, &hold, &before);
#ifdef IDENTITY_SEALED
  sealed_environment(sealed_vars);
#endif

  posix_spawnattr_t attrs;
  pid_t pid = 0;
  int rc = posix_spawnattr_init(&attrs);
  if (rc == 0) {
    posix_spawnattr_setflags(&attrs, POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK);
    posix_spawnattr_setsigdefault(&attrs, &defaults);
    posix_spawnattr_setsigmask(&attrs, &before);
    rc = posix_spawnp(&pid, target[0], NULL, &attrs, target, environ);
    posix_spawnattr_destroy(&attrs);
  }
  if (rc != 0) {
    fprintf(stderr, "identity-host: %s: %s\n", target[0], strerror(rc));
    return rc == ENOENT ? 127 : 126;
  }
  child = pid;
  sigprocmask(SIG_SETMASK, &before, NULL);

  for (;;) {
    int status;
    pid_t r = waitpid(pid, &status, WUNTRACED);
    if (r < 0) {
      if (errno == EINTR) continue;
      fprintf(stderr, "identity-host: waitpid: %s\n", strerror(errno));
      return 126;
    }
    if (WIFSTOPPED(status)) {
      if (job_control) {
        kill(getpid(), SIGSTOP);
        kill(pid, SIGCONT);
      }
      continue;
    }
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
  }
}
