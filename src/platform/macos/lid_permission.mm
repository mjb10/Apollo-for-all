/**
 * @file src/platform/macos/lid_permission.mm
 * @brief Asks once for the administrator permission that keeps the Mac awake with the lid closed. See lid_permission.h.
 *
 * Manual reference counting (no ARC): the objects created here are released by the code that created them.
 */

// standard includes
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <string>
#include <system_error>
#include <thread>

// platform includes
#include <Foundation/Foundation.h>
#include <mach-o/dyld.h>
#include <unistd.h>

// local includes
#include "src/entry_handler.h"
#include "src/globals.h"
#include "src/logging.h"
#include "src/platform/macos/lid_permission.h"
#include "src/platform/macos/permissions.h"
#include "src/platform/macos/power.h"

using namespace std::literals;

namespace platf::lid_permission {
  namespace fs = std::filesystem;

  namespace {

    /**
     * @brief Path of this executable, needed to run it again with request_flag.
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
     * @brief Whether this process runs inside an app bundle.
     * @return false if the bundle identifier is missing.
     */
    bool has_bundle_id() {
      return [[NSBundle mainBundle] bundleIdentifier] != nil;
    }
  }  // namespace

  void request(const fs::path &file) {
    // Apollo opened by another program (a terminal, for example): that program's answer is the one that counts
    if (getppid() != 1 || !has_bundle_id()) {
      return;
    }

    // Only a Mac with a lid needs it
    if (power::lid() == power::lid_e::none) {
      return;
    }

    // Already asked: the user said no, or it failed before
    if (!permissions::detail::load(file).empty()) {
      return;
    }

    // Already installed
    std::error_code ec;
    if (fs::exists(detail::rule_path(getuid()), ec)) {
      return;
    }

    auto path = executable_path();
    if (path.empty()) {
      return;
    }
    auto shutdown_event = mail::man->event<bool>(mail::shutdown);

    std::thread([shutdown_event, path, file]() {
      BOOST_LOG(info) << "Asking for the administrator permission that keeps the Mac awake with the lid closed"sv;
      int code = permissions::detail::run({path, detail::request_flag}, 10min);

      // Apollo is closing: do not log or save anything anymore
      if (shutdown_event->peek()) {
        return;
      }

      if (code == 0) {
        BOOST_LOG(info) << "The Mac will also stay awake with the lid closed when the charger is unplugged"sv;
      } else if (code == 2) {
        BOOST_LOG(info) << "The administrator permission was declined. Delete "sv << file.string() << " to be asked again"sv;
        permissions::detail::save(file, "declined");
      } else {
        BOOST_LOG(warning) << "Could not install the administrator permission. Delete "sv << file.string() << " to be asked again"sv;
        permissions::detail::save(file, "failed");
      }
    }).detach();
  }

  int install() {
    @autoreleasepool {
      uid_t uid = getuid();
      if (uid == 0) {
        return 1;
      }

      NSString *first = [[NSLocale preferredLanguages] firstObject];
      std::string language = first != nil ? std::string([first UTF8String]) : std::string();

      auto source = detail::apple_script(detail::install_script(uid), detail::prompt_text(language));
      NSAppleScript *script = [[NSAppleScript alloc] initWithSource:[NSString stringWithUTF8String:source.c_str()]];
      if (script == nil) {
        return 1;
      }

      NSDictionary *error = nil;
      [script executeAndReturnError:&error];
      int result = 0;
      if (error != nil) {
        NSNumber *number = error[NSAppleScriptErrorNumber];
        result = (number != nil && [number intValue] == -128) ? 2 : 1;
      }
      [script release];
      return result;
    }
  }

  namespace detail {

    bool is_request(int argc, const char *const argv[]) {
      return argc == 2 && argv != nullptr && argv[1] != nullptr && std::strcmp(argv[1], request_flag) == 0;
    }

    std::string rule_path(unsigned int uid) {
      return "/etc/sudoers.d/apollo-lid-" + std::to_string(uid);
    }

    std::string rule(unsigned int uid) {
      std::string user = "#" + std::to_string(uid);
      return "# Lets Apollo keep this Mac awake with the lid closed while streaming. Delete this file to undo it.\n" +
             user + " ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0\n";
    }

    std::string install_script(unsigned int uid) {
      std::string rule_text = rule(uid);
      auto newline = rule_text.find('\n');
      std::string line1 = rule_text.substr(0, newline);
      std::string line2 = rule_text.substr(newline + 1, rule_text.size() - newline - 2);

      return "set -e; f=$(/usr/bin/mktemp /etc/sudoers.d/.apollo-lid.XXXXXX); "
             "trap '/bin/rm -f \"$f\"' EXIT; "
             "/usr/bin/printf '%s\\n' '" + line1 + "' '" + line2 + "' > \"$f\"; "
             "/usr/sbin/visudo -cqf \"$f\"; "
             "/usr/sbin/chown root:wheel \"$f\"; "
             "/bin/chmod 0440 \"$f\"; "
             "/bin/mv -f \"$f\" " + rule_path(uid);
    }

    std::string apple_script_quote(const std::string &text) {
      std::string quoted = "\"";
      for (char c : text) {
        if (c == '\\' || c == '"') {
          quoted += '\\';
        }
        quoted += c;
      }
      return quoted + "\"";
    }

    std::string apple_script(const std::string &shell, const std::string &prompt) {
      return "do shell script " + apple_script_quote(shell) + " with prompt " + apple_script_quote(prompt) + " with administrator privileges";
    }

    std::string prompt_text(const std::string &language) {
      if (language.compare(0, 2, "es") == 0) {
        return "Apollo necesita permiso de administrador para que la Mac siga despierta con la tapa cerrada mientras transmite, aunque se desenchufe el cargador. Se pide una sola vez.";
      }
      return "Apollo needs administrator permission to keep this Mac awake with the lid closed while streaming, even if the charger is unplugged. It is asked only once.";
    }
  }  // namespace detail
}  // namespace platf::lid_permission
