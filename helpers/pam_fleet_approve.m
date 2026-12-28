/*
 * pam_fleet_approve: a sudo that the owner's enrolled phone may approve.
 * Built by overlays/default.nix, wired into /etc/pam.d/sudo_local by
 * hosts/common/sudo.nix (sc.features.phoneApproval), tested by
 * test/phone-approval/run-all.sh. docs/phone-approval.md has the protocol and
 * the threat model; the app is built against that page.
 *
 * It asks for no password, stores none and types none. The module writes a
 * one-time request, the phone signs that exact request with a Secure Enclave
 * key that needs Face ID for every signature, and the module checks the
 * signature against the public keys in approvers/, which only root writes.
 *
 * Every path but a verified approval is PAM_IGNORE, and the line is
 * `sufficient`, so Apple Watch, Touch ID and the password are what they were.
 * With no phone listening it costs a directory scan and one flock.
 *
 * No PAM conversation. Nothing from the environment moves a path or changes a
 * decision (sudo is setuid): TMUX_PANE and the few variables of
 * fa_env_names are read only to be shown. FA_ROOT is the one place the state
 * directory is named. The functions
 * take the root as an argument so that the test can compile this file into its
 * own binary with a scratch one; the module passes the constant and exports
 * nothing but its two entry points.
 *
 * Ctrl+C (read in sudo 1.9.17p2's source, plugins/sudoers/auth/sudo_auth.c):
 * sudo blocks SIGINT and SIGQUIT for the whole authentication and unblocks
 * them only while it reads a password, so here they only become pending. The
 * wait looks for them, as sudo's own user_interrupted() does, and watches
 * HUP and TERM (which sudo catches and remembers) through kqueue. No handler
 * or mask is changed: whatever sudo does with the signal it still does.
 */
#include <CommonCrypto/CommonDigest.h>
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <crt_externs.h>
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <limits.h>
#include <pwd.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/types.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>

/* OpenPAM's values (security/pam_constants.h), defined here because nixpkgs'
 * SDK ships no PAM headers (helpers/pam_watchid_local.m says more);
 * test/phone-approval compares them with the macOS SDK's. */
#define PAM_SUCCESS 0
#define PAM_IGNORE 25
#define PAM_SERVICE 1
#define PAM_USER 2
typedef struct pam_handle pam_handle_t;
typedef int (*pam_get_item_fn)(const pam_handle_t *, int, const void **);
#define LIBPAM_DYLIB "/usr/lib/libpam.2.dylib"

#define FA_ROOT "/var/db/fleet-approve"
#define FA_TIMEOUT_DEFAULT 120
#define FA_TIMEOUT_MIN 10
#define FA_TIMEOUT_MAX 120
#define FA_MAX_PENDING 8
#define FA_MAX_ARGS 64
#define FA_MAX_ARG_BYTES 4096
#define FA_MAX_RESPONSE 4096
#define FA_MAX_APPROVER 1024
/* responses/ is writable by every account, so a sweep looks at so many. */
#define FA_SWEEP_MAX 512
/* Older than the longest wait: left behind by a sudo that was killed. */
#define FA_STALE (FA_TIMEOUT_MAX + 10)
#define FA_REQUEST_CAP 65536
#define FA_POLL_NS (200 * 1000 * 1000)
#define FA_LOG_COMMAND 200
#define FA_KEY_POINT 65

enum fa_result {
  FA_APPROVED, FA_DENIED, FA_BAD_RESPONSE, FA_UNKNOWN_KEY, FA_BAD_SIGNATURE,
  FA_EXPIRED, FA_NO_LISTENER, FA_INTERRUPTED, FA_TOO_MANY, FA_CANNOT_READ, FA_NOT_SUDO, FA_ERROR,
};

static const char *fa_result_name(enum fa_result r) {
  static const char *const names[] = {
    "approved", "denied", "bad-response", "unknown-key", "bad-signature",
    "expired", "listener-gone", "interrupted", "too-many-pending", "cannot-read", "not-run-as-sudo", "error",
  };
  return names[r];
}

/* ── Text ───────────────────────────────────────────────────────────────── */

struct fa_buf { char *p; size_t len, cap; int over; };

static void fa_put(struct fa_buf *b, const char *s, size_t n) {
  if (b->over || n >= b->cap - b->len) { b->over = 1; return; }
  memcpy(b->p + b->len, s, n);
  b->len += n;
  b->p[b->len] = '\0';
}
static void fa_puts(struct fa_buf *b, const char *s) { fa_put(b, s, strlen(s)); }

/* The well formed UTF-8 sequence at s: its length and code point, or 0 for a
 * byte that starts none (cut off, overlong, a surrogate, past U+10FFFF). */
static size_t fa_utf8(const char *s, size_t n, uint32_t *cp) {
  const unsigned char *u = (const unsigned char *)s;
  size_t len, i;
  uint32_t v, min;
  if (n == 0) return 0;
  if (u[0] < 0x80) { *cp = u[0]; return 1; }
  if ((u[0] & 0xE0) == 0xC0) { len = 2; v = u[0] & 0x1F; min = 0x80; }
  else if ((u[0] & 0xF0) == 0xE0) { len = 3; v = u[0] & 0x0F; min = 0x800; }
  else if ((u[0] & 0xF8) == 0xF0) { len = 4; v = u[0] & 0x07; min = 0x10000; }
  else return 0;
  if (n < len) return 0;
  for (i = 1; i < len; i++) {
    if ((u[i] & 0xC0) != 0x80) return 0;
    v = (v << 6) | (u[i] & 0x3F);
  }
  if (v < min || v > 0x10FFFF || (v >= 0xD800 && v <= 0xDFFF)) return 0;
  *cp = v;
  return len;
}

/* Characters that move, hide, reorder or stand for nothing on screen: the
 * controls, the line separators and Unicode's default-ignorables (soft
 * hyphen, bidi marks, zero widths, fillers, variation selectors, tags), with
 * the interlinear marks and the blank braille cell. */
static int fa_hidden(uint32_t c) {
  static const uint32_t ranges[][2] = {
    { 0x00, 0x1F }, { 0x7F, 0x9F }, { 0xAD, 0xAD }, { 0x034F, 0x034F }, { 0x061C, 0x061C },
    { 0x115F, 0x1160 }, { 0x17B4, 0x17B5 }, { 0x180B, 0x180F }, { 0x200B, 0x200F }, { 0x2028, 0x202E },
    { 0x2060, 0x206F }, { 0x2800, 0x2800 }, { 0x3164, 0x3164 }, { 0xFE00, 0xFE0F }, { 0xFEFF, 0xFEFF },
    { 0xFFA0, 0xFFA0 }, { 0xFFF0, 0xFFFB }, { 0x1BCA0, 0x1BCA3 }, { 0x1D173, 0x1D17A },
    { 0xE0000, 0xE0FFF },
  };
  size_t i;
  for (i = 0; i < sizeof ranges / sizeof ranges[0]; i++)
    if (c >= ranges[i][0] && c <= ranges[i][1]) return 1;
  return 0;
}

/* A JSON string of UTF-8: a byte that is not UTF-8 becomes U+FFFD, and a
 * hidden character is escaped, so none ever stands raw in the request. */
static void fa_json_string(struct fa_buf *b, const char *s, size_t n) {
  size_t i = 0;
  fa_puts(b, "\"");
  while (i < n) {
    uint32_t c = 0;
    size_t len = fa_utf8(s + i, n - i, &c);
    if (len == 0) { fa_puts(b, "\xEF\xBF\xBD"); i++; continue; }
    if (c == '"' || c == '\\') { fa_puts(b, "\\"); fa_put(b, s + i, 1); }
    else if (fa_hidden(c)) {
      char esc[16];   /* JSON has no \u past U+FFFF: a surrogate pair */
      if (c < 0x10000) snprintf(esc, sizeof esc, "\\u%04x", (unsigned)c);
      else snprintf(esc, sizeof esc, "\\u%04x\\u%04x", (unsigned)(0xD800 + ((c - 0x10000) >> 10)),
                    (unsigned)(0xDC00 + ((c - 0x10000) & 0x3FF)));
      fa_puts(b, esc);
    } else fa_put(b, s + i, len);
    i += len;
  }
  fa_puts(b, "\"");
}

static void fa_hex(const uint8_t *in, size_t n, char *out) {
  static const char digits[] = "0123456789abcdef";
  size_t i;
  for (i = 0; i < n; i++) { out[2 * i] = digits[in[i] >> 4]; out[2 * i + 1] = digits[in[i] & 15]; }
  out[2 * n] = '\0';
}

static const char fa_b64_chars[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

/* Strict base64: the whole string, padded to a multiple of four. The decoded
 * length, or -1. */
static long fa_b64_decode(const char *in, size_t n, uint8_t *out, size_t cap) {
  size_t i, pad = 0, len = 0;
  uint32_t acc = 0;
  int bits = 0;
  if (n == 0 || n % 4 != 0) return -1;
  if (in[n - 1] == '=') pad++;
  if (in[n - 2] == '=') pad++;
  for (i = 0; i < n - pad; i++) {
    const char *at = in[i] ? strchr(fa_b64_chars, in[i]) : NULL;
    if (at == NULL) return -1;
    acc = (acc << 6) | (uint32_t)(at - fa_b64_chars);
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      if (len >= cap) return -1;
      out[len++] = (uint8_t)(acc >> bits);
    }
  }
  return (long)len;
}

/* "SHA256:<base64 without padding>" of a key blob, as ssh-keygen prints it. */
static void fa_fingerprint(const uint8_t *blob, size_t n, char out[64]) {
  uint8_t d[CC_SHA256_DIGEST_LENGTH + 1] = {0};
  size_t i, o = 7;
  CC_SHA256(blob, (CC_LONG)n, d);
  memcpy(out, "SHA256:", 7);
  for (i = 0; i < CC_SHA256_DIGEST_LENGTH; i += 3) {
    uint32_t v = ((uint32_t)d[i] << 16) | ((uint32_t)d[i + 1] << 8) |
                 (i + 2 < CC_SHA256_DIGEST_LENGTH ? d[i + 2] : 0);
    out[o++] = fa_b64_chars[v >> 18];
    out[o++] = fa_b64_chars[(v >> 12) & 63];
    out[o++] = fa_b64_chars[(v >> 6) & 63];
    out[o++] = fa_b64_chars[v & 63];
  }
  out[o - 1] = '\0';   /* 32 bytes is 43 characters; the 44th is padding */
}

/* ── Files, all opened so that nobody else's link is followed ──────────── */

/* A directory of the state tree: the expected owner's, and writable by others
 * only where it must be (responses, listeners), then with the sticky bit. */
static int fa_opendir(const char *root, const char *sub, uid_t owner, int shared) {
  char path[1024];
  struct stat st;
  int fd;
  if (snprintf(path, sizeof path, "%s%s%s", root, *sub ? "/" : "", sub) >= (int)sizeof path) return -1;
  fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | (*sub ? O_NOFOLLOW : 0));
  if (fd < 0) return -1;
  if (fstat(fd, &st) != 0 || st.st_uid != owner ||
      (shared ? !(st.st_mode & S_ISVTX) : (st.st_mode & (S_IWGRP | S_IWOTH)) != 0)) {
    close(fd);
    return -1;
  }
  return fd;
}

/* At most cap bytes of an open file; -1 when it holds more or cannot be read. */
static long fa_slurp(int fd, char *out, size_t cap) {
  size_t len = 0;
  char extra;
  for (;;) {
    ssize_t n = len < cap ? read(fd, out + len, cap - len) : read(fd, &extra, 1);
    if (n < 0 && errno == EINTR) continue;
    if (n < 0) return -1;
    if (n == 0) return (long)len;
    if (len >= cap) return -1;
    len += (size_t)n;
  }
}

/* ── Approvers ─────────────────────────────────────────────────────────── */

/* NAME.pub with NAME [a-z0-9][a-z0-9-]{0,40}: NAME into name, or 0. */
static int fa_approver_name(const char *file, char name[42]) {
  size_t n = strlen(file), i;
  if (n < 5 || n > 45 || strcmp(file + n - 4, ".pub") != 0 || file[0] == '-') return 0;
  n -= 4;
  for (i = 0; i < n; i++) {
    char c = file[i];
    if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-')) return 0;
  }
  memcpy(name, file, n);
  name[n] = '\0';
  return 1;
}

/* One ssh wire string at *p, which must be exactly want. */
static int fa_wire_is(const uint8_t **p, const uint8_t *end, const void *want, size_t n) {
  const uint8_t *s = *p;
  uint32_t len;
  if (end - s < 4) return 0;
  len = ((uint32_t)s[0] << 24) | ((uint32_t)s[1] << 16) | ((uint32_t)s[2] << 8) | s[3];
  if (len != n || (size_t)(end - s - 4) < n || (want != NULL && memcmp(s + 4, want, n) != 0)) return 0;
  *p = s + 4 + n;
  return 1;
}

/* "ecdsa-sha2-nistp256 <base64> [comment]": the public key, NULL when the line
 * is anything else (another curve, options, a point off the curve). */
static SecKeyRef fa_parse_key(const char *line, size_t n, char fp[64]) {
  static const char type[] = "ecdsa-sha2-nistp256", curve[] = "nistp256";
  uint8_t blob[256];
  const uint8_t *p = blob, *point;
  const char *b64, *stop;
  long len;
  size_t i;
  CFDataRef data;
  CFNumberRef bits;
  CFDictionaryRef attrs;
  SecKeyRef key;
  int size = 256;

  if (n > 0 && line[n - 1] == '\n') n--;
  if (memchr(line, '\n', n) != NULL || n <= sizeof type || memcmp(line, type, sizeof type - 1) != 0 ||
      line[sizeof type - 1] != ' ') return NULL;
  b64 = line + sizeof type;
  stop = memchr(b64, ' ', (size_t)(line + n - b64));
  i = (size_t)((stop != NULL ? stop : line + n) - b64);
  len = fa_b64_decode(b64, i, blob, sizeof blob);
  if (len < 0) return NULL;
  if (!fa_wire_is(&p, blob + len, type, sizeof type - 1) ||
      !fa_wire_is(&p, blob + len, curve, sizeof curve - 1)) return NULL;
  point = p + 4;
  if (!fa_wire_is(&p, blob + len, NULL, FA_KEY_POINT) || p != blob + len || point[0] != 0x04) return NULL;
  if (fp != NULL) fa_fingerprint(blob, (size_t)len, fp);

  data = CFDataCreate(NULL, point, FA_KEY_POINT);
  bits = CFNumberCreate(NULL, kCFNumberIntType, &size);
  {
    const void *keys[] = { kSecAttrKeyType, kSecAttrKeyClass, kSecAttrKeySizeInBits };
    const void *values[] = { kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClassPublic, bits };
    attrs = CFDictionaryCreate(NULL, keys, values, 3, &kCFTypeDictionaryKeyCallBacks,
                               &kCFTypeDictionaryValueCallBacks);
  }
  key = (data != NULL && attrs != NULL) ? SecKeyCreateWithData(data, attrs, NULL) : NULL;
  if (attrs != NULL) CFRelease(attrs);
  if (bits != NULL) CFRelease(bits);
  if (data != NULL) CFRelease(data);
  return key;
}

/* The enrolled key whose fingerprint is want (NULL: the first good one), with
 * its file's name. Only a regular file of the expected owner that nobody else
 * can write counts. */
static SecKeyRef fa_find_approver(const char *root, uid_t owner, const char *want, char name[42]) {
  int dirfd = fa_opendir(root, "approvers", owner, 0);
  SecKeyRef found = NULL;
  struct dirent *e;
  DIR *d;
  if (dirfd < 0) return NULL;
  d = fdopendir(dirfd);
  if (d == NULL) { close(dirfd); return NULL; }
  while (found == NULL && (e = readdir(d)) != NULL) {
    char line[FA_MAX_APPROVER], fp[64], who[42];
    struct stat st;
    long n = -1;
    int fd;
    if (!fa_approver_name(e->d_name, who)) continue;
    fd = openat(dirfd, e->d_name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) continue;
    /* One name only: a hard link is a second way to the same key. */
    if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_uid == owner && st.st_nlink == 1 &&
        (st.st_mode & (S_IWGRP | S_IWOTH)) == 0)
      n = fa_slurp(fd, line, sizeof line);
    close(fd);
    if (n <= 0) continue;
    found = fa_parse_key(line, (size_t)n, fp);
    if (found != NULL && want != NULL && strcmp(fp, want) != 0) { CFRelease(found); found = NULL; }
    if (found != NULL) memcpy(name, who, sizeof who);
  }
  closedir(d);
  return found;
}

/* ── The listener ──────────────────────────────────────────────────────── */

/* Whether a watcher holds its exclusive lock. A shared probe, so that two
 * sudos looking at once never take each other for a phone. */
static int fa_lock_held(int fd) {
  if (flock(fd, LOCK_SH | LOCK_NB) == 0) { (void)flock(fd, LOCK_UN); return 0; }
  return errno == EWOULDBLOCK;
}

/* listeners/UID.lock, held: its descriptor, else -1. It has to be the user's
 * own and closed to others: in a directory anybody writes, another account
 * could otherwise make this sudo wait for a phone that is not there. */
static int fa_listening(const char *root, uid_t owner, uid_t uid) {
  int dirfd = fa_opendir(root, "listeners", owner, 1), fd;
  char name[32];
  struct stat st;
  if (dirfd < 0) return -1;
  snprintf(name, sizeof name, "%u.lock", (unsigned)uid);
  fd = openat(dirfd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
  close(dirfd);
  if (fd < 0) return -1;
  if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_uid != uid ||
      (st.st_mode & (S_IRWXG | S_IRWXO)) != 0 || !fa_lock_held(fd)) {
    close(fd);
    return -1;
  }
  return fd;
}

/* ── Requests ──────────────────────────────────────────────────────────── */

/* What the command gets from sudo's environment that can change what it does
 * (kept by /etc/sudoers, or by sudo's own built-in list, which has PATH: the
 * command itself is looked up through it, and macOS sets no secure_path), and
 * SUDO_EDITOR, which `sudo -e` itself reads for the editor whose output it
 * then writes as root (sudo(8)). PATH stays last, so a long one is what is
 * cut. */
static const char *const fa_env_names[] = { "HOME", "EDITOR", "VISUAL", "SUDO_EDITOR", "PATH" };
#define FA_NENV 5

struct fa_facts {
  const char *host, *user, *tty, *cwd, *pane, *parent;
  const char *argv[FA_MAX_ARGS], *envname[FA_NENV], *env[FA_NENV];
  size_t arglen[FA_MAX_ARGS], envlen[FA_NENV];
  int argc, nenv, truncated;
  long pid;   /* sudo's own, from the kernel: where `watch` starts looking */
};

/* How much of s goes in when `left` bytes remain: never part of a character. */
static size_t fa_cut(const char *s, size_t len, size_t left, int *truncated) {
  if (len <= left) return len;
  while (left > 0 && (s[left] & 0xC0) == 0x80) left--;
  *truncated = 1;
  return left;
}

/* `--preserve-env=A,B` reads as `--preserve-env=A` by the time PAM runs: sudo's
 * parse_env_list (1.9.17p2, src/parse_args.c) splits it with strtok_r where it
 * stands. Between two arguments the gap that leaves shows; after the last one
 * it cannot, so there every spelling sudo accepts of the option counts. */
static int fa_may_be_cut(const char *arg) {
  const char *eq;
  size_t n;
  if (strncmp(arg, "--", 2) != 0 || (eq = strchr(arg + 2, '=')) == NULL) return 0;
  n = (size_t)(eq - (arg + 2));
  return n >= 10 && n <= 12 && strncmp(arg + 2, "preserve-env", n) == 0;
}

/* sudo's own command line, from the argv it was started with. 0 unless it is
 * whole. KERN_PROCARGS2 is not the source: read into ARG_MAX bytes it gives
 * the last ARG_MAX of the process's strings, so a padded environment pushed
 * the first arguments out and put its own text in their place (measured on
 * macOS 27.4, 2026-12-28). exec lays the strings end to end, and sudo never
 * reorders the array (getopt_long in "+" mode), so a gap means one was
 * changed. */
static int fa_read_argv(int argc, char *const *argv, struct fa_facts *f) {
  size_t total = 0;
  int i;
  if (argc < 1 || argv == NULL || argv[argc] != NULL) return 0;
  for (i = 0; i < argc; i++)
    if (argv[i] == NULL) return 0;
  for (i = 0; i + 1 < argc; i++)
    if (argv[i] + strlen(argv[i]) + 1 != argv[i + 1]) return 0;
  if (fa_may_be_cut(argv[argc - 1])) return 0;
  for (i = 0; i < argc; i++) {
    size_t len = strlen(argv[i]), take;
    if (f->argc == FA_MAX_ARGS) { f->truncated = 1; break; }
    take = fa_cut(argv[i], len, FA_MAX_ARG_BYTES - total, &f->truncated);
    f->argv[f->argc] = argv[i];
    f->arglen[f->argc++] = take;
    total += take;
    if (take < len) break;
  }
  return 1;
}

/* The variables of fa_env_names that are set, HOME only when it is not the
 * account's own. 0 when one is set twice: which of the two the command gets is
 * not this module's to guess. */
static int fa_read_env(char *const *envp, const char *home, struct fa_facts *f) {
  size_t total = 0;
  int k;
  if (envp == NULL) return 0;
  for (k = 0; k < FA_NENV; k++) {
    const char *name = fa_env_names[k], *value = NULL;
    size_t n = strlen(name), len, take;
    char *const *e;
    for (e = envp; *e != NULL; e++) {
      if (strncmp(*e, name, n) != 0 || (*e)[n] != '=') continue;
      if (value != NULL) return 0;
      value = *e + n + 1;
    }
    if (value == NULL || (strcmp(name, "HOME") == 0 && home != NULL && strcmp(value, home) == 0)) continue;
    len = strlen(value);
    take = fa_cut(value, len, FA_MAX_ARG_BYTES - total, &f->truncated);
    f->envname[f->nenv] = name;
    f->env[f->nenv] = value;
    f->envlen[f->nenv++] = take;
    total += take;
  }
  return 1;
}

/* The request: one line of JSON, the keys in the protocol's order. */
static long fa_build_request(char *out, size_t cap, const char *id, const char *nonce, time_t created,
                             time_t expires, uid_t uid, const struct fa_facts *f) {
  struct fa_buf b = { out, 0, cap, 0 };
  char num[256];   /* the head, with both random values, is 172 bytes */
  int i;
  snprintf(num, sizeof num, "{\"v\":1,\"id\":\"%s\",\"nonce\":\"%s\",\"created\":%lld,\"expires\":%lld,\"host\":",
           id, nonce, (long long)created, (long long)expires);
  fa_puts(&b, num);
  fa_json_string(&b, f->host, strlen(f->host));
  fa_puts(&b, ",\"user\":");
  fa_json_string(&b, f->user, strlen(f->user));
  snprintf(num, sizeof num, ",\"uid\":%u,\"pid\":%ld,\"service\":\"sudo\",\"tty\":", (unsigned)uid, f->pid);
  fa_puts(&b, num);
  fa_json_string(&b, f->tty, strlen(f->tty));
  fa_puts(&b, ",\"cwd\":");
  fa_json_string(&b, f->cwd, strlen(f->cwd));
  fa_puts(&b, ",\"argv\":[");
  for (i = 0; i < f->argc; i++) {
    if (i > 0) fa_puts(&b, ",");
    fa_json_string(&b, f->argv[i], f->arglen[i]);
  }
  fa_puts(&b, "],\"env\":{");
  for (i = 0; i < f->nenv; i++) {
    if (i > 0) fa_puts(&b, ",");
    fa_json_string(&b, f->envname[i], strlen(f->envname[i]));
    fa_puts(&b, ":");
    fa_json_string(&b, f->env[i], f->envlen[i]);
  }
  fa_puts(&b, f->truncated ? "},\"truncated\":true,\"pane\":" : "},\"pane\":");
  fa_json_string(&b, f->pane, strlen(f->pane));
  fa_puts(&b, ",\"parent\":");
  fa_json_string(&b, f->parent, strlen(f->parent));
  fa_puts(&b, "}\n");
  return b.over ? -1 : (long)b.len;
}

/* What the phone signs: the request's id and the hash of its exact bytes. */
static size_t fa_message(const char *id, const void *req, size_t n, char *out, size_t cap) {
  uint8_t d[CC_SHA256_DIGEST_LENGTH];
  char hex[2 * CC_SHA256_DIGEST_LENGTH + 1];
  int len;
  CC_SHA256(req, (CC_LONG)n, d);
  fa_hex(d, sizeof d, hex);
  len = snprintf(out, cap, "fleet-approve-v1\n%s\n%s\napprove\n", id, hex);
  return len > 0 && (size_t)len < cap ? (size_t)len : 0;
}

/* ── Responses ─────────────────────────────────────────────────────────── */

struct fa_response { char id[33], key[64], sig[256]; int approve; };

static void fa_ws(const char **p, const char *end) {
  while (*p < end && (**p == ' ' || **p == '\t' || **p == '\r')) (*p)++;
}

/* A JSON string of printable ASCII (every field is one), with the escapes a
 * serialiser may use on it: \/ (Swift's default), \\ and \". */
static int fa_json_read(const char **p, const char *end, char *out, size_t cap) {
  const char *s = *p;
  size_t len = 0;
  if (s >= end || *s != '"') return 0;
  for (s++; s < end; s++) {
    char c = *s;
    if (c == '"') { out[len] = '\0'; *p = s + 1; return 1; }
    if (c == '\\') {
      if (++s >= end || (*s != '/' && *s != '\\' && *s != '"')) return 0;
      c = *s;
    } else if ((unsigned char)c < 0x20 || (unsigned char)c > 0x7E) return 0;
    if (len + 1 >= cap) return 0;
    out[len++] = c;
  }
  return 0;
}

/* {"v":1,"id":..,"decision":"approve"|"deny","key":..,"sig":..}: one line, one
 * object, each key at most once, no other key and nothing after it. */
static int fa_parse_response(const char *buf, size_t n, struct fa_response *r) {
  static const char *const names[] = { "v", "id", "decision", "key", "sig" };
  const char *p = buf, *end;
  unsigned seen = 0;
  char name[16], decision[16];
  char *into[] = { NULL, r->id, decision, r->key, r->sig };
  const size_t room[] = { 0, sizeof r->id, sizeof decision, sizeof r->key, sizeof r->sig };
  memset(r, 0, sizeof *r);
  decision[0] = '\0';
  if (n > 0 && buf[n - 1] == '\n') n--;
  end = buf + n;
  fa_ws(&p, end);
  if (p >= end || *p++ != '{') return 0;
  for (;;) {
    unsigned i;
    fa_ws(&p, end);
    if (!fa_json_read(&p, end, name, sizeof name)) return 0;
    for (i = 0; i < 5 && strcmp(name, names[i]) != 0; i++) {}
    if (i == 5 || (seen & (1u << i))) return 0;
    seen |= 1u << i;
    fa_ws(&p, end);
    if (p >= end || *p++ != ':') return 0;
    fa_ws(&p, end);
    if (i == 0) {
      if (p >= end || *p++ != '1') return 0;
    } else if (!fa_json_read(&p, end, into[i], room[i])) return 0;
    fa_ws(&p, end);
    if (p >= end) return 0;
    if (*p == ',') { p++; continue; }
    if (*p++ != '}') return 0;
    break;
  }
  fa_ws(&p, end);
  if (p != end || (seen & 7u) != 7u || strlen(r->id) != 32 || strspn(r->id, "0123456789abcdef") != 32) return 0;
  if (strcmp(decision, "deny") == 0) return (seen & 16u) == 0;
  r->approve = strcmp(decision, "approve") == 0;
  return r->approve && (seen & 24u) == 24u;
}

/* The one judgement: is this response an enrolled phone's approval of this
 * request, in time. who gets the approver's name. */
static enum fa_result fa_decide(const char *root, uid_t owner, const char *id, const void *req, size_t reqlen,
                                time_t expires, time_t now, const char *rsp, size_t rsplen, char who[42]) {
  struct fa_response r;
  char msg[256];
  uint8_t sig[192];
  long siglen;
  size_t msglen;
  SecKeyRef key;
  CFDataRef mdata, sdata;
  Boolean ok = 0;

  who[0] = '\0';
  if (!fa_parse_response(rsp, rsplen, &r) || strcmp(r.id, id) != 0) return FA_BAD_RESPONSE;
  if (!r.approve) return FA_DENIED;
  siglen = fa_b64_decode(r.sig, strlen(r.sig), sig, sizeof sig);
  msglen = fa_message(id, req, reqlen, msg, sizeof msg);
  if (siglen <= 0 || msglen == 0) return FA_BAD_RESPONSE;
  key = fa_find_approver(root, owner, r.key, who);
  if (key == NULL) return FA_UNKNOWN_KEY;
  mdata = CFDataCreate(NULL, (const uint8_t *)msg, (CFIndex)msglen);
  sdata = CFDataCreate(NULL, sig, siglen);
  if (mdata != NULL && sdata != NULL)
    ok = SecKeyVerifySignature(key, kSecKeyAlgorithmECDSASignatureMessageX962SHA256, mdata, sdata, NULL);
  if (sdata != NULL) CFRelease(sdata);
  if (mdata != NULL) CFRelease(mdata);
  CFRelease(key);
  if (!ok) return FA_BAD_SIGNATURE;
  return now <= expires ? FA_APPROVED : FA_EXPIRED;
}

enum fa_read { FA_RSP_NONE, FA_RSP_READ, FA_RSP_STRANGERS, FA_RSP_BAD };

/* responses/name, only if it is the invoking user's own small regular file.
 * A stranger's is told apart: that one is removed and waited past, or any
 * account could end another's wait. */
static enum fa_read fa_read_response(int dirfd, const char *name, uid_t uid, char *out, size_t *len) {
  struct stat st;
  long n = -1;
  int fd;
  if (fstatat(dirfd, name, &st, AT_SYMLINK_NOFOLLOW) != 0) return errno == ENOENT ? FA_RSP_NONE : FA_RSP_BAD;
  if (st.st_uid != uid) return FA_RSP_STRANGERS;
  fd = openat(dirfd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
  if (fd < 0) return FA_RSP_BAD;
  if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_uid == uid && st.st_nlink == 1 &&
      st.st_size <= FA_MAX_RESPONSE)
    n = fa_slurp(fd, out, FA_MAX_RESPONSE);
  close(fd);
  if (n < 0) return FA_RSP_BAD;
  *len = (size_t)n;
  return FA_RSP_READ;
}

/* ── The wait ──────────────────────────────────────────────────────────── */

static const int fa_signals[] = { SIGINT, SIGQUIT, SIGHUP, SIGTERM };
#define FA_NSIGNALS 4

/* A queue that records the signals' delivery without changing what they do. */
static int fa_signal_queue(void) {
  struct kevent changes[FA_NSIGNALS];
  int kq = kqueue(), i;
  if (kq < 0) return -1;
  for (i = 0; i < FA_NSIGNALS; i++) EV_SET(&changes[i], fa_signals[i], EVFILT_SIGNAL, EV_ADD, 0, 0, NULL);
  if (kevent(kq, changes, FA_NSIGNALS, NULL, 0, NULL) != 0) { close(kq); return -1; }
  return kq;
}

/* Waits nsec (0 only looks); 1 when the person asked to stop. */
static int fa_pause(int kq, long nsec) {
  const struct timespec tick = { 0, nsec };
  struct kevent ev;
  sigset_t pending;
  int i;
  if (sigpending(&pending) == 0)
    for (i = 0; i < FA_NSIGNALS; i++)
      if (sigismember(&pending, fa_signals[i])) return 1;
  if (kq >= 0) return kevent(kq, NULL, 0, &ev, 1, &tick) > 0;
  (void)nanosleep(&tick, NULL);
  return 0;
}

/* Past the lifetime by the clock that nobody can set back. */
static int fa_late(const struct timespec *start, int lifetime) {
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  return now.tv_sec - start->tv_sec > lifetime + 1;
}

/* The user's requests still waiting; what a killed sudo left is removed. Every
 * account can fill responses/, so at most FA_SWEEP_MAX entries are looked at
 * and the wait can end between any two: -1 then, and why says how. */
static int fa_sweep(int dirfd, uid_t uid, time_t now, int kq, const struct timespec *start, int lifetime,
                    enum fa_result *why) {
  int copy = openat(dirfd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC), count = 0, seen = 0;
  struct dirent *e;
  DIR *d;
  if (copy < 0) return 0;
  d = fdopendir(copy);
  if (d == NULL) { close(copy); return 0; }
  while (seen < FA_SWEEP_MAX && (e = readdir(d)) != NULL) {
    struct stat st;
    size_t n = strlen(e->d_name);
    if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue;
    seen++;
    if (fa_pause(kq, 0)) { *why = FA_INTERRUPTED; count = -1; break; }
    if (fa_late(start, lifetime)) { *why = FA_EXPIRED; count = -1; break; }
    if (fstatat(dirfd, e->d_name, &st, AT_SYMLINK_NOFOLLOW) != 0) continue;
    if (now - st.st_mtime > FA_STALE || st.st_mtime - now > FA_STALE) {
      (void)unlinkat(dirfd, e->d_name, 0);
      continue;
    }
    if (st.st_uid == uid && e->d_name[0] != '.' && n > 4 && strcmp(e->d_name + n - 4, ".req") == 0) count++;
  }
  closedir(d);
  return count;
}

/* Root's own file, handed to the user to read: written under a dot name and
 * renamed, so a watcher never reads half of one. */
static int fa_write_request(int dirfd, const char *id, uid_t uid, const char *req, size_t n) {
  char tmp[48], name[48];
  int fd, ok;
  snprintf(tmp, sizeof tmp, ".%s.tmp", id);
  snprintf(name, sizeof name, "%s.req", id);
  fd = openat(dirfd, tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0400);
  if (fd < 0) return 0;
  ok = fchown(fd, uid, (gid_t)-1) == 0 && fchmod(fd, 0400) == 0 && write(fd, req, n) == (ssize_t)n;
  ok = close(fd) == 0 && ok;
  ok = ok && renameat(dirfd, tmp, dirfd, name) == 0;
  if (!ok) (void)unlinkat(dirfd, tmp, 0);
  return ok;
}

/* One line in the audit log: never the signature, and the command cut and
 * made harmless to read. */
static void fa_log(const char *id, uid_t uid, const char *result, const char *who, const struct fa_facts *f) {
  /* Never freed: syslog may keep the pointer after PAM unloads this module. */
  static char *ident;
  char cmd[FA_LOG_COMMAND + 1];
  size_t len = 0;
  int a;
  for (a = 0; a < f->argc; a++) {
    size_t i = 0;
    if (a > 0 && len < FA_LOG_COMMAND) cmd[len++] = ' ';
    while (i < f->arglen[a]) {
      uint32_t c = 0;
      size_t n = fa_utf8(f->argv[a] + i, f->arglen[a] - i, &c);
      const char *bytes = f->argv[a] + i;
      size_t take = n;
      if (n == 0 || fa_hidden(c)) { bytes = "?"; take = 1; }
      if (len + take > FA_LOG_COMMAND) { a = f->argc; break; }
      memcpy(cmd + len, bytes, take);
      len += take;
      i += n ? n : 1;
    }
    if (a >= f->argc) break;
  }
  cmd[len] = '\0';
  if (ident == NULL) ident = strdup("fleet-approve");
  openlog(ident, LOG_PID, LOG_AUTHPRIV);
  /* The words are in the message too: macOS's unified log keeps no ident. */
  syslog(LOG_NOTICE, "fleet-approve: id=%s uid=%u result=%s approver=%s command=%s",
         id, (unsigned)uid, result, who[0] ? who : "-", cmd);
  closelog();
}

/* Steps 2 and 3: an approver is enrolled and the user's phone is listening.
 * The listener's lock descriptor, or -1. Nothing is written or logged. */
static int fa_ready(const char *root, uid_t owner, uid_t uid) {
  char who[42];
  SecKeyRef key = fa_find_approver(root, owner, NULL, who);
  if (key == NULL) return -1;
  CFRelease(key);
  return fa_listening(root, owner, uid);
}

/* Steps 4 to 8: ask the listening phone, and wait. */
static enum fa_result fa_ask(const char *root, uid_t owner, uid_t uid, int lifetime, int lockfd,
                             const struct fa_facts *facts) {
  char id[33], nonce[65], reqname[48], rspname[48], who[42] = "";
  char *req = malloc(FA_REQUEST_CAP);
  char rsp[FA_MAX_RESPONSE];
  uint8_t random[32];
  struct timespec start;
  enum fa_result result = FA_ERROR;
  int reqdir = fa_opendir(root, "requests", owner, 0);
  int rspdir = fa_opendir(root, "responses", owner, 1);
  int kq = -1, pending;
  long reqlen;
  time_t created = time(NULL), expires = created + lifetime;

  arc4random_buf(random, 16);
  fa_hex(random, 16, id);
  arc4random_buf(random, 32);
  fa_hex(random, 32, nonce);
  snprintf(reqname, sizeof reqname, "%s.req", id);
  snprintf(rspname, sizeof rspname, "%s.rsp", id);

  if (req == NULL || reqdir < 0 || rspdir < 0) goto out;
  kq = fa_signal_queue();
  clock_gettime(CLOCK_MONOTONIC, &start);
  if (fa_sweep(rspdir, uid, created, kq, &start, lifetime, &result) < 0) goto log;
  pending = fa_sweep(reqdir, uid, created, kq, &start, lifetime, &result);
  if (pending < 0) goto log;
  if (pending >= FA_MAX_PENDING) { result = FA_TOO_MANY; goto log; }
  reqlen = fa_build_request(req, FA_REQUEST_CAP, id, nonce, created, expires, uid, facts);
  if (reqlen < 0) goto log;
  if (!fa_write_request(reqdir, id, uid, req, (size_t)reqlen)) goto log;

  for (;;) {
    size_t rsplen = 0;
    enum fa_read got;
    time_t now = time(NULL);
    /* The wall clock is the request's promise; the other one holds if the
     * clock is set back. */
    if (now > expires || fa_late(&start, lifetime)) { result = FA_EXPIRED; break; }
    got = fa_read_response(rspdir, rspname, uid, rsp, &rsplen);
    if (got == FA_RSP_READ) {
      result = fa_decide(root, owner, id, req, (size_t)reqlen, expires, time(NULL), rsp, rsplen, who);
      break;
    }
    if (got == FA_RSP_BAD) { result = FA_BAD_RESPONSE; break; }
    if (got == FA_RSP_STRANGERS) (void)unlinkat(rspdir, rspname, 0);
    if (!fa_lock_held(lockfd)) { result = FA_NO_LISTENER; break; }
    if (fa_pause(kq, FA_POLL_NS)) { result = FA_INTERRUPTED; break; }
  }
  /* Single use, whatever the answer: the next sudo has its own id and nonce. */
  (void)unlinkat(reqdir, reqname, 0);
  (void)unlinkat(rspdir, rspname, 0);
log:
  fa_log(id, uid, fa_result_name(result), who, facts);
out:
  if (kq >= 0) close(kq);
  if (rspdir >= 0) close(rspdir);
  if (reqdir >= 0) close(reqdir);
  free(req);
  return result;
}

/* ── What sudo knows about itself ──────────────────────────────────────── */

struct fa_self {
  char host[256], tty[64], cwd[PATH_MAX], pane[16], parent[64];
};

enum fa_gathered { FA_GATHERED, FA_UNREADABLE, FA_OTHER_NAME };

/* 0 when the command line, the environment, the directory or the parent cannot
 * be read whole: the phone is then not asked, rather than shown a guess. Read
 * or not, they are what the caller made them (docs/phone-approval.md). */
static enum fa_gathered fa_gather(struct fa_self *s, const char *host, const char *user, const char *home, struct fa_facts *f) {
  int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
  struct kinfo_proc kp;
  size_t kpn = sizeof kp;
  const char *pane = getenv("TMUX_PANE");
  char ***argv = _NSGetArgv(), ***envp = _NSGetEnviron();
  int *argc = _NSGetArgc();
  const char *name = getprogname();

  memset(f, 0, sizeof *f);
  /* sudo edits files instead of running a command when it goes by sudoedit,
   * and its command line need not show it: the name comes from the file that
   * was run, not from argv[0] (macOS 27.4, measured 2026-12-28). This is the
   * name sudo 1.9.17p2 itself tests (parse_args.c, getprogname()). */
  if (name == NULL || strcmp(name, "sudo") != 0) return FA_OTHER_NAME;
  if (argc == NULL || argv == NULL || envp == NULL || !fa_read_argv(*argc, *argv, f) ||
      !fa_read_env(*envp, home, f) || getcwd(s->cwd, sizeof s->cwd) == NULL ||
      proc_name(getppid(), s->parent, sizeof s->parent) <= 0) {
    f->argc = 0;
    return FA_UNREADABLE;
  }

  s->host[0] = '\0';
  if (host != NULL) snprintf(s->host, sizeof s->host, "%s", host);
  else if (gethostname(s->host, sizeof s->host - 1) == 0) s->host[strcspn(s->host, ".")] = '\0';

  s->tty[0] = '\0';
  if (sysctl(mib, 4, &kp, &kpn, NULL, 0) == 0 && kpn == sizeof kp && kp.kp_eproc.e_tdev != NODEV) {
    const char *dev = devname(kp.kp_eproc.e_tdev, S_IFCHR);
    if (dev != NULL) snprintf(s->tty, sizeof s->tty, "/dev/%s", dev);
  }

  s->pane[0] = '\0';
  if (pane != NULL && pane[0] == '%' && pane[1] != '\0' && strlen(pane) < sizeof s->pane &&
      strspn(pane + 1, "0123456789") == strlen(pane + 1))
    snprintf(s->pane, sizeof s->pane, "%s", pane);

  f->host = s->host;
  f->user = user;
  f->tty = s->tty;
  f->cwd = s->cwd;
  f->pane = s->pane;
  f->parent = s->parent;
  f->pid = (long)getpid();
  return FA_GATHERED;
}

/* timeout=<seconds> from the PAM line: digits, held to 10..120; anything else
 * is the default. */
static int fa_timeout(int argc, const char **argv) {
  int t = FA_TIMEOUT_DEFAULT, i;
  for (i = 0; i < argc; i++) {
    const char *s;
    long v;
    if (argv[i] == NULL || strncmp(argv[i], "timeout=", 8) != 0) continue;
    s = argv[i] + 8;
    if (*s == '\0' || strspn(s, "0123456789") != strlen(s)) { t = FA_TIMEOUT_DEFAULT; continue; }
    v = strtol(s, NULL, 10);
    t = v < FA_TIMEOUT_MIN ? FA_TIMEOUT_MIN : v > FA_TIMEOUT_MAX ? FA_TIMEOUT_MAX : (int)v;
  }
  return t;
}

/* host=<name> from the PAM line: the name the phone paired with. */
static const char *fa_host_option(int argc, const char **argv) {
  const char *host = NULL;
  int i;
  for (i = 0; i < argc; i++)
    if (argv[i] != NULL && strncmp(argv[i], "host=", 5) == 0 && argv[i][5] != '\0') host = argv[i] + 5;
  return host;
}

#define FA_EXPORT __attribute__((visibility("default")))

FA_EXPORT int pam_sm_authenticate(pam_handle_t *pamh, int flags, int argc, const char **argv) {
  void *libpam;
  pam_get_item_fn get_item;
  const void *service = NULL, *user = NULL;
  struct passwd pw, *found = NULL;
  char pwbuf[4096];
  struct fa_self self;
  struct fa_facts facts;
  uid_t uid = getuid();
  int lockfd, result = PAM_IGNORE;
  enum fa_gathered got;

  (void)flags;
  if (pamh == NULL) return PAM_IGNORE;   /* the load check calls it so */
  libpam = dlopen(LIBPAM_DYLIB, RTLD_NOW | RTLD_LOCAL);
  get_item = libpam ? (pam_get_item_fn)dlsym(libpam, "pam_get_item") : NULL;
  if (get_item == NULL || get_item(pamh, PAM_SERVICE, &service) != PAM_SUCCESS || service == NULL ||
      strcmp(service, "sudo") != 0) return PAM_IGNORE;
  /* The phone approves for the user who typed sudo, so where sudo asks for
   * somebody else's authentication (targetpw, rootpw) this stands aside. */
  if (getpwuid_r(uid, &pw, pwbuf, sizeof pwbuf, &found) != 0 || found == NULL ||
      get_item(pamh, PAM_USER, &user) != PAM_SUCCESS || user == NULL || strcmp(user, pw.pw_name) != 0)
    return PAM_IGNORE;

  lockfd = fa_ready(FA_ROOT, 0, uid);
  if (lockfd < 0) return PAM_IGNORE;
  got = fa_gather(&self, fa_host_option(argc, argv), pw.pw_name, pw.pw_dir, &facts);
  if (got != FA_GATHERED)
    fa_log("-", uid, fa_result_name(got == FA_OTHER_NAME ? FA_NOT_SUDO : FA_CANNOT_READ), "", &facts);
  else if (fa_ask(FA_ROOT, 0, uid, fa_timeout(argc, argv), lockfd, &facts) == FA_APPROVED) result = PAM_SUCCESS;
  close(lockfd);
  return result;
}

FA_EXPORT int pam_sm_setcred(pam_handle_t *pamh, int flags, int argc, const char **argv) {
  (void)pamh; (void)flags; (void)argc; (void)argv;
  return PAM_IGNORE;
}
