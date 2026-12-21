/**
 * @file src/platform/macos/power.mm
 * @brief Lid state and sleep control for macOS. See power.h.
 *
 * Manual reference counting (no ARC): every IOKit object created here is released by the code that created it.
 */

// standard includes
#include <charconv>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <string>
#include <string_view>
#include <system_error>
#include <vector>

// platform includes
#include <errno.h>
#include <fcntl.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/ps/IOPSKeys.h>
#include <IOKit/ps/IOPowerSources.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <IOKit/pwr_mgt/IOPMLibDefs.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <spawn.h>
#include <sys/event.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

// local includes
#include "src/logging.h"
#include "src/platform/common.h"
#include "src/platform/macos/permissions.h"
#include "src/platform/macos/power.h"

extern char **environ;

namespace platf::power {
  using namespace std::literals;

  namespace {

    std::mutex guardian_mutex;
    pid_t guardian_child = -1;  ///< PID of the running guardian, or -1.
    bool prevented = false;  ///< Whether the kernel flag is set by this process.

    std::mutex display_mutex;
    IOPMAssertionID display_assertion = kIOPMNullAssertionID;  ///< Assertion created by keep_display_on().
    IOPMAssertionID activity_id = kIOPMNullAssertionID;  ///< Assertion used by wake_display().

    /**
     * @brief Set or clear the kernel flag that keeps the Mac awake with the lid closed.
     * @param prevent true to set the flag, false to clear it.
     * @return Whether the kernel accepted the change.
     */
    bool set_kernel_flag(bool prevent) {
      io_connect_t connection = IOPMFindPowerManagement(MACH_PORT_NULL);
      if (connection == MACH_PORT_NULL) {
        return false;
      }

      uint64_t value = prevent ? 1 : 0;
      kern_return_t result = IOConnectCallScalarMethod(connection, kPMSetClamshellSleepState, &value, 1, nullptr, nullptr);
      IOServiceClose(connection);
      return result == kIOReturnSuccess;
    }

    /**
     * @brief Path of this executable, needed to start the guardian with the same binary.
     * @return The path, or an empty string if it could not be read.
     */
    std::string executable_path() {
      uint32_t size = 0;
      _NSGetExecutablePath(nullptr, &size);
      std::string path(size, '\0');
      if (_NSGetExecutablePath(path.data(), &size) != 0) {
        return {};
      }
      return std::string(path.c_str());
    }

    /**
     * @brief Make sure a guardian process is watching this Apollo instance.
     * @return Whether a guardian is running.
     */
    bool ensure_guardian() {
      std::lock_guard lock(guardian_mutex);

      if (guardian_child > 0) {
        // waitpid() reports a child that already exited, so a new one must be started
        if (waitpid(guardian_child, nullptr, WNOHANG) == 0) {
          return true;
        }
        guardian_child = -1;
      }

      auto path = executable_path();
      if (path.empty()) {
        return false;
      }

      std::string pid_text = std::to_string(getpid());
      char *argv[] = {path.data(), const_cast<char *>(detail::guardian_flag), pid_text.data(), nullptr};

      posix_spawnattr_t attr;
      if (posix_spawnattr_init(&attr) != 0) {
        return false;
      }
      posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);

      posix_spawn_file_actions_t actions;
      if (posix_spawn_file_actions_init(&actions) != 0) {
        posix_spawnattr_destroy(&attr);
        return false;
      }
      // The guardian must not keep the sockets or the log of this process
      for (int fd = 0; fd <= 2; ++fd) {
        posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0);
      }

      pid_t child = -1;
      int result = posix_spawn(&child, path.c_str(), &actions, &attr, argv, environ);
      posix_spawn_file_actions_destroy(&actions);
      posix_spawnattr_destroy(&attr);

      if (result != 0) {
        return false;
      }
      guardian_child = child;
      return true;
    }

    /// Protects the sleep block state below.
    std::mutex block_mutex;
    bool blocked = false;  ///< Whether this process turned on the sleep block (pmset disablesleep 1), see block_sleep().
    bool low_battery = false;  ///< Last reading of the battery was low.
    bool warned_no_permission = false;  ///< The missing permission was already reported.
    std::chrono::steady_clock::time_point next_block {};  ///< Earliest next try to block.
    std::chrono::steady_clock::time_point next_unblock {};  ///< Earliest next try to unblock.
    std::chrono::steady_clock::time_point next_battery_check {};  ///< Next battery reading.

    /// Protects the requests below. Taken before guardian_mutex and block_mutex, never after.
    std::mutex request_mutex;
    bool stream_lid = false;  ///< Last request of prevent_lid_sleep() (the stream).
    bool stream_block = false;  ///< Last request of block_sleep() (the stream).
    bool charger = false;  ///< Whether stay_awake_on_charger() is on.
    IOPMAssertionID idle_assertion = kIOPMNullAssertionID;  ///< Keeps the Mac from sleeping when idle while stay_awake_on_charger() is on.

    /**
     * @brief Path of the file that records that this Apollo has blocked sleep.
     * @return The path inside the Apollo app data folder.
     */
    std::filesystem::path block_marker() {
      return platf::appdata() / "macos_sleep_blocked";
    }

    /**
     * @brief Whether "pmset disablesleep" is set in the kernel.
     * @return The SleepDisabled property of IOPMrootDomain, or false if it cannot be read.
     */
    bool sleep_disabled() {
      io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
      if (service == IO_OBJECT_NULL) {
        return false;
      }

      bool disabled = false;
      CFTypeRef property = IORegistryEntryCreateCFProperty(service, CFSTR("SleepDisabled"), kCFAllocatorDefault, 0);
      if (property != nullptr) {
        if (CFGetTypeID(property) == CFBooleanGetTypeID()) {
          disabled = CFBooleanGetValue(static_cast<CFBooleanRef>(property));
        }
        CFRelease(property);
      }

      IOObjectRelease(service);
      return disabled;
    }

    /**
     * @brief Run "pmset -a disablesleep" through sudo, without a password (see the sudoers rule).
     * @param disabled true to block sleep, false to allow it again.
     * @return Whether the command succeeded.
     */
    bool set_sleep_disabled(bool disabled) {
      return permissions::detail::run({"/usr/bin/sudo", "-n", "/usr/bin/pmset", "-a", "disablesleep", disabled ? "1" : "0"}, std::chrono::seconds(5)) == 0;
    }

    /**
     * @brief Create the marker file. It must exist before disablesleep is set, so a crash never leaves sleep blocked without it.
     * @return Whether the file was written.
     */
    bool create_block_marker() {
      std::error_code ec;
      auto marker = block_marker();
      std::filesystem::create_directories(marker.parent_path(), ec);

      std::ofstream file(marker, std::ios::trunc);
      if (!file) {
        return false;
      }
      file << "1\n";
      file.flush();
      return static_cast<bool>(file);
    }

    /**
     * @brief Whether the internal battery is running low, while the Mac is on the battery.
     * @return false if there is no battery or anything fails.
     */
    bool battery_is_low() {
      CFTypeRef info = IOPSCopyPowerSourcesInfo();
      if (info == nullptr) {
        return false;
      }

      bool result = false;
      CFArrayRef list = IOPSCopyPowerSourcesList(info);
      if (list != nullptr) {
        for (CFIndex i = 0; i < CFArrayGetCount(list); ++i) {
          CFDictionaryRef description = IOPSGetPowerSourceDescription(info, CFArrayGetValueAtIndex(list, i));  // Not retained
          if (description == nullptr) {
            continue;
          }

          auto *current = static_cast<CFNumberRef>(CFDictionaryGetValue(description, CFSTR(kIOPSCurrentCapacityKey)));
          auto *maximum = static_cast<CFNumberRef>(CFDictionaryGetValue(description, CFSTR(kIOPSMaxCapacityKey)));
          if (current == nullptr || maximum == nullptr) {
            continue;
          }

          int64_t now_capacity = 0;
          int64_t max_capacity = 0;
          if (!CFNumberGetValue(current, kCFNumberSInt64Type, &now_capacity) || !CFNumberGetValue(maximum, kCFNumberSInt64Type, &max_capacity) || max_capacity <= 0) {
            continue;
          }

          auto *state = static_cast<CFStringRef>(CFDictionaryGetValue(description, CFSTR(kIOPSPowerSourceStateKey)));
          const bool on_battery = state != nullptr && CFEqual(state, CFSTR(kIOPSBatteryPowerValue));
          const int percent = static_cast<int>(now_capacity * 100 / max_capacity);
          result = detail::battery_low(on_battery, percent);
          break;
        }
        CFRelease(list);
      }

      CFRelease(info);
      return result;
    }

    /**
     * @brief Remove a block left by an Apollo that crashed or was killed. Safe to call at any time.
     * @return true if there is no block left, or it was removed. false if it could not be removed.
     */
    bool unblock_leftover() {
      std::error_code ec;
      if (!std::filesystem::exists(block_marker(), ec)) {
        return true;
      }

      // pmset applies the change through another process, so sleep_disabled() may still read false right after a block.
      // That is why the kernel is always asked to allow sleep when the marker exists.
      if (set_sleep_disabled(false) || !sleep_disabled()) {
        std::filesystem::remove(block_marker(), ec);
        return true;
      }
      return false;
    }
  }  // namespace

  lid_e lid() {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
    if (service == IO_OBJECT_NULL) {
      return lid_e::none;
    }

    lid_e state = lid_e::none;
    CFTypeRef property = IORegistryEntryCreateCFProperty(service, CFSTR("AppleClamshellState"), kCFAllocatorDefault, 0);
    if (property != nullptr) {
      if (CFGetTypeID(property) == CFBooleanGetTypeID()) {
        state = CFBooleanGetValue(static_cast<CFBooleanRef>(property)) ? lid_e::closed : lid_e::open;
      }
      CFRelease(property);
    }

    IOObjectRelease(service);
    return state;
  }

  static bool apply_lid_sleep(bool prevent) {
    if (prevent) {
      if (lid() == lid_e::none) {
        return false;
      }

      // macOS can overwrite the flag, so this is called again and again while a client needs it
      if (!ensure_guardian()) {
        static bool warned = false;
        if (!warned) {
          BOOST_LOG(warning) << "Could not start the guardian process; the Mac will not be kept awake with the lid closed"sv;
          warned = true;
        }
        return false;
      }

      if (!set_kernel_flag(true)) {
        return false;
      }

      std::lock_guard lock(guardian_mutex);
      if (!prevented) {
        prevented = true;
        BOOST_LOG(info) << "The Mac will stay awake if the lid is closed"sv;
      }
      return true;
    }

    std::lock_guard lock(guardian_mutex);
    if (!prevented) {
      return true;
    }

    bool ok = set_kernel_flag(false);
    if (ok) {
      prevented = false;
      BOOST_LOG(info) << "Closing the lid puts the Mac to sleep again"sv;
    }
    return ok;
  }

  static bool apply_block_sleep(bool block) {
    using namespace std::chrono_literals;
    std::lock_guard lock(block_mutex);
    const auto now = std::chrono::steady_clock::now();

    // A low battery is never blocked. The reading is kept for 10 s, so it is not queried on every call.
    if (block && now >= next_battery_check) {
      low_battery = battery_is_low();
      next_battery_check = now + 10s;
      if (low_battery && blocked) {
        BOOST_LOG(warning) << "The battery is almost empty: the Mac can sleep again"sv;
      }
    }
    if (block && low_battery) {
      block = false;
    }

    if (block && !blocked) {
      if (now < next_block) {
        return sleep_disabled();
      }

      std::error_code ec;
      if (sleep_disabled() && !std::filesystem::exists(block_marker(), ec)) {
        // Turned on by the user with pmset: not ours, so it is left alone
        next_block = now + 1min;
        return true;
      }
      if (!ensure_guardian()) {
        next_block = now + 1min;
        return false;
      }
      if (!create_block_marker()) {
        next_block = now + 1min;
        return false;
      }

      if (set_sleep_disabled(true)) {
        blocked = true;
        BOOST_LOG(info) << "The Mac stays awake with the lid closed, even if the charger is unplugged"sv;
        return true;
      }

      // pmset may have run even though it reported a failure (time limit): the same restore as at startup
      unblock_leftover();
      next_block = now + 5min;

      if (!warned_no_permission) {
        warned_no_permission = true;
        BOOST_LOG(warning) << "No administrator permission to block sleep: unplugging the charger with the lid closed will put the Mac to sleep"sv;
      }
      return false;
    }

    if (!block && blocked) {
      if (now < next_unblock) {
        return blocked;
      }

      if (set_sleep_disabled(false)) {
        blocked = false;
        std::error_code ec;
        std::filesystem::remove(block_marker(), ec);
        BOOST_LOG(info) << "The Mac can sleep again"sv;
      } else {
        next_unblock = now + 5s;
        BOOST_LOG(warning) << "Could not allow the Mac to sleep again; it will be retried"sv;
      }
    }
    return blocked;
  }

  bool prevent_lid_sleep(bool prevent) {
    std::lock_guard lock(request_mutex);
    stream_lid = prevent;
    return apply_lid_sleep(detail::keep_lid_awake(stream_lid, charger));
  }

  bool block_sleep(bool block) {
    std::lock_guard lock(request_mutex);
    stream_block = block;
    return apply_block_sleep(detail::keep_blocked(stream_block, charger, lid()));
  }

  void stay_awake_on_charger(bool on) {
    std::lock_guard lock(request_mutex);
    charger = on;
    apply_lid_sleep(detail::keep_lid_awake(stream_lid, charger));
    apply_block_sleep(detail::keep_blocked(stream_block, charger, lid()));

    // The lid flag only covers a closed lid: with the lid open, the Mac could still sleep when idle
    if (on && idle_assertion == kIOPMNullAssertionID) {
      IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep, kIOPMAssertionLevelOn, CFSTR("Apollo waits for clients on the charger"), &idle_assertion);
    } else if (!on && idle_assertion != kIOPMNullAssertionID) {
      IOPMAssertionRelease(idle_assertion);
      idle_assertion = kIOPMNullAssertionID;
    }
  }

  bool on_charger() {
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (info == nullptr) {
      return false;
    }
    CFStringRef type = IOPSGetProvidingPowerSourceType(info);  // Not retained
    const bool result = type != nullptr && CFEqual(type, CFSTR(kIOPSACPowerValue));
    CFRelease(info);
    return result;
  }

  void keep_display_on(bool on) {
    std::lock_guard lock(display_mutex);

    if (on) {
      if (display_assertion != kIOPMNullAssertionID) {
        return;
      }
      IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep, kIOPMAssertionLevelOn, CFSTR("Apollo is streaming"), &display_assertion);
      return;
    }

    if (display_assertion != kIOPMNullAssertionID) {
      IOPMAssertionRelease(display_assertion);
      display_assertion = kIOPMNullAssertionID;
    }
  }

  bool fully_awake() {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
    if (service == IO_OBJECT_NULL) {
      return true;
    }

    bool result = true;
    CFTypeRef property = IORegistryEntryCreateCFProperty(service, CFSTR("System Capabilities"), kCFAllocatorDefault, 0);
    if (property != nullptr) {
      if (CFGetTypeID(property) == CFNumberGetTypeID()) {
        int64_t capabilities = 0;
        if (CFNumberGetValue(static_cast<CFNumberRef>(property), kCFNumberSInt64Type, &capabilities)) {
          result = detail::has_graphics(capabilities);
        }
      }
      CFRelease(property);
    }

    IOObjectRelease(service);
    return result;
  }

  void wake_display() {
    std::lock_guard lock(display_mutex);

    // Renewing an assertion that is still active does not turn the displays on
    if (activity_id != kIOPMNullAssertionID && !fully_awake()) {
      IOPMAssertionRelease(activity_id);
      activity_id = kIOPMNullAssertionID;
    }
    IOPMAssertionDeclareUserActivity(CFSTR("Apollo stream"), kIOPMUserActiveLocal, &activity_id);
  }

  void reset() {
    if (!unblock_leftover()) {
      BOOST_LOG(warning) << "A previous Apollo left sleep blocked and it could not be restored. Run this in a terminal: sudo pmset -a disablesleep 0"sv;
    }

    if (lid() == lid_e::none) {
      return;
    }
    if (!set_kernel_flag(false)) {
      BOOST_LOG(warning) << "Could not restore the lid sleep behavior left by a previous Apollo"sv;
    }
  }

  int guardian(int pid) {
    // Only the main Apollo decides when the lid behavior ends
    signal(SIGINT, SIG_IGN);
    signal(SIGTERM, SIG_IGN);
    signal(SIGHUP, SIG_IGN);

    int code = 0;
    int kq = kqueue();
    if (kq < 0) {
      code = 1;
    } else {
      struct kevent change;
      EV_SET(&change, pid, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, nullptr);
      if (kevent(kq, &change, 1, nullptr, 0, nullptr) < 0) {
        // ESRCH: the process already exited, so there is nothing to wait for. Any other error is reported
        if (errno != ESRCH) {
          code = 1;
        }
      } else {
        // Wait for the exit event, retrying when interrupted by a signal
        struct kevent event;
        int n;
        do {
          n = kevent(kq, nullptr, 0, &event, 1, nullptr);
        } while (n < 0 && errno == EINTR);
        if (n < 0) {
          code = 1;
        }
      }
      close(kq);
    }

    if (!unblock_leftover()) {
      code = 1;
    }
    if (!set_kernel_flag(false)) {
      code = 1;
    }
    return code;
  }

  namespace detail {

    int guardian_pid(int argc, const char *const argv[]) {
      if (argc != 3 || argv == nullptr || argv[1] == nullptr || argv[2] == nullptr) {
        return 0;
      }
      if (std::strcmp(argv[1], guardian_flag) != 0) {
        return 0;
      }

      const char *begin = argv[2];
      const char *end = begin + std::strlen(begin);
      int pid = 0;
      auto [ptr, ec] = std::from_chars(begin, end, pid);
      if (ec != std::errc() || ptr != end || pid <= 1) {
        return 0;
      }
      return pid;
    }

    bool battery_low(bool on_battery, int percent) {
      return on_battery && percent >= 0 && percent <= low_battery_percent;
    }

    bool keep_lid_awake(bool stream, bool charger) {
      return stream || charger;
    }

    bool keep_blocked(bool stream, bool charger, lid_e lid) {
      return stream || (charger && lid == lid_e::closed);
    }

    bool has_graphics(std::int64_t capabilities) {
      return (capabilities & capability_graphics) != 0;
    }
  }  // namespace detail
}  // namespace platf::power
