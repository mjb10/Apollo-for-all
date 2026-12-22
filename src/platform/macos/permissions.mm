/**
 * @file src/platform/macos/permissions.mm
 * @brief Renews the macOS permissions when the signature changes. See permissions.h.
 *
 * Manual reference counting (no ARC): every Core Foundation and Security object created here is released by the
 * code that created it.
 */

// standard includes
#include <chrono>
#include <cerrno>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <iterator>
#include <string>
#include <thread>
#include <vector>

// platform includes
#include <ApplicationServices/ApplicationServices.h>
#include <CoreGraphics/CoreGraphics.h>
#include <fcntl.h>
#include <Foundation/Foundation.h>
#include <mach-o/dyld.h>
#include <Security/Security.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

// local includes
#include "src/entry_handler.h"
#include "src/globals.h"
#include "src/logging.h"
#include "src/platform/child_wait.h"
#include "src/platform/common.h"
#include "src/platform/macos/permissions.h"

extern char **environ;

namespace platf::permissions {
  using namespace std::literals;
  namespace fs = std::filesystem;

  namespace {

    /// Set in the environment when Apollo restarts itself after the user grants screen capture.
    constexpr char restarted_env[] = "APOLLO_PERMISSION_RESTART";

    /**
     * @brief Path of this executable, needed to start it again.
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
     * @brief Bundle identifier of this app.
     * @return The identifier, or an empty string if this process has no bundle.
     */
    std::string bundle_id() {
      NSString *id = [[NSBundle mainBundle] bundleIdentifier];
      if (id == nil) {
        return {};
      }
      return std::string([id UTF8String]);
    }
  }  // namespace

  void forget_stale(const fs::path &file) {
    // Apollo opened by another program (a terminal, for example): that program's permission is the one that counts
    if (getppid() != 1) {
      return;
    }
    auto id = bundle_id();
    if (id.empty()) {
      return;
    }

    auto current = detail::code_requirement();
    if (!detail::must_forget(detail::load(file), current)) {
      return;
    }

    BOOST_LOG(info) << "Apollo has a new signature: forgetting the permissions given to the previous one"sv;
    if (detail::run({"/usr/bin/tccutil", "reset", "All", id}, 10s) != 0) {
      BOOST_LOG(warning) << "Could not forget the old permissions. Run this in a terminal: tccutil reset All "sv << id;
      return;
    }

    if (!detail::save(file, current)) {
      BOOST_LOG(warning) << "Could not save the signature in "sv << file.string();
      return;
    }

    // Start again now, so macOS does not use the answer given to the old signature
    auto path = executable_path();
    if (path.empty()) {
      return;
    }
    logging::log_flush();

    // Keep the open files, but do not give them to the new process
    long open_max = sysconf(_SC_OPEN_MAX);
    for (int fd = 3; fd < open_max; ++fd) {
      fcntl(fd, F_SETFD, FD_CLOEXEC);
    }

    execv(path.c_str(), lifetime::get_argv());
    BOOST_LOG(error) << "Could not start Apollo again after resetting the permissions: "sv << errno;
  }

  void remember(const fs::path &file) {
    unsetenv(restarted_env);

    if (getppid() != 1 || bundle_id().empty()) {
      return;
    }

    auto current = detail::code_requirement();
    if (detail::must_forget(detail::load(file), current) && !detail::save(file, current)) {
      BOOST_LOG(warning) << "Could not save the signature in "sv << file.string();
    }
  }

  void restart_when_granted() {
    // Only when opened as an app: started from a terminal, it must not restart by itself.
    if (getppid() != 1) {
      return;
    }

    // Only one automatic restart per launch, so a permission that is not applied does not loop forever
    if (getenv(restarted_env) != nullptr) {
      unsetenv(restarted_env);
      BOOST_LOG(warning) << "Screen capture is still not allowed after restarting. Close Apollo and open it again."sv;
      return;
    }

    auto path = executable_path();
    if (path.empty()) {
      return;
    }
    auto shutdown_event = mail::man->event<bool>(mail::shutdown);

    std::thread([shutdown_event, path]() {
      using clock = std::chrono::steady_clock;
      auto deadline = clock::now() + 15min;

      while (clock::now() < deadline) {
        shutdown_event->view(3s);
        if (shutdown_event->peek()) {
          return;
        }

        if (detail::run({path, detail::check_flag}, 5s) == 0) {
          BOOST_LOG(info) << "Screen capture was allowed: restarting Apollo"sv;
          setenv(restarted_env, "1", 1);
          platf::restart();
          return;
        }
      }

      BOOST_LOG(info) << "Screen capture was not allowed in 15 minutes: open Apollo again after granting it"sv;
    }).detach();
  }

  void request_accessibility() {
    if (AXIsProcessTrusted()) {
      return;
    }

    BOOST_LOG(warning) << "No accessibility permission: the mouse and the keyboard will not work until it is granted"sv;

    const void *keys[] = {kAXTrustedCheckOptionPrompt};
    const void *values[] = {kCFBooleanTrue};
    CFDictionaryRef options = CFDictionaryCreate(kCFAllocatorDefault, keys, values, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    AXIsProcessTrustedWithOptions(options);
    CFRelease(options);
  }

  int check() {
    return CGPreflightScreenCaptureAccess() ? 0 : 1;
  }

  namespace detail {

    bool is_check(int argc, const char *const argv[]) {
      return argc == 2 && argv != nullptr && argv[1] != nullptr && std::strcmp(argv[1], check_flag) == 0;
    }

    bool must_forget(const std::string &stored, const std::string &current) {
      return !current.empty() && stored != current;
    }

    std::string code_requirement() {
      SecCodeRef code = nullptr;
      SecStaticCodeRef static_code = nullptr;
      CFStringRef text = nullptr;
      std::string result;

      if (SecCodeCopySelf(kSecCSDefaultFlags, &code) == errSecSuccess &&
          SecCodeCopyStaticCode(code, kSecCSDefaultFlags, &static_code) == errSecSuccess) {
        SecRequirementRef designated = nullptr;
        if (SecCodeCopyDesignatedRequirement(static_code, kSecCSDefaultFlags, &designated) == errSecSuccess) {
          if (SecRequirementCopyString(designated, kSecCSDefaultFlags, &text) == errSecSuccess && text != nullptr) {
            CFIndex size = CFStringGetMaximumSizeForEncoding(CFStringGetLength(text), kCFStringEncodingUTF8) + 1;
            std::vector<char> buffer(size);
            if (CFStringGetCString(text, buffer.data(), size, kCFStringEncodingUTF8)) {
              result = buffer.data();
            }
          }
          if (text != nullptr) {
            CFRelease(text);
          }
          CFRelease(designated);
        }
      }

      if (static_code != nullptr) {
        CFRelease(static_code);
      }
      if (code != nullptr) {
        CFRelease(code);
      }
      return result;
    }

    std::string load(const fs::path &file) {
      std::ifstream in(file);
      if (!in) {
        return {};
      }

      std::string text((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
      while (!text.empty() && (text.back() == '\n' || text.back() == '\r')) {
        text.pop_back();
      }
      return text;
    }

    bool save(const fs::path &file, const std::string &requirement) {
      std::ofstream out(file, std::ios::trunc);
      if (!out) {
        return false;
      }
      out << requirement << '\n';
      out.close();
      return !out.fail();
    }

    int run(const std::vector<std::string> &args, std::chrono::milliseconds timeout) {
      if (args.empty()) {
        return -1;
      }

      std::vector<char *> argv;
      argv.reserve(args.size() + 1);
      for (const auto &arg : args) {
        argv.push_back(const_cast<char *>(arg.c_str()));
      }
      argv.push_back(nullptr);

      // Until the child is collected below, keep the process reaper (proc::proc_t::running) from taking it
      std::shared_lock<std::shared_mutex> child_wait(platf::child_wait_mutex());

      posix_spawnattr_t attr;
      if (posix_spawnattr_init(&attr) != 0) {
        return -1;
      }
      posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);

      posix_spawn_file_actions_t actions;
      if (posix_spawn_file_actions_init(&actions) != 0) {
        posix_spawnattr_destroy(&attr);
        return -1;
      }
      for (int fd = 0; fd <= 2; ++fd) {
        posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0);
      }

      pid_t child = -1;
      int result = posix_spawn(&child, args[0].c_str(), &actions, &attr, argv.data(), environ);
      posix_spawn_file_actions_destroy(&actions);
      posix_spawnattr_destroy(&attr);
      if (result != 0) {
        return -1;
      }

      using clock = std::chrono::steady_clock;
      auto deadline = clock::now() + timeout;
      while (true) {
        int status = 0;
        pid_t done = waitpid(child, &status, WNOHANG);
        if (done == child) {
          return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
        }
        if (done < 0 && errno != EINTR) {
          return -1;
        }

        if (clock::now() >= deadline) {
          kill(child, SIGKILL);
          // A killed process is collected in a moment; the wait is still bounded
          for (int tries = 0; tries < 100; ++tries) {
            if (waitpid(child, nullptr, WNOHANG) != 0) {
              break;
            }
            std::this_thread::sleep_for(10ms);
          }
          return -1;
        }
        std::this_thread::sleep_for(10ms);
      }
    }
  }  // namespace detail
}  // namespace platf::permissions
