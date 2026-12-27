// identity-host [--detach] PROGRAM [ARG...]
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
// its ancestors unless it was spawned with the disclaim attribute. When this
// one finds that somebody else is responsible for it, it re-executes itself
// with `responsibility_spawnattrs_setdisclaim` and POSIX_SPAWN_SETEXEC (same
// pid, same open files). The environment variable below carries the pid across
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
// Exit status: PROGRAM's, or 128 + the signal that ended it. 64 for a usage
// error, 127 when PROGRAM is not found, 126 when it cannot be started.
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;
extern int responsibility_spawnattrs_setdisclaim(posix_spawnattr_t *attrs, int disclaim)
    __attribute__((weak_import));
extern pid_t responsibility_get_pid_responsible_for_pid(pid_t pid) __attribute__((weak_import));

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

// Returns only when the re-exec could not be done.
static void disclaim_self(char **target) {
  char path[PATH_MAX];
  uint32_t size = sizeof path;
  char pid[32];
  posix_spawnattr_t attrs;
  int n = 0;

  if (responsibility_spawnattrs_setdisclaim == NULL) return;
  if (responsibility_get_pid_responsible_for_pid != NULL &&
      responsibility_get_pid_responsible_for_pid(getpid()) == getpid())
    return;
  if (_NSGetExecutablePath(path, &size) != 0) return;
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
  int detach = 0;
  char **target = argv + 1;
  if (argc > 1 && strcmp(argv[1], "--detach") == 0) {
    detach = 1;
    target++;
  }
  if (*target == NULL) {
    fprintf(stderr, "usage: identity-host [--detach] PROGRAM [ARG...]\n");
    return 64;
  }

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
      if (null > STDERR_FILENO) close(null);
    }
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
