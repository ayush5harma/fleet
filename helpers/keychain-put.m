/*
 * keychain-put: add ONE generic-password Keychain item whose password data
 * arrives on STDIN. Built by overlays/default.nix, used by
 * claude_auth_restore (scripts/lib/claude-auth.sh), tested by
 * test/claude-token/run-all.sh.
 *
 *   keychain-put -s <service> -a <account> [-k <keychain file>] < secret
 *
 * Why it exists. `security -i` reads one command line into a fixed buffer:
 * measured 2026-10-26 on macOS 27.2, a line of 2,148 bytes was read whole
 * and every line from 4,196 bytes up (2 KB of password as hex) was cut, the
 * rest read as the next input. A Claude Code login item carries the MCP
 * OAuth grants beside claudeAiOauth, so it is several KB. `security
 * add-generic-password -X` takes it in argv instead, where every process of
 * the user (and root) can read it. This takes the bytes on stdin, as they
 * are (no newline stripped), up to 1 MiB.
 *
 * What it promises:
 *   - Never overwrites. An item for <service> under ANY account in the
 *     target keychain (or the search list when -k is absent) is exit 3 and
 *     nothing is written. The check reads attributes only, never the
 *     password, so it raises no consent prompt.
 *   - The item's access list trusts /usr/bin/security and this helper, the
 *     two programs that read or write it here, as an item `security
 *     add-generic-password` creates trusts `security`.
 *   - It prints no secret, and writes nothing but the one item.
 * Exit: 0 added, 3 exists (nothing written), 2 usage or empty input,
 * 1 any other failure (nothing written).
 *
 * The SecKeychain* calls are the legacy file-keychain API, deprecated since
 * macOS 10.10 but still the only one that takes a keychain FILE (the tests'
 * scratch keychain) together with an initial access list.
 */
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <string.h>
#include <unistd.h>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static const NSUInteger kMaxSecret = 1u << 20;

static int usage(void) {
  fprintf(stderr, "usage: keychain-put -s <service> -a <account> [-k <keychain file>] < secret\n");
  return 2;
}

int main(int argc, char **argv) {
  @autoreleasepool {
    const char *svc = NULL, *acct = NULL, *kcpath = NULL;
    int c;
    while ((c = getopt(argc, argv, "s:a:k:")) != -1) {
      switch (c) {
        case 's': svc = optarg; break;
        case 'a': acct = optarg; break;
        case 'k': kcpath = optarg; break;
        default: return usage();
      }
    }
    if (!svc || !acct || !*svc || !*acct || optind != argc) return usage();

    NSData *secret = [[NSFileHandle fileHandleWithStandardInput] readDataUpToLength:kMaxSecret + 1 error:nil];
    if (secret.length == 0) { fprintf(stderr, "keychain-put: nothing on stdin\n"); return 2; }
    if (secret.length > kMaxSecret) { fprintf(stderr, "keychain-put: more than 1 MiB on stdin\n"); return 2; }

    SecKeychainRef kc = NULL;
    OSStatus st;
    if (kcpath) {
      st = SecKeychainOpen(kcpath, &kc);
      if (st != errSecSuccess || !kc) { fprintf(stderr, "keychain-put: cannot open the keychain (%d)\n", (int)st); return 1; }
    }

    SecKeychainItemRef existing = NULL;
    st = SecKeychainFindGenericPassword(kc, (UInt32)strlen(svc), svc, 0, NULL, NULL, NULL, &existing);
    if (st == errSecSuccess) {
      if (existing) CFRelease(existing);
      if (kc) CFRelease(kc);
      fprintf(stderr, "keychain-put: an item for this service already exists; nothing written\n");
      return 3;
    }
    if (st != errSecItemNotFound) {
      if (kc) CFRelease(kc);
      fprintf(stderr, "keychain-put: cannot search the keychain (%d)\n", (int)st);
      return 1;
    }

    SecTrustedApplicationRef me = NULL, tool = NULL;
    SecAccessRef access = NULL;
    if (SecTrustedApplicationCreateFromPath(NULL, &me) != errSecSuccess
        || SecTrustedApplicationCreateFromPath("/usr/bin/security", &tool) != errSecSuccess) {
      if (kc) CFRelease(kc);
      fprintf(stderr, "keychain-put: cannot build the access list\n");
      return 1;
    }
    NSArray *trusted = @[ (__bridge id)me, (__bridge id)tool ];
    NSString *label = [NSString stringWithUTF8String:svc];
    st = SecAccessCreate((__bridge CFStringRef)label, (__bridge CFArrayRef)trusted, &access);
    CFRelease(me); CFRelease(tool);
    if (st != errSecSuccess || !access) {
      if (kc) CFRelease(kc);
      fprintf(stderr, "keychain-put: cannot build the access list (%d)\n", (int)st);
      return 1;
    }

    SecKeychainAttribute attrs[] = {
      { kSecServiceItemAttr, (UInt32)strlen(svc), (void *)svc },
      { kSecAccountItemAttr, (UInt32)strlen(acct), (void *)acct },
      { kSecLabelItemAttr, (UInt32)strlen(svc), (void *)svc },
    };
    SecKeychainAttributeList list = { 3, attrs };
    SecKeychainItemRef item = NULL;
    st = SecKeychainItemCreateFromContent(kSecGenericPasswordItemClass, &list,
                                          (UInt32)secret.length, secret.bytes, kc, access, &item);
    CFRelease(access);
    if (kc) CFRelease(kc);
    if (st != errSecSuccess) {
      fprintf(stderr, "keychain-put: the Keychain refused the item (%d)\n", (int)st);
      return 1;
    }
    if (item) CFRelease(item);
    return 0;
  }
}
