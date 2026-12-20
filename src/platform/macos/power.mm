/**
 * @file src/platform/macos/power.mm
 * @brief Lid state and sleep control for macOS. See power.h.
 *
 * Manual reference counting (no ARC): every IOKit object created here is released by the code that created it.
 */

// standard includes
#include <charconv>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <string>
#include <string_view>
#include <system_error>

// platform includes
#include <errno.h>
#include <fcntl.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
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

  bool prevent_lid_sleep(bool prevent) {
    if (prevent) {
      if (lid() == lid_e::none) {
        return false;
      }

      // macOS can overwrite the flag, so this is called again and again while streaming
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
        BOOST_LOG(info) << "The Mac will stay awake if the lid is closed while streaming"sv;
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

  void wake_display() {
    std::lock_guard lock(display_mutex);
    IOPMAssertionDeclareUserActivity(CFSTR("Apollo stream"), kIOPMUserActiveLocal, &activity_id);
  }

  void reset() {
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
  }  // namespace detail
}  // namespace platf::power
