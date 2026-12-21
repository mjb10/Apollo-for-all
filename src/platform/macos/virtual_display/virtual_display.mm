/**
 * @file src/platform/macos/virtual_display/virtual_display.mm
 * @brief macOS virtual display built on the private CGVirtualDisplay class of CoreGraphics.
 *
 * Everything private is looked up at runtime with NSClassFromString and checked before use, so a missing
 * class or selector only disables the feature. Calls into the private API are wrapped in @try/@catch.
 * Manual reference counting (no ARC): every object created here is released by the code that owns it.
 */

// standard includes
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <optional>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

// local includes
#include "src/logging.h"
#include "src/platform/macos/power.h"
#include "src/platform/macos/ui_events.h"
#include "src/platform/macos/virtual_display/virtual_display.h"

// platform includes
#import <AppKit/AppKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <sys/sysctl.h>

// Private CoreGraphics interfaces. They are only declared here; the classes are obtained with NSClassFromString.
@interface CGVirtualDisplayMode: NSObject
- (instancetype)initWithWidth:(unsigned int)w height:(unsigned int)h refreshRate:(double)r;
- (instancetype)initWithWidth:(unsigned int)w height:(unsigned int)h refreshRate:(double)r transferFunction:(unsigned int)transferFunction;
@end

@interface CGVirtualDisplaySettings: NSObject
@property(nonatomic) unsigned int hiDPI;
@property(nonatomic, retain) NSArray *modes;
@end

@interface CGVirtualDisplayDescriptor: NSObject
@property(nonatomic, retain) NSString *name;
@property(nonatomic) unsigned int vendorID, productID, serialNum, maxPixelsWide, maxPixelsHigh;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@property(nonatomic, retain) dispatch_queue_t queue;
@property(nonatomic, copy) void (^terminationHandler)(id, id);
@end

@interface CGVirtualDisplay: NSObject
@property(nonatomic, readonly) unsigned int displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)d;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)s;
@end

namespace platf::vdisplay {

  namespace {
    using namespace std::chrono_literals;

    constexpr std::uint32_t apollo_vendor_id = 0x060F;  ///< "APO" in EDID.
    constexpr std::uint32_t apollo_product_id = 0x0001;
    constexpr std::uint32_t max_displays = 64;
    constexpr std::uint32_t hdr_transfer_function = 1;  ///< transferFunction of CGVirtualDisplayMode that gives HDR headroom (undocumented).
    constexpr auto follow_interval = 250ms;  ///< How often the lid and the displays are checked while an app is followed.
    constexpr auto lid_grace = 5min;  ///< Keeps the virtual display this long after the last client with the lid closed, so a client can come back before the Mac sleeps.
    constexpr auto wake_interval = 1s;  ///< How often the Mac is woken up while it is half awake with the lid closed.
    constexpr auto create_retry = 10s;  ///< Wait before trying again after the creation failed.

    std::mutex follow_mutex;  ///< Serializes follow and unfollow. Always taken before state_mutex; the follower thread never takes it.
    std::mutex state_mutex;  ///< Protects everything below except active_id.
    CGVirtualDisplay *current_display = nil;  ///< Retained. Nil when there is no virtual display.
    CGVirtualDisplayDescriptor *current_descriptor = nil;  ///< Retained. Kept alive while the display exists.
    std::uint32_t current_id = 0;  ///< ID of current_display.
    std::uint32_t previous_primary = 0;  ///< Primary display before the virtual one became primary.
    bool current_is_primary = false;  ///< Whether the virtual display is the primary one.
    bool current_hdr = false;  ///< Whether current_display was created with HDR headroom.
    std::uint32_t logged_unnamed = 0;  ///< ID of the last nameless display logged, so the log does not repeat every pass. Protected by state_mutex.
    std::atomic<std::uint32_t> active_id {0};  ///< Lock-free copy of current_id, 0 when unavailable.
    std::atomic<std::uint32_t> generation {0};  ///< Changes each time a display is created or removed, to ignore late notices from an older one.
    std::atomic<status_e> current_status {status_e::unknown};  ///< Last known state of the virtual display feature.
    std::filesystem::path verified_file;  ///< File given to the last call to check; empty if check was never called. Removed when creating a display fails, so the next start tests again. Protected by state_mutex.

    /**
     * @brief Let AppKit and CoreGraphics process pending events. Harmless on threads without a run loop.
     */
    void pump_run_loop() {
      platf::ui::process_events();  // Only acts on the main thread, where the startup check runs.
      CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, true);
    }

    /**
     * @brief Poll `pred` every 50 ms until it is true or the timeout expires.
     */
    template<class Pred>
    bool wait_for(std::chrono::milliseconds timeout, Pred pred) {
      const auto deadline = std::chrono::steady_clock::now() + timeout;
      while (true) {
        if (pred()) {
          return true;
        }
        if (std::chrono::steady_clock::now() >= deadline) {
          return false;
        }
        pump_run_loop();
        std::this_thread::sleep_for(50ms);
      }
    }

    std::vector<CGDirectDisplayID> online_displays() {
      CGDirectDisplayID ids[max_displays];
      uint32_t count = 0;
      if (CGGetOnlineDisplayList(max_displays, ids, &count) != kCGErrorSuccess) {
        return {};
      }
      return {ids, ids + count};
    }

    /**
     * @brief Whether macOS has a screen for this display with an empty name: the placeholder shown when no display is on.
     *        A display that NSScreen does not know yet is not one: a monitor just plugged in may not be there yet.
     */
    bool has_empty_name(std::uint32_t id) {
      for (NSScreen *screen in [NSScreen screens]) {
        if ([screen.deviceDescription[@"NSScreenNumber"] isEqualToNumber:[NSNumber numberWithUnsignedInt:id]]) {
          return screen.localizedName.length == 0;
        }
      }
      return false;
    }

    std::vector<CGDirectDisplayID> active_displays() {
      CGDirectDisplayID ids[max_displays];
      uint32_t count = 0;
      if (CGGetActiveDisplayList(max_displays, ids, &count) != kCGErrorSuccess) {
        return {};
      }
      return {ids, ids + count};
    }

    bool is_online(std::uint32_t id) {
      const auto ids = online_displays();
      return std::find(ids.begin(), ids.end(), id) != ids.end();
    }

    /**
     * @brief Online and with a current mode, i.e. macOS has finished adding it.
     */
    bool is_ready(std::uint32_t id) {
      if (!is_online(id)) {
        return false;
      }
      CGDisplayModeRef mode = CGDisplayCopyDisplayMode(id);
      if (!mode) {
        return false;
      }
      CGDisplayModeRelease(mode);
      return true;
    }

    bool mode_matches(std::uint32_t id, std::uint32_t width, std::uint32_t height) {
      CGDisplayModeRef mode = CGDisplayCopyDisplayMode(id);
      if (!mode) {
        return false;
      }
      const bool matches = CGDisplayModeGetPixelWidth(mode) == width && CGDisplayModeGetPixelHeight(mode) == height;
      CGDisplayModeRelease(mode);
      return matches;
    }

    /**
     * @brief Runs `fn` inside one CoreGraphics configuration transaction for app-only changes.
     *        The transaction is cancelled if `fn` fails, and completed otherwise.
     */
    template<class Fn>
    bool configure_displays(Fn fn) {
      CGDisplayConfigRef config = nullptr;
      if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) {
        return false;
      }
      if (fn(config) != kCGErrorSuccess) {
        CGCancelDisplayConfiguration(config);
        return false;
      }
      // kCGConfigureForAppOnly: the change is not saved in the user's settings, and macOS undoes it when Apollo exits.
      return CGCompleteDisplayConfiguration(config, kCGConfigureForAppOnly) == kCGErrorSuccess;
    }

    struct private_classes_t {
      Class descriptor;
      Class display;
      Class settings;
      Class mode;
      bool mode_has_transfer_function;  ///< The mode class has the undocumented initializer with transferFunction. Without it the display is SDR.
    };

    /**
     * @brief Look up the private classes and check the selectors this code uses.
     */
    bool load_private_classes(private_classes_t &classes) {
      classes.descriptor = NSClassFromString(@"CGVirtualDisplayDescriptor");
      classes.display = NSClassFromString(@"CGVirtualDisplay");
      classes.settings = NSClassFromString(@"CGVirtualDisplaySettings");
      classes.mode = NSClassFromString(@"CGVirtualDisplayMode");
      if (!classes.descriptor || !classes.display || !classes.settings || !classes.mode) {
        BOOST_LOG(warning) << "Virtual display: CGVirtualDisplay classes not found; this macOS version may not support them";
        return false;
      }
      if (![classes.display instancesRespondToSelector:@selector(initWithDescriptor:)] ||
          ![classes.display instancesRespondToSelector:@selector(applySettings:)] ||
          ![classes.mode instancesRespondToSelector:@selector(initWithWidth:height:refreshRate:)]) {
        BOOST_LOG(warning) << "Virtual display: CGVirtualDisplay selectors not found; this macOS version may not support them";
        return false;
      }
      classes.mode_has_transfer_function = [classes.mode instancesRespondToSelector:@selector(initWithWidth:height:refreshRate:transferFunction:)];
      return true;
    }

    /**
     * @brief Build the descriptor. The caller owns the result.
     */
    CGVirtualDisplayDescriptor *make_descriptor(const request_t &request, const detail::display_mode_t &mode, const private_classes_t &classes) {
      NSString *name = request.client_name.empty() ? nil : [NSString stringWithUTF8String:request.client_name.c_str()];
      if (!name) {
        name = @"Apollo";
      }

      CGVirtualDisplayDescriptor *descriptor = [[classes.descriptor alloc] init];
      descriptor.name = name;
      descriptor.vendorID = apollo_vendor_id;
      descriptor.productID = apollo_product_id;
      descriptor.serialNum = detail::serial_from_uid(request.client_uid);
      descriptor.maxPixelsWide = request.width;
      descriptor.maxPixelsHigh = request.height;
      // macOS picks the default scale from the physical size, so the size is computed from the POINTS at 110 dpi.
      descriptor.sizeInMillimeters = CGSizeMake(mode.width * 25.4 / 110.0, mode.height * 25.4 / 110.0);
      // sRGB primaries and D65 white point.
      descriptor.redPrimary = CGPointMake(0.640, 0.330);
      descriptor.greenPrimary = CGPointMake(0.300, 0.600);
      descriptor.bluePrimary = CGPointMake(0.150, 0.060);
      descriptor.whitePoint = CGPointMake(0.3127, 0.3290);
      descriptor.queue = dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0);
      const std::uint32_t own_generation = ++generation;
      // Not under state_mutex: macOS may call this synchronously while the display is released.
      descriptor.terminationHandler = ^(id, id) {
        if (generation.load() != own_generation) {
          return;  // A display we already removed or replaced.
        }
        BOOST_LOG(warning) << "Virtual display: macOS removed the virtual display";
        active_id.store(0);
      };
      return descriptor;
    }

    /**
     * @brief Create the display object. On success returns it retained, and `descriptor_out` is retained too.
     */
    CGVirtualDisplay *allocate_display(const request_t &request, const detail::display_mode_t &mode, const private_classes_t &classes, CGVirtualDisplayDescriptor **descriptor_out) {
      @try {
        CGVirtualDisplayDescriptor *descriptor = make_descriptor(request, mode, classes);
        CGVirtualDisplay *display = [[classes.display alloc] initWithDescriptor:descriptor];
        if (!display) {
          BOOST_LOG(warning) << "Virtual display: initWithDescriptor: returned nil";
          [descriptor release];
          return nil;
        }
        *descriptor_out = descriptor;
        return display;
      } @catch (NSException *exception) {
        const char *reason = exception.reason ? exception.reason.UTF8String : "unknown";
        BOOST_LOG(warning) << "Virtual display: creating the display raised an exception: " << reason;
        return nil;
      }
    }

    /**
     * @brief Ask macOS for one mode in points. Returns whether it accepted it.
     */
    bool apply_mode(CGVirtualDisplay *display, const private_classes_t &classes, std::uint32_t width, std::uint32_t height, bool hidpi, double refresh, bool hdr) {
      @try {
        CGVirtualDisplaySettings *settings = [[classes.settings alloc] init];
        settings.hiDPI = hidpi ? 1 : 0;
        CGVirtualDisplayMode *mode = (hdr && classes.mode_has_transfer_function) ?
          [[classes.mode alloc] initWithWidth:width height:height refreshRate:refresh transferFunction:detail::transfer_function(true)] :
          [[classes.mode alloc] initWithWidth:width height:height refreshRate:refresh];
        settings.modes = @[mode];
        [mode release];
        const BOOL applied = [display applySettings:settings];
        [settings release];
        return applied == YES;
      } @catch (NSException *exception) {
        const char *reason = exception.reason ? exception.reason.UTF8String : "unknown";
        BOOST_LOG(warning) << "Virtual display: applySettings raised an exception: " << reason;
        return false;
      }
    }

    /**
     * @brief Take the display out of a mirror set so it shows its own desktop.
     */
    void leave_mirror_set(std::uint32_t id) {
      if (!CGDisplayIsInMirrorSet(id)) {
        return;
      }
      const bool ok = configure_displays([id](CGDisplayConfigRef config) {
        return CGConfigureDisplayMirrorOfDisplay(config, id, kCGNullDirectDisplay);
      });
      if (!ok) {
        BOOST_LOG(warning) << "Virtual display: could not leave the mirror set";
      }
    }

    /**
     * @brief Find the mode with these pixels, preferring the expected points and then the closest refresh rate.
     * @return A retained mode (the caller releases it), or nullptr.
     */
    CGDisplayModeRef find_mode(std::uint32_t id, std::uint32_t pixel_width, std::uint32_t pixel_height, std::uint32_t points_width, std::uint32_t points_height, double refresh) {
      NSDictionary *options = @{(__bridge NSString *) kCGDisplayShowDuplicateLowResolutionModes: @YES};
      CFArrayRef modes = CGDisplayCopyAllDisplayModes(id, (__bridge CFDictionaryRef) options);
      if (!modes) {
        return nullptr;
      }

      CGDisplayModeRef best = nullptr;
      bool best_has_points = false;
      double best_diff = 0;
      for (CFIndex i = 0; i < CFArrayGetCount(modes); i++) {
        CGDisplayModeRef mode = (CGDisplayModeRef) CFArrayGetValueAtIndex(modes, i);
        if (CGDisplayModeGetPixelWidth(mode) != pixel_width || CGDisplayModeGetPixelHeight(mode) != pixel_height) {
          continue;
        }
        const bool has_points = CGDisplayModeGetWidth(mode) == points_width && CGDisplayModeGetHeight(mode) == points_height;
        const double diff = std::fabs(CGDisplayModeGetRefreshRate(mode) - refresh);
        if (!best || (has_points && !best_has_points) || (has_points == best_has_points && diff < best_diff)) {
          best = mode;
          best_has_points = has_points;
          best_diff = diff;
        }
      }

      if (best) {
        CGDisplayModeRetain(best);
      }
      CFRelease(modes);
      return best;
    }

    /**
     * @brief Make sure the display runs at the requested pixels, switching modes if macOS picked another one.
     */
    void ensure_mode(std::uint32_t id, std::uint32_t pixel_width, std::uint32_t pixel_height, const detail::display_mode_t &mode, double refresh) {
      if (mode_matches(id, pixel_width, pixel_height)) {
        return;
      }

      CGDisplayModeRef found = find_mode(id, pixel_width, pixel_height, mode.width, mode.height, refresh);
      if (found) {
        const bool configured = configure_displays([id, found](CGDisplayConfigRef config) {
          return CGConfigureDisplayWithDisplayMode(config, id, found, nullptr);
        });
        if (!configured) {
          BOOST_LOG(warning) << "Virtual display: could not switch to " << pixel_width << "x" << pixel_height;
        }
        CGDisplayModeRelease(found);
      } else {
        BOOST_LOG(warning) << "Virtual display: macOS has no mode " << pixel_width << "x" << pixel_height;
      }

      if (!wait_for(1000ms, [id, pixel_width, pixel_height]() { return mode_matches(id, pixel_width, pixel_height); })) {
        CGDisplayModeRef actual = CGDisplayCopyDisplayMode(id);
        if (actual) {
          BOOST_LOG(warning) << "Virtual display: running at " << CGDisplayModeGetPixelWidth(actual) << "x" << CGDisplayModeGetPixelHeight(actual) << " pixels instead of " << pixel_width << "x" << pixel_height << "; the encoder will scale";
          CGDisplayModeRelease(actual);
        }
      }
    }

    /**
     * @brief Make the display primary (or give the role back). Caller holds state_mutex.
     * @return Whether the arrangement was applied (or was already in place).
     */
    bool set_primary_locked(bool primary) {
      if (current_id == 0) {
        return false;
      }

      const auto actives = active_displays();
      std::uint32_t target = current_id;
      if (!primary) {
        target = 0;
        if (previous_primary != 0 && std::find(actives.begin(), actives.end(), previous_primary) != actives.end()) {
          target = previous_primary;
        } else {
          for (const auto id : actives) {
            if (id != current_id) {
              target = id;
              break;
            }
          }
        }
        if (target == 0) {
          BOOST_LOG(debug) << "Virtual display: there is no other display, it stays primary";
          return true;
        }
      }

      if (CGMainDisplayID() == target) {
        current_is_primary = primary;
        return true;
      }

      std::vector<detail::placement_t> placements;
      placements.reserve(actives.size());
      for (const auto id : actives) {
        const CGRect bounds = CGDisplayBounds(id);
        placements.push_back({id, static_cast<std::int32_t>(std::lround(bounds.origin.x)), static_cast<std::int32_t>(std::lround(bounds.origin.y))});
      }

      const auto arranged = detail::arrange(placements, target);
      if (arranged.empty()) {
        BOOST_LOG(warning) << "Virtual display: could not arrange the displays";
        return false;
      }

      const bool ok = configure_displays([&arranged](CGDisplayConfigRef config) {
        for (const auto &placement : arranged) {
          const CGError error = CGConfigureDisplayOrigin(config, placement.display_id, placement.x, placement.y);
          if (error != kCGErrorSuccess) {
            return error;
          }
        }
        return kCGErrorSuccess;
      });
      if (!ok) {
        BOOST_LOG(warning) << "Virtual display: could not change the primary display";
        return false;
      }

      current_is_primary = primary;
      return true;
    }

    /**
     * @brief Hand back the primary role if needed, release the display and wait until macOS drops it. Caller holds state_mutex.
     */
    void destroy_locked() {
      if (!current_display) {
        return;
      }

      const std::uint32_t id = current_id;
      // macOS may have made the display primary by itself, so the role is given back in that case too.
      if (current_is_primary || CGMainDisplayID() == id) {
        set_primary_locked(false);
      }
      active_id.store(0);
      ++generation;

      [current_display release];
      current_display = nil;
      [current_descriptor release];
      current_descriptor = nil;
      current_id = 0;
      previous_primary = 0;
      current_is_primary = false;
      current_hdr = false;

      if (!wait_for(2000ms, [id]() { return !is_online(id); })) {
        BOOST_LOG(warning) << "Virtual display " << id << " is still online after removal";
      }
    }

    /**
     * @brief Create the display and, if asked, make it primary. Caller holds state_mutex.
     *        Updates current_status: unavailable if the private classes are missing, failed if macOS refused, ready otherwise.
     * @param make_primary false for a test display: it is not made primary and active_display() stays 0.
     */
    std::optional<session_t> create_locked(const request_t &request, bool make_primary) {
      destroy_locked();  // Only one virtual display at a time.

      private_classes_t classes {};
      if (!load_private_classes(classes)) {
        current_status.store(status_e::unavailable);
        return std::nullopt;
      }
      static bool warned_no_hdr = false;  // Only touched under state_mutex.
      if (request.hdr && !classes.mode_has_transfer_function && !warned_no_hdr) {
        warned_no_hdr = true;
        BOOST_LOG(warning) << "Virtual display: this macOS has no HDR mode for virtual displays; the display is SDR";
      }

      detail::display_mode_t mode = detail::choose_mode(request.width, request.height);
      const double refresh = request.refresh_millihz / 1000.0;

      CGVirtualDisplayDescriptor *descriptor = nil;
      // Read before creating the display: after that macOS may already have changed the primary one.
      const CGDirectDisplayID previous_main = CGMainDisplayID();
      CGVirtualDisplay *display = allocate_display(request, mode, classes, &descriptor);
      if (!display) {
        current_status.store(status_e::failed);
        return std::nullopt;
      }

      bool applied = apply_mode(display, classes, mode.width, mode.height, mode.hidpi, refresh, request.hdr);
      if (!applied && mode.hidpi) {
        BOOST_LOG(warning) << "Virtual display: HiDPI mode rejected, retrying at full pixels";
        mode = {request.width, request.height, false};
        applied = apply_mode(display, classes, mode.width, mode.height, false, refresh, request.hdr);
      }
      if (!applied) {
        BOOST_LOG(warning) << "Virtual display: macOS rejected the mode " << request.width << "x" << request.height;
        ++generation;
        [display release];
        [descriptor release];
        current_status.store(status_e::failed);
        return std::nullopt;
      }

      const std::uint32_t id = display.displayID;
      if (id == 0 || !wait_for(3000ms, [id]() { return is_ready(id); })) {
        BOOST_LOG(warning) << "Virtual display did not appear within 3 seconds";
        ++generation;
        [display release];
        [descriptor release];
        current_status.store(status_e::failed);
        return std::nullopt;
      }

      leave_mirror_set(id);
      ensure_mode(id, request.width, request.height, mode, refresh);

      // Keep the state before changing the primary display, because set_primary_locked works on it.
      current_display = display;
      current_descriptor = descriptor;
      current_id = id;
      current_hdr = request.hdr && classes.mode_has_transfer_function;
      previous_primary = previous_main == id ? 0 : previous_main;
      current_is_primary = false;

      if (make_primary && !set_primary_locked(true)) {
        BOOST_LOG(warning) << "Virtual display " << id << " could not be made primary; continuing without it";
      }

      // The capture switches to this display as soon as active_id changes. It waits by itself until macOS offers the display for capture.
      if (make_primary) {
        if (!is_online(id)) {
          BOOST_LOG(warning) << "Virtual display " << id << " was removed by macOS while it was being prepared";
          destroy_locked();
          current_status.store(status_e::failed);
          return std::nullopt;
        }
        active_id.store(id);
      }

      std::size_t pixel_width = 0;
      std::size_t pixel_height = 0;
      std::size_t points_width = 0;
      double real_refresh = 0;
      CGDisplayModeRef actual = CGDisplayCopyDisplayMode(id);
      if (actual) {
        pixel_width = CGDisplayModeGetPixelWidth(actual);
        pixel_height = CGDisplayModeGetPixelHeight(actual);
        points_width = CGDisplayModeGetWidth(actual);
        real_refresh = CGDisplayModeGetRefreshRate(actual);
        CGDisplayModeRelease(actual);
      }
      BOOST_LOG(info) << "Virtual display " << id << ": " << pixel_width << "x" << pixel_height << " px, "
                      << points_width << " pt wide, " << real_refresh << " Hz, hiDPI " << (mode.hidpi ? "yes" : "no") << ", HDR " << (current_hdr ? "yes" : "no");

      current_status.store(status_e::ready);

      return session_t {id, std::to_string(id)};
    }

    /**
     * @brief create_locked, plus: if the display failed, forget the last verification so the next start tests again.
     *        Caller holds state_mutex.
     */
    std::optional<session_t> create_checked(const request_t &request, bool make_primary) {
      auto session = create_locked(request, make_primary);
      const status_e now = current_status.load();
      if (!session && (now == status_e::failed || now == status_e::unavailable) && !verified_file.empty()) {
        std::error_code ec;
        std::filesystem::remove(verified_file, ec);  // Errors are ignored: the worst case is one extra test.
      }
      return session;
    }

    /**
     * @brief State of the lid follower. Created once and never destroyed, so its thread never outlives it.
     *        Protected by state_mutex.
     */
    struct follower_t {
      bool running = false;  ///< Whether an app is being followed.
      request_t request {};  ///< The app's request, used whenever the virtual display is created.
      bool client = false;  ///< Whether a client is connected to the followed app.
      std::chrono::steady_clock::time_point grace_until {};  ///< Until then the app counts as in use, even without a client.
      std::chrono::steady_clock::time_point next_attempt {};  ///< Earliest time to try creating the display again.
      bool asleep = false;  ///< The Mac started to sleep with the lid closed, so it is being woken up.
      std::chrono::steady_clock::time_point next_wake {};  ///< Next time the Mac is woken up while asleep.
      std::uint32_t round = 0;  ///< Changes on each follow and unfollow, so an old thread knows it must stop.
      std::condition_variable wake;  ///< Wakes the thread on unfollow.
      std::thread thread;  ///< Runs run_follower while following.
    };

    follower_t &follower() {
      static auto &instance = *new follower_t;
      return instance;
    }

    /**
     * @brief Decide whether the virtual display must exist now, and create or remove it. Caller holds state_mutex.
     */
    void evaluate_locked() {
      auto &f = follower();
      if (!f.running) {
        return;
      }

      const auto now = std::chrono::steady_clock::now();
      const power::lid_e lid = power::lid();
      if (lid == power::lid_e::open) {
        f.grace_until = {};
      }
      const bool in_use = f.client || now < f.grace_until;

      std::vector<detail::display_info_t> displays;
      for (const auto id : online_displays()) {
        if (id != current_id) {
          displays.push_back({id, CGDisplayIsBuiltin(id) != 0, has_empty_name(id)});
          if (displays.back().unnamed && id != logged_unnamed) {
            logged_unnamed = id;
            BOOST_LOG(info) << "Display " << id << " has no name (vendor 0x" << std::hex << CGDisplayVendorNumber(id) << std::dec << ", model " << CGDisplayModelNumber(id) << ", " << CGDisplayPixelsWide(id) << "x" << CGDisplayPixelsHigh(id) << " px): macOS shows it when no other display is on. It does not count as a monitor";
          }
        }
      }
      const bool real = detail::has_real_display(displays, lid);

      // Must be set BEFORE the lid closes, so it runs even with the lid open. The grace only exists with the lid closed or absent.
      // macOS clears the flag when the charger is plugged in or unplugged, so it is renewed on every pass: a longer pause
      // leaves time to close the lid without it.
      if (in_use) {
        power::prevent_lid_sleep(true);
      }
      // Sleep is blocked only with the lid closed, so the user can still put the Mac to sleep by hand.
      const bool block = in_use && lid == power::lid_e::closed;
      // Only wake the Mac if its sleep is blocked: otherwise it is meant to sleep (no permission, or the battery is almost empty).
      const bool asleep = block && power::block_sleep(true) && !power::fully_awake();
      if (asleep) {
        if (!f.asleep) {
          f.asleep = true;
          f.next_wake = {};
          BOOST_LOG(info) << "The Mac started to sleep when the lid was closed: waking it up";
        }
        if (now >= f.next_wake) {
          power::wake_display();
          f.next_wake = now + wake_interval;
        }
      } else if (f.asleep) {
        f.asleep = false;
        f.next_attempt = {};
        if (block && current_id != 0) {
          // A virtual display that was there while the displays were off never gives images again.
          // With the lid open again, the normal path below removes it after the real display is ready.
          BOOST_LOG(info) << "The Mac is awake again: creating the virtual display again";
          destroy_locked();
        }
      }

      const bool want = detail::wants_virtual(in_use, lid, real);
      if (want && current_id == 0 && !asleep && now >= f.next_attempt) {
        BOOST_LOG(info) << "No real display to stream: using a virtual one";
        if (!create_checked(f.request, true)) {
          f.next_attempt = now + create_retry;
        }
      } else if (!want && current_id != 0) {
        if (lid == power::lid_e::open) {
          BOOST_LOG(info) << "The lid is open: streaming the real display again";
        } else if (in_use) {
          BOOST_LOG(info) << "The real display is back: streaming it again";
        } else {
          BOOST_LOG(info) << "No client is connected: removing the virtual display";
        }
        if (real || lid == power::lid_e::open) {
          // Give macOS time to make the real display active before the virtual one disappears.
          const std::uint32_t id = current_id;
          wait_for(3000ms, [id]() {
            for (const auto other : active_displays()) {
              if (other != id && is_ready(other)) {
                return true;
              }
            }
            return false;
          });
        }
        destroy_locked();
      }

      // macOS may have removed the display by itself. Forget it, so the next pass can create it again.
      if (current_id != 0 && !is_online(current_id)) {
        destroy_locked();
      }

      // Last, after the display is gone: releasing it first would let the Mac sleep with the display still on.
      if (!block) {
        power::block_sleep(false);
      }
      if (!in_use) {
        power::prevent_lid_sleep(false);
      }
    }

    /**
     * @brief Body of the follower thread: re-evaluates every follow_interval until it is told to stop.
     */
    void run_follower(std::uint32_t my_round) {
      auto &f = follower();
      while (true) {
        @autoreleasepool {
          @try {
            try {
              std::unique_lock<std::mutex> lock(state_mutex);
              if (!f.running || f.round != my_round) {
                return;
              }
              evaluate_locked();
              f.wake.wait_for(lock, follow_interval);
            } catch (const std::exception &error) {
              BOOST_LOG(warning) << "Virtual display: error while following the lid: " << error.what();
              std::this_thread::sleep_for(follow_interval);  // Without state_mutex: a repeated error must not spin.
            }
          } @catch (NSException *exception) {
            const char *reason = exception.reason ? exception.reason.UTF8String : "unknown";
            BOOST_LOG(warning) << "Virtual display: exception while following the lid: " << reason;
            std::this_thread::sleep_for(follow_interval);
          }
        }
      }
    }

    /**
     * @brief Stop following and remove the virtual display. Caller holds follow_mutex, never state_mutex.
     */
    void stop_following() {
      auto &f = follower();
      std::thread worker;
      {
        std::lock_guard<std::mutex> lock(state_mutex);
        if (f.thread.joinable()) {
          f.running = false;
          ++f.round;
          f.wake.notify_all();
          worker = std::move(f.thread);  // Only one caller can join it.
        }
      }

      // Joined without state_mutex, because the thread takes it.
      if (worker.joinable()) {
        if (worker.get_id() == std::this_thread::get_id()) {
          worker.detach();
        } else {
          worker.join();
        }
      }

      std::lock_guard<std::mutex> lock(state_mutex);
      f.running = false;
      if (current_id != 0) {
        BOOST_LOG(info) << "Removing virtual display " << current_id;
      }
      // Remove the display first, then release the sleep block: otherwise the Mac may sleep with the display still on.
      destroy_locked();
      power::block_sleep(false);
      power::prevent_lid_sleep(false);
    }
  }  // namespace

  std::optional<session_t> create(const request_t &request) {
    @autoreleasepool {
      if (request.width == 0 || request.height == 0 || request.refresh_millihz == 0) {
        BOOST_LOG(warning) << "Virtual display: invalid request " << request.width << "x" << request.height << " at " << request.refresh_millihz << " mHz";
        return std::nullopt;
      }

      std::lock_guard<std::mutex> lock(state_mutex);
      return create_checked(request, true);
    }
  }

  void remove(const session_t &session) {
    @autoreleasepool {
      std::lock_guard<std::mutex> lock(state_mutex);
      if (current_id == 0 || session.display_id != current_id) {
        return;
      }
      BOOST_LOG(info) << "Removing virtual display " << current_id;
      destroy_locked();
    }
  }

  void follow(const request_t &request) {
    @autoreleasepool {
      if (request.width == 0 || request.height == 0 || request.refresh_millihz == 0) {
        BOOST_LOG(warning) << "Virtual display: invalid request " << request.width << "x" << request.height << " at " << request.refresh_millihz << " mHz";
        return;
      }

      std::lock_guard<std::mutex> follow_lock(follow_mutex);
      stop_following();

      auto &f = follower();
      std::lock_guard<std::mutex> lock(state_mutex);
      const auto now = std::chrono::steady_clock::now();
      f.request = request;
      f.client = false;
      ++f.round;
      f.next_attempt = {};
      f.asleep = false;
      f.next_wake = {};
      f.grace_until = power::lid() == power::lid_e::open ? std::chrono::steady_clock::time_point {} : now + lid_grace;
      f.running = true;

      // Create the display now, so it already exists when the capture opens.
      evaluate_locked();
      if (current_id != 0) {
        BOOST_LOG(info) << "Streaming the virtual display " << current_id;
      } else {
        BOOST_LOG(info) << "Streaming the real display";
      }
      f.thread = std::thread(run_follower, f.round);
    }
  }

  void unfollow() {
    @autoreleasepool {
      std::lock_guard<std::mutex> follow_lock(follow_mutex);
      stop_following();
    }
  }

  void set_client_connected(bool connected) {
    @autoreleasepool {
      auto &f = follower();
      std::lock_guard<std::mutex> lock(state_mutex);
      if (!f.running) {
        return;
      }
      if (f.client && !connected && power::lid() != power::lid_e::open) {
        f.grace_until = std::chrono::steady_clock::now() + lid_grace;
      }
      if (connected && !f.client && power::lid() != power::lid_e::open) {
        // A client connecting is user activity. With the displays off, macOS may show only a placeholder, and a virtual display created then may give no image.
        BOOST_LOG(info) << "A client connected with the lid closed: turning the displays on";
        power::wake_display();
      }
      f.client = connected;
      evaluate_locked();
    }
  }

  void refresh() {
    @autoreleasepool {
      auto &f = follower();
      std::lock_guard<std::mutex> lock(state_mutex);
      if (!f.running) {
        return;
      }
      if (!f.client && power::lid() != power::lid_e::open) {
        f.grace_until = std::chrono::steady_clock::now() + lid_grace;
      }
      evaluate_locked();
    }
  }

  std::uint32_t active_display() {
    return active_id.load();
  }

  std::string_view to_string(status_e status) {
    switch (status) {
      case status_e::unknown:
        return "unknown";
      case status_e::ready:
        return "ready";
      case status_e::unavailable:
        return "unavailable";
      case status_e::failed:
        return "failed";
    }
    return "unknown";
  }

  status_e status() {
    return current_status.load();
  }

  status_e check(const std::filesystem::path &state_file) {
    @autoreleasepool {
      std::lock_guard<std::mutex> lock(state_mutex);
      verified_file = state_file;
      if (current_id != 0) {
        return current_status.load();  // Already created, so it was verified.
      }

      private_classes_t classes {};
      if (!load_private_classes(classes)) {
        current_status.store(status_e::unavailable);
        BOOST_LOG(warning) << "Virtual display: unavailable on this macOS version; streams use the configured display";
        return status_e::unavailable;
      }

      const std::string build = detail::os_build();
      if (!build.empty()) {
        std::ifstream in(state_file);  // No exceptions: a missing file just fails to open.
        std::string verified;
        if (in && std::getline(in, verified) && verified == build) {
          current_status.store(status_e::ready);
          BOOST_LOG(info) << "Virtual display: already verified on macOS build " << build;
          return status_e::ready;
        }
      }

      BOOST_LOG(info) << "Virtual display: testing it once per macOS version (build " << build << ")";
      const request_t request {"apollo-self-check", "Apollo", 1280, 720, 60000};
      bool works = false;
      if (auto session = create_checked(request, false)) {
        works = mode_matches(session->display_id, 1280, 720);
        if (!works) {
          BOOST_LOG(warning) << "Virtual display: the test display did not run at 1280x720";
        }
      }
      destroy_locked();  // Always removed, whether the check worked or not.

      if (!works) {
        current_status.store(status_e::failed);
        BOOST_LOG(warning) << "Virtual display: the test failed on macOS build " << build << "; it will be tested again on the next start";
        return status_e::failed;
      }

      current_status.store(status_e::ready);
      if (!build.empty()) {
        std::ofstream out(state_file, std::ios::trunc);
        out << build << '\n';
        out.flush();
        if (!out) {
          BOOST_LOG(warning) << "Virtual display: could not save the check result in " << state_file.string();
        }
      }
      return status_e::ready;
    }
  }

  namespace detail {

    display_mode_t choose_mode(std::uint32_t width, std::uint32_t height) {
      const bool hidpi = height >= 1600 && width % 2 == 0 && height % 2 == 0;
      if (hidpi) {
        return {width / 2, height / 2, true};
      }
      return {width, height, false};
    }

    std::uint32_t transfer_function(bool hdr) {
      return hdr ? hdr_transfer_function : 0;
    }

    std::uint32_t serial_from_uid(std::string_view uid) {
      // FNV-1a, 32 bits.
      std::uint32_t hash = 2166136261u;
      for (const unsigned char c : uid) {
        hash ^= c;
        hash *= 16777619u;
      }
      return hash == 0 ? 1 : hash;
    }

    std::string os_build() {
      char build[64] {};
      std::size_t size = sizeof(build) - 1;
      if (sysctlbyname("kern.osversion", build, &size, nullptr, 0) != 0) {
        return {};
      }
      return std::string(build);
    }

    bool has_real_display(const std::vector<display_info_t> &displays, power::lid_e lid) {
      return std::any_of(displays.begin(), displays.end(), [lid](const display_info_t &display) {
        return !(lid == power::lid_e::closed && display.builtin) && !display.unnamed;
      });
    }

    bool wants_virtual(bool in_use, power::lid_e lid, bool real_display) {
      return in_use && lid != power::lid_e::open && !real_display;
    }

    std::vector<placement_t> arrange(const std::vector<placement_t> &displays, std::uint32_t primary) {
      const auto origin = std::find_if(displays.begin(), displays.end(), [primary](const placement_t &p) {
        return p.display_id == primary;
      });
      if (origin == displays.end()) {
        return {};
      }

      std::vector<placement_t> result;
      result.reserve(displays.size());
      for (const auto &display : displays) {
        result.push_back({display.display_id, display.x - origin->x, display.y - origin->y});
      }
      return result;
    }
  }  // namespace detail

}  // namespace platf::vdisplay
