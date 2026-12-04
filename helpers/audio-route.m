// audio-route: while the MacBook lid is closed (clamshell), point the default
// audio devices at the headset or the external display instead of whatever
// macOS picked.
//
//   input:  first Bluetooth input, else first USB input, else unchanged
//   output: first Bluetooth output, else first DisplayPort/HDMI output, else
//           unchanged (the system/alert output follows the same pick)
//
// Lid open: nothing is touched. A Mac without a lid (a desktop) never reports
// AppleClamshellState, which reads as "open", so this is a no-op there.
//
// Never fights the user: a route is applied once per (lid state, device set).
// A device picked by hand afterwards is kept until the device set or the lid
// state changes. Setting a default device needs no TCC permission; only
// reading audio SAMPLES does (microphone privacy), and this never opens a
// stream.
//
//   audio-route               resident agent (launchd)
//   audio-route --status      lid, devices, and the policy's picks; changes nothing
//   audio-route --apply-once  apply the policy once and exit
//   audio-route --self-test   policy cases, no CoreAudio calls; exit 0 on pass
//   audio-route --watch       the resident loop, logging each route it would
//                             apply without applying it

#import <AppKit/AppKit.h>
#include <CoreAudio/CoreAudio.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/pwr_mgt/IOPM.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

// ── The policy: a pure function over a device list ───────────────────────────

typedef struct {
  AudioObjectID id;
  char name[128];
  char uid[256];
  UInt32 transport;
  bool hasInput;   // input channels and allowed as the default input
  bool hasOutput;  // output channels and allowed as the default output
} ARDevice;

typedef struct {
  int input;   // index into the device list, -1 = leave unchanged
  int output;
} ARPick;

static bool isBluetooth(UInt32 t) {
  return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE;
}

static bool isDisplay(UInt32 t) {
  return t == kAudioDeviceTransportTypeDisplayPort || t == kAudioDeviceTransportTypeHDMI;
}

static int firstMatching(const ARDevice *devs, size_t n, bool output, bool (*match)(UInt32)) {
  for (size_t i = 0; i < n; i++) {
    bool capable = output ? devs[i].hasOutput : devs[i].hasInput;
    if (capable && match(devs[i].transport)) return (int)i;
  }
  return -1;
}

static bool isUSB(UInt32 t) { return t == kAudioDeviceTransportTypeUSB; }

// Built-in, virtual (Jump Desktop), aggregate and Continuity Camera devices
// are never chosen: no tier matches them. Measured on the personal Mac 2026-09-26:
// system_profiler calls the iPhone's "Sapphire Microphone" transport Unknown,
// CoreAudio reports it as ContinuityCaptureWireless.
static ARPick arPolicy(const ARDevice *devs, size_t n, bool lidClosed) {
  ARPick pick = { -1, -1 };
  if (!lidClosed) return pick;
  pick.input = firstMatching(devs, n, false, isBluetooth);
  if (pick.input < 0) pick.input = firstMatching(devs, n, false, isUSB);
  pick.output = firstMatching(devs, n, true, isBluetooth);
  if (pick.output < 0) pick.output = firstMatching(devs, n, true, isDisplay);
  return pick;
}

// ── Lid state ────────────────────────────────────────────────────────────────

static io_service_t rootDomain(void) {
  static io_service_t service = IO_OBJECT_NULL;
  if (service == IO_OBJECT_NULL)
    service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
  return service;
}

// Absent property (no lid) reads as open.
static bool lidClosed(void) {
  io_service_t root = rootDomain();
  if (root == IO_OBJECT_NULL) return false;
  CFTypeRef value = IORegistryEntryCreateCFProperty(root, CFSTR(kAppleClamshellStateKey), kCFAllocatorDefault, 0);
  bool closed = value && CFGetTypeID(value) == CFBooleanGetTypeID() && CFBooleanGetValue(value);
  if (value) CFRelease(value);
  return closed;
}

// ── CoreAudio ────────────────────────────────────────────────────────────────

static AudioObjectPropertyAddress addr(AudioObjectPropertySelector sel, AudioObjectPropertyScope scope) {
  AudioObjectPropertyAddress a = { sel, scope, kAudioObjectPropertyElementMain };
  return a;
}

static bool copyCString(AudioObjectID dev, AudioObjectPropertySelector sel, char *buf, size_t len) {
  AudioObjectPropertyAddress a = addr(sel, kAudioObjectPropertyScopeGlobal);
  CFStringRef s = NULL;
  UInt32 size = sizeof(s);
  buf[0] = '\0';
  if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &size, &s) != noErr || !s) return false;
  bool ok = CFStringGetCString(s, buf, (CFIndex)len, kCFStringEncodingUTF8);
  CFRelease(s);
  return ok;
}

static UInt32 u32Property(AudioObjectID dev, AudioObjectPropertySelector sel, AudioObjectPropertyScope scope) {
  AudioObjectPropertyAddress a = addr(sel, scope);
  UInt32 value = 0, size = sizeof(value);
  if (!AudioObjectHasProperty(dev, &a)) return 0;
  if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &size, &value) != noErr) return 0;
  return value;
}

static UInt32 channelCount(AudioObjectID dev, AudioObjectPropertyScope scope) {
  AudioObjectPropertyAddress a = addr(kAudioDevicePropertyStreamConfiguration, scope);
  UInt32 size = 0, channels = 0;
  if (AudioObjectGetPropertyDataSize(dev, &a, 0, NULL, &size) != noErr || size == 0) return 0;
  AudioBufferList *list = malloc(size);
  if (!list) return 0;
  if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &size, list) == noErr)
    for (UInt32 i = 0; i < list->mNumberBuffers; i++) channels += list->mBuffers[i].mNumberChannels;
  free(list);
  return channels;
}

// Returns a malloc'd list (caller frees) of visible devices, in HAL order.
static ARDevice *copyDevices(size_t *count) {
  AudioObjectPropertyAddress a = addr(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
  UInt32 size = 0;
  *count = 0;
  if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &size) != noErr) return NULL;
  size_t n = size / sizeof(AudioObjectID);
  AudioObjectID *ids = calloc(n ? n : 1, sizeof(AudioObjectID));
  ARDevice *devs = calloc(n ? n : 1, sizeof(ARDevice));
  if (!ids || !devs ||
      AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, ids) != noErr) {
    free(ids); free(devs);
    return NULL;
  }
  n = size / sizeof(AudioObjectID);
  size_t kept = 0;
  for (size_t i = 0; i < n; i++) {
    if (u32Property(ids[i], kAudioDevicePropertyIsHidden, kAudioObjectPropertyScopeGlobal)) continue;
    ARDevice *d = &devs[kept];
    d->id = ids[i];
    copyCString(ids[i], kAudioObjectPropertyName, d->name, sizeof(d->name));
    copyCString(ids[i], kAudioDevicePropertyDeviceUID, d->uid, sizeof(d->uid));
    d->transport = u32Property(ids[i], kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal);
    d->hasInput = channelCount(ids[i], kAudioObjectPropertyScopeInput) > 0 &&
        u32Property(ids[i], kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeInput);
    d->hasOutput = channelCount(ids[i], kAudioObjectPropertyScopeOutput) > 0 &&
        u32Property(ids[i], kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput);
    kept++;
  }
  free(ids);
  *count = kept;
  return devs;
}

static AudioObjectID getDefault(AudioObjectPropertySelector sel) {
  return (AudioObjectID)u32Property(kAudioObjectSystemObject, sel, kAudioObjectPropertyScopeGlobal);
}

static bool setDefault(AudioObjectPropertySelector sel, AudioObjectID dev) {
  AudioObjectPropertyAddress a = addr(sel, kAudioObjectPropertyScopeGlobal);
  return AudioObjectSetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, sizeof(dev), &dev) == noErr;
}

static const char *transportName(UInt32 t) {
  switch (t) {
    case kAudioDeviceTransportTypeBuiltIn: return "built-in";
    case kAudioDeviceTransportTypeBluetooth: return "bluetooth";
    case kAudioDeviceTransportTypeBluetoothLE: return "bluetooth-le";
    case kAudioDeviceTransportTypeUSB: return "usb";
    case kAudioDeviceTransportTypeDisplayPort: return "displayport";
    case kAudioDeviceTransportTypeHDMI: return "hdmi";
    case kAudioDeviceTransportTypeVirtual: return "virtual";
    case kAudioDeviceTransportTypeAggregate: return "aggregate";
    case kAudioDeviceTransportTypeAirPlay: return "airplay";
    case kAudioDeviceTransportTypeThunderbolt: return "thunderbolt";
    case kAudioDeviceTransportTypeAutoAggregate: return "aggregate";
    case kAudioDeviceTransportTypeContinuityCaptureWired: return "continuity";
    case kAudioDeviceTransportTypeContinuityCaptureWireless: return "continuity";
    case kAudioDeviceTransportTypeUnknown: return "unknown";
    default: return "other";
  }
}

static const char *nameOf(const ARDevice *devs, size_t n, AudioObjectID id) {
  for (size_t i = 0; i < n; i++) if (devs[i].id == id) return devs[i].name;
  return "?";
}

static void logLine(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void logLine(const char *fmt, ...) {
  char stamp[32];
  time_t now = time(NULL);
  strftime(stamp, sizeof(stamp), "%Y-%m-%dT%H:%M:%S%z", localtime(&now));
  fprintf(stderr, "%s audio-route: ", stamp);
  va_list ap;
  va_start(ap, fmt);
  vfprintf(stderr, fmt, ap);
  va_end(ap);
  fputc('\n', stderr);
}

// One device set, as a string: lid state plus each device's uid and in/out
// capability, sorted so HAL enumeration order cannot make it differ.
static int compareUID(const void *a, const void *b) {
  return strcmp(((const ARDevice *)a)->uid, ((const ARDevice *)b)->uid);
}

static NSString *signatureOf(const ARDevice *devs, size_t n, bool closed) {
  ARDevice *sorted = malloc((n ? n : 1) * sizeof(ARDevice));
  if (n) memcpy(sorted, devs, n * sizeof(ARDevice));
  qsort(sorted, n, sizeof(ARDevice), compareUID);
  NSMutableString *sig = [NSMutableString stringWithString:closed ? @"closed" : @"open"];
  for (size_t i = 0; i < n; i++)
    [sig appendFormat:@"|%s:%d%d", sorted[i].uid, sorted[i].hasInput, sorted[i].hasOutput];
  free(sorted);
  return sig;
}

// --watch runs the resident loop but only logs what it would set.
static bool dryRun = false;

// Only a device that differs from the current default is set, and each change
// is one stderr line.
static bool route(const char *label, AudioObjectPropertySelector sel,
                  const ARDevice *devs, size_t n, const ARDevice *d) {
  AudioObjectID cur = getDefault(sel);
  if (cur == d->id) return true;
  bool set = dryRun || setDefault(sel, d->id);
  logLine("%s %s -> %s (%s)%s", label, nameOf(devs, n, cur), d->name, transportName(d->transport),
          !set ? " FAILED" : dryRun ? " (dry run)" : "");
  return set;
}

// True when every set it attempted succeeded.
static bool applyPick(const ARDevice *devs, size_t n, ARPick pick) {
  bool ok = true;
  if (pick.input >= 0)
    ok = route("input", kAudioHardwarePropertyDefaultInputDevice, devs, n, &devs[pick.input]) && ok;
  if (pick.output >= 0) {
    const ARDevice *d = &devs[pick.output];
    ok = route("output", kAudioHardwarePropertyDefaultOutputDevice, devs, n, d) && ok;
    if (u32Property(d->id, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, kAudioObjectPropertyScopeOutput))
      ok = route("system output", kAudioHardwarePropertyDefaultSystemOutputDevice, devs, n, d) && ok;
  }
  return ok;
}

// ── CLI modes ────────────────────────────────────────────────────────────────

static int status(void) {
  bool closed = lidClosed();
  size_t n = 0;
  ARDevice *devs = copyDevices(&n);
  AudioObjectID in = getDefault(kAudioHardwarePropertyDefaultInputDevice);
  AudioObjectID out = getDefault(kAudioHardwarePropertyDefaultOutputDevice);
  AudioObjectID sys = getDefault(kAudioHardwarePropertyDefaultSystemOutputDevice);
  printf("lid: %s\n", closed ? "closed" : "open");
  printf("devices:\n");
  for (size_t i = 0; i < n; i++)
    printf("  %-28s %-12s %-3s %-3s uid=%s\n", devs[i].name, transportName(devs[i].transport),
           devs[i].hasInput ? "in" : "-", devs[i].hasOutput ? "out" : "-", devs[i].uid);
  printf("current: input=%s output=%s system=%s\n", nameOf(devs, n, in), nameOf(devs, n, out), nameOf(devs, n, sys));
  ARPick pick = arPolicy(devs, n, closed);
  printf("policy: input=%s output=%s\n",
         pick.input >= 0 ? devs[pick.input].name : "(unchanged)",
         pick.output >= 0 ? devs[pick.output].name : "(unchanged)");
  free(devs);
  return 0;
}

static int applyOnce(void) {
  size_t n = 0;
  ARDevice *devs = copyDevices(&n);
  bool ok = applyPick(devs, n, arPolicy(devs, n, lidClosed()));
  free(devs);
  return ok ? 0 : 1;
}

static ARDevice dev(const char *name, UInt32 transport, bool in, bool out) {
  static AudioObjectID next = 100;
  ARDevice d = { .id = next++, .transport = transport, .hasInput = in, .hasOutput = out };
  snprintf(d.name, sizeof(d.name), "%s", name);
  snprintf(d.uid, sizeof(d.uid), "uid-%s", name);
  return d;
}

static int selfTest(void) {
  int failures = 0;
#define EXPECT(label, devs, n, closed, wantIn, wantOut) do { \
    ARPick p = arPolicy(devs, n, closed); \
    bool pass = p.input == (wantIn) && p.output == (wantOut); \
    printf("%s  %s (got in=%d out=%d)\n", pass ? "PASS" : "FAIL", label, p.input, p.output); \
    if (!pass) failures++; \
  } while (0)

  // The personal Mac set measured 2026-09-26, AirPods first so the indices read
  // plainly: 0 AirPods, 1 SAMSUNG, 2 Lenovo, 3/4 built-in, 5 Continuity, 6/7 virtual.
  ARDevice full[] = {
    dev("AirPods Pro", kAudioDeviceTransportTypeBluetooth, true, true),
    dev("SAMSUNG", kAudioDeviceTransportTypeDisplayPort, false, true),
    dev("Lenovo FHD Webcam Audio", kAudioDeviceTransportTypeUSB, true, false),
    dev("MacBook Pro Microphone", kAudioDeviceTransportTypeBuiltIn, true, false),
    dev("MacBook Pro Speakers", kAudioDeviceTransportTypeBuiltIn, false, true),
    dev("Sapphire Microphone", kAudioDeviceTransportTypeContinuityCaptureWireless, true, false),
    dev("Jump Desktop Audio", kAudioDeviceTransportTypeVirtual, true, true),
    dev("Jump Desktop Microphone", kAudioDeviceTransportTypeVirtual, true, true),
  };
  size_t nfull = sizeof(full) / sizeof(full[0]);
  EXPECT("bluetooth present -> bluetooth for both", full, nfull, true, 0, 0);
  EXPECT("lid open -> unchanged", full, nfull, false, -1, -1);

  // Same set without the AirPods: USB in, DisplayPort out.
  EXPECT("no bluetooth -> usb in, displayport out", full + 1, nfull - 1, true, 1, 0);

  // Only never-chosen devices: built-in, Continuity, virtual.
  EXPECT("built-in/continuity/virtual only -> unchanged", full + 3, nfull - 3, true, -1, -1);
  EXPECT("empty list -> unchanged", full, 0, true, -1, -1);

  // Virtual listed first must not win over a later USB/HDMI device.
  ARDevice order[] = {
    dev("Jump Desktop Audio", kAudioDeviceTransportTypeVirtual, true, true),
    dev("TV", kAudioDeviceTransportTypeHDMI, false, true),
    dev("USB mic", kAudioDeviceTransportTypeUSB, true, false),
  };
  EXPECT("virtual first -> usb in, hdmi out", order, 3, true, 2, 1);

  // An output-only Bluetooth device (A2DP-only speaker) takes output; input
  // falls to USB; a BLE headset counts as Bluetooth.
  ARDevice mixed[] = {
    dev("USB mic", kAudioDeviceTransportTypeUSB, true, false),
    dev("Speaker", kAudioDeviceTransportTypeBluetooth, false, true),
    dev("Display", kAudioDeviceTransportTypeDisplayPort, false, true),
  };
  EXPECT("bt output-only -> usb in, bt out", mixed, 3, true, 0, 1);
  ARDevice ble[] = { dev("LE headset", kAudioDeviceTransportTypeBluetoothLE, true, true) };
  EXPECT("bluetooth le counts as bluetooth", ble, 1, true, 0, 0);

  // The signature ignores HAL order but sees lid and capability changes.
  ARDevice swapped[] = { full[1], full[0] };
  bool sigOrder = [signatureOf(full, 2, true) isEqualToString:signatureOf(swapped, 2, true)];
  bool sigLid = ![signatureOf(full, 2, true) isEqualToString:signatureOf(full, 2, false)];
  ARDevice lost = full[0]; lost.hasInput = false;
  ARDevice changed[] = { lost, full[1] };
  bool sigCap = ![signatureOf(full, 2, true) isEqualToString:signatureOf(changed, 2, true)];
  printf("%s  signature: order-independent, lid- and capability-sensitive\n",
         sigOrder && sigLid && sigCap ? "PASS" : "FAIL");
  if (!(sigOrder && sigLid && sigCap)) failures++;

  printf("%d failure(s)\n", failures);
  return failures ? 1 : 0;
#undef EXPECT
}

// ── Resident agent ───────────────────────────────────────────────────────────

@interface AudioRouter : NSObject
@property(nonatomic, copy) NSString *routedSignature;  // last set a route was applied for
@property(nonatomic) NSUInteger generation;            // debounce token
@property(nonatomic) int retries;
- (void)schedule:(double)delay;
@end

static void lidChanged(void *refcon, io_service_t service, natural_t type, void *argument) {
  (void)service; (void)argument;
  if (type == kIOPMMessageClamshellStateChange) [(__bridge AudioRouter *)refcon schedule:1.0];
}

@implementation AudioRouter

// Device arrivals come in bursts (a Bluetooth headset registers output, then
// input), so every trigger waits a second and only the last one evaluates.
- (void)schedule:(double)delay {
  NSUInteger token = ++self.generation;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    if (token == self.generation) [self evaluate];
  });
}

- (void)evaluate {
  bool closed = lidClosed();
  size_t n = 0;
  ARDevice *devs = copyDevices(&n);
  NSString *sig = signatureOf(devs, n, closed);
  if ([sig isEqualToString:self.routedSignature]) { free(devs); return; }
  bool ok = applyPick(devs, n, arPolicy(devs, n, closed));
  free(devs);
  if (ok) {
    self.routedSignature = sig;
    self.retries = 0;
  } else if (self.retries++ < 3) {
    // A device that has just appeared can refuse to become the default for a
    // moment; retry the same set a few times rather than waiting for the next
    // change that may never come.
    [self schedule:3.0];
  }
}

- (void)start {
  __weak AudioRouter *weakSelf = self;
  AudioObjectPropertyAddress devices = addr(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
  OSStatus st = AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &devices, dispatch_get_main_queue(),
      ^(UInt32 count, const AudioObjectPropertyAddress *addresses) {
        (void)count; (void)addresses;
        [weakSelf schedule:1.0];
      });
  if (st != noErr) logLine("device listener failed: %d", (int)st);

  // The root domain posts kIOPMMessageClamshellStateChange to general-interest
  // clients on every lid transition.
  IONotificationPortRef port = IONotificationPortCreate(kIOMainPortDefault);
  IONotificationPortSetDispatchQueue(port, dispatch_get_main_queue());
  io_object_t note = IO_OBJECT_NULL;
  kern_return_t kr = rootDomain() == IO_OBJECT_NULL ? KERN_FAILURE
      : IOServiceAddInterestNotification(port, rootDomain(), kIOGeneralInterest, lidChanged,
                                         (__bridge void *)self, &note);
  if (kr != KERN_SUCCESS) logLine("lid notification unavailable: 0x%x", kr);

  [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidWakeNotification
      object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification * __unused note) {
        [weakSelf schedule:2.0];
      }];
  // Closing the lid with a display attached also removes the built-in screen;
  // a second signal in case the IOKit message is ever missed.
  [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidChangeScreenParametersNotification
      object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification * __unused note) {
        [weakSelf schedule:1.0];
      }];

  logLine("started%s, lid %s", dryRun ? " (dry run)" : "", lidClosed() ? "closed" : "open");
  [self schedule:0.0];
}

@end

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc == 2 && strcmp(argv[1], "--status") == 0) return status();
    if (argc == 2 && strcmp(argv[1], "--apply-once") == 0) return applyOnce();
    if (argc == 2 && strcmp(argv[1], "--self-test") == 0) return selfTest();
    dryRun = argc == 2 && strcmp(argv[1], "--watch") == 0;
    if (argc != 1 && !dryRun) {
      fprintf(stderr, "usage: audio-route [--status | --apply-once | --self-test | --watch]\n");
      return 2;
    }
    setvbuf(stderr, NULL, _IOLBF, 0);
    NSApplication.sharedApplication.activationPolicy = NSApplicationActivationPolicyAccessory;
    AudioRouter *router = [AudioRouter new];
    [router start];
    [NSApplication.sharedApplication run];
  }
  return 0;
}
