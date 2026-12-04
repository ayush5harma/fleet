// display-more-space: put the built-in display on "More Space", the largest
// HiDPI (Retina-scaled) mode it offers, the rightmost choice in System
// Settings > Displays. Measured on the work Mac's built-in panel 2026-10-26:
// the pane's More Space is 1680x1050 points over 3360x2100 pixels, and
// CGDisplayCopyAllDisplayModes lists the scaled modes only when asked for the
// "duplicate low resolution" modes. Exits 0 without a change when the mode is
// already current or there is no built-in display (a closed lid, a desktop).
// --dry-run prints the choice and changes nothing.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

static CGDirectDisplayID builtinDisplay(void) {
  CGDirectDisplayID ids[16];
  uint32_t count = 0;
  if (CGGetOnlineDisplayList(16, ids, &count) != kCGErrorSuccess) return kCGNullDirectDisplay;
  for (uint32_t i = 0; i < count; i++)
    if (CGDisplayIsBuiltin(ids[i])) return ids[i];
  return kCGNullDirectDisplay;
}

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    BOOL dryRun = argc == 2 && strcmp(argv[1], "--dry-run") == 0;
    CGDirectDisplayID display = builtinDisplay();
    if (display == kCGNullDirectDisplay) {
      printf("display-more-space: no built-in display online; nothing to do\n");
      return 0;
    }
    NSDictionary *options = @{(__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES};
    NSArray *modes = CFBridgingRelease(CGDisplayCopyAllDisplayModes(display, (__bridge CFDictionaryRef)options));
    CGDisplayModeRef best = NULL;
    for (id object in modes) {
      CGDisplayModeRef mode = (__bridge CGDisplayModeRef)object;
      size_t width = CGDisplayModeGetWidth(mode);
      if (CGDisplayModeGetPixelWidth(mode) <= width || !CGDisplayModeIsUsableForDesktopGUI(mode)) continue;
      if (!best || width > CGDisplayModeGetWidth(best)
          || (width == CGDisplayModeGetWidth(best)
              && CGDisplayModeGetRefreshRate(mode) > CGDisplayModeGetRefreshRate(best)))
        best = mode;
    }
    if (!best) {
      printf("display-more-space: the built-in display lists no HiDPI mode; left as it is\n");
      return 0;
    }
    CGDisplayModeRef current = CGDisplayCopyDisplayMode(display);
    BOOL already = current && CGDisplayModeGetWidth(current) == CGDisplayModeGetWidth(best)
        && CGDisplayModeGetHeight(current) == CGDisplayModeGetHeight(best)
        && CGDisplayModeGetPixelWidth(current) == CGDisplayModeGetPixelWidth(best);
    if (current) CGDisplayModeRelease(current);
    printf("display-more-space: More Space is %zux%zu (%zux%zu pixels)%s\n",
           CGDisplayModeGetWidth(best), CGDisplayModeGetHeight(best),
           CGDisplayModeGetPixelWidth(best), CGDisplayModeGetPixelHeight(best),
           already ? ", already current" : "");
    if (already || dryRun) return 0;
    CGDisplayConfigRef config;
    if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) return 1;
    CGConfigureDisplayWithDisplayMode(config, display, best, NULL);
    // Permanently: written to the WindowServer's display preferences, so the
    // mode survives a logout and a restart like a choice made in the pane.
    if (CGCompleteDisplayConfiguration(config, kCGConfigurePermanently) != kCGErrorSuccess) {
      fprintf(stderr, "display-more-space: the display configuration was refused\n");
      return 1;
    }
    printf("display-more-space: switched\n");
    return 0;
  }
}
