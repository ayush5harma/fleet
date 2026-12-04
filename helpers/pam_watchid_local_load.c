/*
 * pam_watchid_local_load [--resolve-only] <module.so>: exit 0 if Apple's
 * libpam could load the module (and call it), 1 if not. Installed beside
 * the Watch module by overlays/default.nix.
 *
 * Why. Apple's OpenPAM loads every module a policy names in pam_start, and a
 * line whose module will not load (a missing file, a framework or symbol
 * this macOS does not have) fails pam_start for the whole service, whatever
 * the line's control flag. sudo calls pam_start before it looks at NOPASSWD
 * (plugins/sudoers/check.c), so a broken sudo_local line locks out every
 * sudo: the password, `nix-switch --gui-auth`'s one-shot rule and Claude's
 * grant alike (PR #215 review round 3, M1). Three callers keep that from
 * shipping: the overlay's build (it fails), test/watch-auth/run-all.sh
 * (against the store builds the system closure names) and activation
 * (hosts/common/sudo.nix removes sudo_local when this fails for any module
 * it names, which leaves Apple's own password lines).
 *
 * What it does: dlopen with RTLD_NOW, as OpenPAM does, so every symbol is
 * bound here rather than at the first sudo; resolve the two entry points
 * OpenPAM calls for an `auth` line; and call both. SSH_CONNECTION is set
 * first, and the Watch module's guard reads it before anything else, so both
 * answer PAM_IGNORE without reading the (null) handle or asking
 * LocalAuthentication: nothing is shown and nobody is asked.
 *
 * --resolve-only stops before the calls, for a module that reads the handle
 * first: pam_reattach reads its options through it (openpam_get_option), so
 * it cannot be called with a null one (review round 4, L3). Binding every
 * symbol and finding both entry points is all OpenPAM's load does before it
 * calls anything, and a symbol a macOS update dropped (pam_reattach imports
 * libxpc's undocumented xpc_pipe_* calls) fails right there.
 */
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define PAM_IGNORE 25   /* security/pam_constants.h; test/watch-auth checks it */

typedef int (*pam_sm_fn)(void *, int, int, const char **);

int main(int argc, char **argv) {
  const char *self = argv[0];
  int call = 1;
  if (argc == 3 && strcmp(argv[1], "--resolve-only") == 0) { call = 0; argv++; argc--; }
  if (argc != 2) {
    fprintf(stderr, "usage: %s [--resolve-only] <module.so>\n", self);
    return 2;
  }
  if (setenv("SSH_CONNECTION", "192.0.2.1 1 192.0.2.2 22", 1) != 0) return 1;
  void *module = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
  if (module == NULL) {
    fprintf(stderr, "%s: does not load: %s\n", argv[1], dlerror());
    return 1;
  }
  pam_sm_fn authenticate = (pam_sm_fn)dlsym(module, "pam_sm_authenticate");
  pam_sm_fn setcred = (pam_sm_fn)dlsym(module, "pam_sm_setcred");
  if (authenticate == NULL || setcred == NULL) {
    fprintf(stderr, "%s: no pam_sm_authenticate or pam_sm_setcred\n", argv[1]);
    return 1;
  }
  if (!call) return 0;
  int a = authenticate(NULL, 0, 0, NULL), s = setcred(NULL, 0, 0, NULL);
  if (a != PAM_IGNORE || s != PAM_IGNORE) {
    fprintf(stderr, "%s: answered %d and %d to a remote session, not %d\n", argv[1], a, s, PAM_IGNORE);
    return 1;
  }
  return 0;
}
