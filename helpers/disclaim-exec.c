// disclaim-exec PROGRAM [ARG...]
//
// Replaces itself with PROGRAM, like exec, and makes PROGRAM its own
// "responsible process": the identity macOS privacy (TCC) checks grants
// against, for PROGRAM and for everything PROGRAM starts.
//
// WHY. A process normally answers to whatever app started its ancestors, which
// is how a command typed in a terminal uses the terminal's grants. A tmux
// server is the exception: it becomes its own responsible process when it
// detaches from the client that started it, whoever that was. Measured on
// macOS 27.3 with tmux 3.8 from the privacy daemon's own log
// (`log show --predicate 'process == "tccd"'`, AUTHREQ_ATTRIBUTION): a listing
// run in a pane of a server that a still-running app had started was
// attributed to `responsible_path=/nix/store/<hash>-tmux-3.8/bin/tmux`, not to
// that app. So nothing in a pane uses the terminal's grants, and a grant made
// to the tmux binary is keyed to a store path and an ad hoc signature that the
// next rebuild replaces.
//
// A program with a stable signature of its own does not need the terminal.
// Started through this helper from the same pane, Anthropic's ClaudeCode.app
// executable was attributed to `identifier=com.anthropic.claude-code` and read
// a folder the plain launch was refused. That is what claude-launch uses this
// for; Claude Code does the same thing itself on its background path
// (`macDisclaimResponsibility`).
//
// Only worth doing for a program whose signature is stable (a bundle id and a
// team). Disclaiming for an ad hoc or path-keyed binary gives it an identity
// of its own that dies with the next build.
//
// `responsibility_spawnattrs_setdisclaim` is exported by libSystem but is in
// no public header, so it is declared here and weak-imported: on a system
// without it, or if the call fails, this is a plain exec and the caller gets
// the behaviour it had before. POSIX_SPAWN_SETEXEC keeps the pid, the open
// files and the environment, so a launcher that recorded its pid stays right.
#include <errno.h>
#include <spawn.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

extern char **environ;
extern int responsibility_spawnattrs_setdisclaim(posix_spawnattr_t *attrs, int disclaim)
    __attribute__((weak_import));

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: disclaim-exec PROGRAM [ARG...]\n");
    return 64;
  }
  char **target = argv + 1;

  posix_spawnattr_t attrs;
  if (responsibility_spawnattrs_setdisclaim != NULL && posix_spawnattr_init(&attrs) == 0) {
    if (posix_spawnattr_setflags(&attrs, POSIX_SPAWN_SETEXEC) == 0 &&
        responsibility_spawnattrs_setdisclaim(&attrs, 1) == 0) {
      // Returns only on failure; the plain exec below reports it.
      posix_spawnp(NULL, target[0], NULL, &attrs, target, environ);
    }
    posix_spawnattr_destroy(&attrs);
  }

  execvp(target[0], target);
  fprintf(stderr, "disclaim-exec: %s: %s\n", target[0], strerror(errno));
  return errno == ENOENT ? 127 : 126;
}
