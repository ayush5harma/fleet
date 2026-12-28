/*
 * Everything helpers/pam_fleet_approve.m reads from somebody else's bytes, fed
 * mangled ones, for a build with AddressSanitizer and UBSan (fuzz.sh). Each
 * input stands in a heap block of exactly its own size, so that a read one
 * byte past it is reported. The generator is seeded, so a failure repeats.
 *
 *   fuzz ROOT PUBKEY_LINE SEED ROUNDS
 *
 * ROOT has approvers/ with that key, for the judgement's own path.
 */
#include <stdarg.h>
#include <stdio.h>
#include <syslog.h>

/* The log line is formatted, as syslog would, and dropped. */
static void fuzz_syslog(int priority, const char *format, ...) {
  char line[2048];
  va_list ap;
  (void)priority;
  va_start(ap, format);
  vsnprintf(line, sizeof line, format, ap);
  va_end(ap);
}
#define syslog fuzz_syslog
#define openlog(ident, option, facility) ((void)(ident))
#define closelog() ((void)0)
#include "../../helpers/pam_fleet_approve.m"

static uint64_t state;
static size_t pick(size_t n) {
  state ^= state << 13;
  state ^= state >> 7;
  state ^= state << 17;
  return n ? (size_t)(state % n) : 0;
}

/* Bytes that mean something to one of the parsers. */
static char odd_byte(void) {
  static const char set[] = "\"\\{}[]:,= \n\t/+-._%0123456789abAZ\0\x7f\x80\xbf\xc2\xc3\xe2\xed\xf0\xf4\xff";
  return pick(4) == 0 ? (char)pick(256) : set[pick(sizeof set - 1)];
}

/* seed, mangled a few times, in a block of exactly *n bytes. */
static char *mangle(const char *seed, size_t len, size_t *n) {
  static char work[20000];
  size_t times = pick(6), t;
  char *out;
  if (len > sizeof work) len = sizeof work;
  memcpy(work, seed, len);
  for (t = 0; t < times; t++) {
    size_t at = pick(len + 1);
    switch (pick(5)) {
      case 0: len = at; break;                                   /* cut off */
      case 1: if (at < len) work[at] = odd_byte(); break;        /* one byte */
      case 2:                                                    /* put in */
        if (len + 1 < sizeof work) { memmove(work + at + 1, work + at, len - at); work[at] = odd_byte(); len++; }
        break;
      case 3:                                                    /* taken out */
        if (at < len) { memmove(work + at, work + at + 1, len - at - 1); len--; }
        break;
      default:                                                   /* said twice */
        if (len > 0 && at < len) {
          size_t take = 1 + pick(pick(2) ? len - at : (len - at < 8 ? len - at : 8));
          if (len + take < sizeof work) { memmove(work + at + take, work + at, len - at); len += take; }
        }
    }
  }
  out = malloc(len ? len : 1);
  memcpy(out, work, len);
  *n = len;
  return out;
}

static char *mangle_string(const char *seed) {
  size_t n;
  char *bytes = mangle(seed, strlen(seed), &n), *s = malloc(n + 1);
  memcpy(s, bytes, n);
  s[n] = '\0';
  free(bytes);
  return s;
}

/* An argv laid out as exec lays one, in one block; sometimes one string is cut
 * where it stands, or grows past every cap. */
static void command_line(void) {
  static const char *const words[] = { "sudo", "visudo", "--preserve-env=HOME,PATH", "--preserve-e=A", "-s", "",
                                       "a b", "\x1b[2J", "\xf3\xa0\x81\x81", "\xff\xfe", "--x=y", "é日本" };
  char *argv[96], *block, *at;
  struct fa_facts f;
  static char request[FA_REQUEST_CAP];
  int argc = 1 + (int)pick(pick(4) == 0 ? 90 : 6), i;
  size_t total = 0, len[96], cap;
  char *word[96];
  for (i = 0; i < argc; i++) {
    if (pick(40) == 0) {
      size_t big = 3000 + pick(3000);
      word[i] = malloc(big + 1);
      memset(word[i], pick(2) ? 'x' : '\x01', big);
      word[i][big] = '\0';
    } else word[i] = mangle_string(words[pick(sizeof words / sizeof words[0])]);
    len[i] = strlen(word[i]) + 1;
    total += len[i];
  }
  at = block = malloc(total);
  for (i = 0; i < argc; i++) { memcpy(at, word[i], len[i]); argv[i] = at; at += len[i]; free(word[i]); }
  argv[argc] = NULL;
  if (pick(5) == 0) { i = (int)pick((size_t)argc); if (argv[i][0] != '\0') argv[i][pick(strlen(argv[i]))] = '\0'; }

  memset(&f, 0, sizeof f);
  if (fa_read_argv(argc, argv, &f)) {
    char *env[8];
    static const char *const vars[] = { "HOME=/h", "EDITOR=vi", "VISUAL=", "SUDO_EDITOR=ed", "PATH=/usr/bin:\xc2\xad", "LANG=C",
                                        "HOMEX=1", "PATH" };
    int e, envs = (int)pick(7);
    for (e = 0; e < envs; e++) env[e] = mangle_string(vars[pick(sizeof vars / sizeof vars[0])]);
    env[envs] = NULL;
    if (fa_read_env(env, pick(2) ? "/h" : NULL, &f)) {
      f.host = f.user = f.tty = f.cwd = f.pane = f.parent = words[pick(sizeof words / sizeof words[0])];
      cap = pick(3) ? sizeof request : 1 + pick(600);
      {
        char *out = malloc(cap);
        long n = fa_build_request(out, cap, "0123456789abcdef0123456789abcdef", "00", 1, 2, 3, &f);
        if (n >= (long)cap) abort();
        free(out);
      }
      fa_log("-", 0, "probe", "", &f);
    }
    for (e = 0; e < envs; e++) free(env[e]);
  }
  free(block);
}

int main(int argc, char **argv) {
  static const char id[] = "0123456789abcdef0123456789abcdef", base64[] = "MEUCIQDabc+/def==";
  static const char text[] = "a \"q\" \\ \xc2\xad\xf3\xa0\x81\x81 \xe2\x80\xae é";
  char good[512], line[512];
  long rounds, round, parsed = 0;
  if (argc != 5) return 2;
  snprintf(good, sizeof good,
           "{\"v\":1,\"id\":\"%s\",\"decision\":\"approve\",\"key\":\"SHA256:%043d\",\"sig\":\"MEUCIQD\\/abc+def=\"}\n",
           id, 0);
  snprintf(line, sizeof line, "%s comment", argv[2]);
  state = strtoull(argv[3], NULL, 10) | 1;
  rounds = atol(argv[4]);
  for (round = 0; round < rounds; round++) {
    size_t n, cap;
    char *in = mangle(good, strlen(good), &n);
    struct fa_response r;
    char who[42];
    parsed += fa_parse_response(in, n, &r);
    if (round % 8 == 0)
      (void)fa_decide(argv[1], getuid(), id, "request\n", 8, 2000000000, 1, in, n, who);
    free(in);

    in = mangle(line, strlen(line), &n);
    {
      char fp[64];
      SecKeyRef key = fa_parse_key(in, n, fp);
      if (key != NULL) CFRelease(key);
    }
    free(in);

    in = mangle(base64, strlen(base64), &n);
    cap = pick(32);
    {
      uint8_t *out = malloc(cap ? cap : 1);
      if (fa_b64_decode(in, n, out, cap) > (long)cap) abort();
      free(out);
    }
    free(in);

    in = mangle(text, strlen(text), &n);
    cap = 1 + pick(64);
    {
      struct fa_buf b = { malloc(cap), 0, cap, 0 };
      fa_json_string(&b, in, n);
      if (b.len >= cap) abort();
      free(b.p);
    }
    free(in);

    {
      char *name = mangle_string("my-phone.pub"), *option = mangle_string(pick(2) ? "timeout=30" : "host=testhost");
      char out[42];
      const char *options[1] = { option };
      (void)fa_approver_name(name, out);
      (void)fa_timeout(1, options);
      (void)fa_host_option(1, options);
      free(name);
      free(option);
    }
    command_line();
  }
  /* A run that never gets past the first byte proves little. */
  printf("rounds=%ld parsed=%ld\n", rounds, parsed);
  return parsed > 0 ? 0 : 1;
}
