/**
 * @file src/platform/macos/ui_events.mm
 * @brief Pumps AppKit events on the main thread for macOS. See ui_events.h.
 *
 * Manual reference counting (no ARC): the autorelease pool drains the events created here.
 */

// platform includes
#import <AppKit/AppKit.h>

// local includes
#include "src/platform/macos/ui_events.h"

namespace platf::ui {

  void process_events() {
    if (![NSThread isMainThread]) {
      return;
    }
    @autoreleasepool {
      NSApplication *app = [NSApplication sharedApplication];
      NSEvent *event = [app nextEventMatchingMask:NSEventMaskAny
                                        untilDate:[NSDate distantPast]
                                           inMode:NSDefaultRunLoopMode
                                          dequeue:YES];
      if (event) {
        [app sendEvent:event];
      }
    }
  }

}  // namespace platf::ui
