/**
 * @file src/platform/linux/virtual_display/virtual_display.cpp
 * @brief Linux virtual display facade: picks the backend, tracks live displays in a state file.
 */
#include "virtual_display.h"

#include "edid.h"

#include "src/logging.h"
#include "src/platform/linux/misc.h"

#include <algorithm>
#include <chrono>
#include <cerrno>
#include <cstddef>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <regex>
#include <sstream>
#include <string>
#include <system_error>
#include <thread>
#include <vector>

#include <fcntl.h>
#include <pwd.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

using namespace std::literals;

namespace platf::vdisplay {

  std::string_view to_string(backend_e backend) {
    switch (backend) {
      case backend_e::headless:
        return "headless"sv;
      case backend_e::kms:
        return "kms"sv;
      case backend_e::none:
        break;
    }
    return "none"sv;
  }

  std::string state_file_path() {
    // $XDG_RUNTIME_DIR is used only when it is an absolute path to a real directory (not a symlink),
    // owned by us and not writable by group/others. Otherwise the state lives under $HOME.
    // /tmp is never used: a predictable name there could be planted by another local user.
    const char *runtime = std::getenv("XDG_RUNTIME_DIR");
    if (runtime != nullptr && runtime[0] == '/') {
      struct stat st {};
      if (::lstat(runtime, &st) == 0 && S_ISDIR(st.st_mode) && st.st_uid == getuid() && (st.st_mode & (S_IWGRP | S_IWOTH)) == 0) {
        return std::string(runtime) + "/apollo-vdisplay.state";
      }
    }

    std::string home;
    const char *home_env = std::getenv("HOME");
    if (home_env != nullptr && home_env[0] == '/') {
      home = home_env;
    } else if (const struct passwd *entry = getpwuid(getuid()); entry != nullptr && entry->pw_dir != nullptr && entry->pw_dir[0] == '/') {
      home = entry->pw_dir;
    }
    if (home.empty()) {
      return {};
    }

    const std::filesystem::path dir = std::filesystem::path(home) / ".config" / "sunshine";
    std::error_code ec;
    if (std::filesystem::create_directories(dir, ec) && !ec) {
      // Only a directory we just created gets 0700.
      std::filesystem::permissions(dir, std::filesystem::perms::owner_all, ec);
    }
    return (dir / "apollo-vdisplay.state").string();
  }

  namespace {

    /**
     * @brief True if nothing exists at path (an empty path counts as missing). Does not follow symlinks.
     */
    bool state_file_missing(const std::string &path) {
      struct stat st {};
      return path.empty() || (::lstat(path.c_str(), &st) != 0 && errno == ENOENT);
    }

    /**
     * @brief True only for a regular file (symlinks fail), owned by us, not group/other-writable.
     */
    bool state_file_trusted(const std::string &path) {
      struct stat st {};
      if (path.empty() || ::lstat(path.c_str(), &st) != 0) {
        return false;
      }
      return S_ISREG(st.st_mode) && st.st_uid == getuid() && (st.st_mode & (S_IWGRP | S_IWOTH)) == 0;
    }

    bool write_all(int fd, const std::string &data) {
      std::size_t done = 0;
      while (done < data.size()) {
        const ssize_t written = ::write(fd, data.data() + done, data.size() - done);
        if (written < 0) {
          if (errno == EINTR) {
            continue;
          }
          return false;
        }
        done += static_cast<std::size_t>(written);
      }
      return true;
    }

    std::string read_first_line(const std::string &path) {
      std::ifstream file(path);
      std::string line;
      if (!file || !std::getline(file, line)) {
        return {};
      }
      return line;
    }

    std::string install_hint() {
      return "Run the Apollo AppImage once with --install to set up the virtual display helper.";
    }

    std::vector<std::string> read_state() {
      std::vector<std::string> lines;
      const auto path = state_file_path();
      if (path.empty()) {
        return lines;
      }

      // Open without following symlinks, then check the opened file itself: no check-then-open window.
      const int fd = ::open(path.c_str(), O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
      if (fd < 0) {
        if (errno != ENOENT) {
          BOOST_LOG(warning) << "Ignoring untrusted virtual display state file "sv << path;
        }
        return lines;
      }

      struct stat st {};
      if (::fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_uid != getuid() || (st.st_mode & (S_IWGRP | S_IWOTH)) != 0) {
        ::close(fd);
        BOOST_LOG(warning) << "Ignoring untrusted virtual display state file "sv << path;
        return lines;
      }

      std::string content;
      bool ok = true;
      try {
        char buffer[4096];
        while (true) {
          const ssize_t n = ::read(fd, buffer, sizeof(buffer));
          if (n < 0) {
            if (errno == EINTR) {
              continue;
            }
            ok = false;
            break;
          }
          if (n == 0) {
            break;
          }
          content.append(buffer, static_cast<std::size_t>(n));
        }
      } catch (...) {
        ok = false;
      }
      ::close(fd);

      if (!ok) {
        BOOST_LOG(warning) << "Ignoring untrusted virtual display state file "sv << path;
        return lines;
      }

      std::istringstream in(content);
      std::string line;
      while (std::getline(in, line)) {
        if (!line.empty()) {
          lines.push_back(line);
        }
      }
      return lines;
    }

    void append_state(const std::string &line) {
      try {
        const auto path = state_file_path();
        if (path.empty()) {
          return;
        }
        if (!state_file_missing(path) && !state_file_trusted(path)) {
          BOOST_LOG(warning) << "Ignoring untrusted virtual display state file "sv << path;
          return;
        }
        // O_NOFOLLOW: never write through a symlink. 0600 applies when the file is created.
        const int fd = ::open(path.c_str(), O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (fd < 0) {
          BOOST_LOG(warning) << "Virtual display: could not open the state file for writing"sv;
          return;
        }
        const bool ok = write_all(fd, line + '\n');
        ::close(fd);
        if (!ok) {
          BOOST_LOG(warning) << "Virtual display: could not write the state file"sv;
        }
      } catch (...) {
        BOOST_LOG(warning) << "Virtual display: could not write the state file"sv;
      }
    }

    void remove_state(const std::string &line) {
      try {
        const auto path = state_file_path();
        if (path.empty() || state_file_missing(path)) {
          return;
        }
        if (!state_file_trusted(path)) {
          BOOST_LOG(warning) << "Ignoring untrusted virtual display state file "sv << path;
          return;
        }

        std::vector<std::string> kept;
        for (const auto &entry : read_state()) {
          if (entry != line) {
            kept.push_back(entry);
          }
        }

        std::error_code ec;
        if (kept.empty()) {
          std::filesystem::remove(path, ec);
          return;
        }

        // Rewrite a temporary file, then rename it over the original.
        const std::string tmp = path + ".tmp";
        const int fd = ::open(tmp.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (fd < 0) {
          BOOST_LOG(warning) << "Virtual display: could not rewrite the state file"sv;
          return;
        }
        std::string data;
        for (const auto &entry : kept) {
          data += entry + '\n';
        }
        const bool ok = write_all(fd, data);
        ::close(fd);
        if (!ok) {
          ::unlink(tmp.c_str());
          BOOST_LOG(warning) << "Virtual display: could not rewrite the state file"sv;
          return;
        }
        std::filesystem::rename(tmp, path, ec);
        if (ec) {
          ::unlink(tmp.c_str());
          BOOST_LOG(warning) << "Virtual display: could not rewrite the state file"sv;
        }
      } catch (...) {
        BOOST_LOG(warning) << "Virtual display: could not update the state file"sv;
      }
    }

  }  // namespace

  backend_e probe() {
    const auto desktop = compositor::detect();

    if (compositor::supports_headless(desktop) && platf::wayland_capture_active()) {
      BOOST_LOG(info) << "Virtual display: using native headless outputs of "sv << compositor::to_string(desktop);
      return backend_e::headless;
    }

    if (!kms::helper_available()) {
      BOOST_LOG(warning) << "Virtual display: helper not available. "sv << install_hint();
      return backend_e::none;
    }

    const auto connector = kms::pick_free_connector(kms::list_connectors());
    if (!connector) {
      BOOST_LOG(warning) << "Virtual display: no free connector (GPU driver without EDID override support, or every port is in use)"sv;
      return backend_e::none;
    }

    BOOST_LOG(info) << "Virtual display: will use connector "sv << connector->card << '-' << connector->name << " (driver "sv << connector->driver << ") on "sv << compositor::to_string(desktop);
    return backend_e::kms;
  }

  std::optional<session_t> create(const request_t &request) {
    const auto desktop = compositor::detect();
    const std::string mode = compositor::format_mode(request.width, request.height, request.refresh_millihz);
    BOOST_LOG(info) << "Virtual display: creating "sv << mode << " on "sv << compositor::to_string(desktop);

    if (compositor::supports_headless(desktop) && platf::wayland_capture_active()) {
      std::string reason;
      const auto name = compositor::create_headless(desktop, request.width, request.height, request.refresh_millihz, reason);
      if (name) {
        session_t session;
        session.backend = backend_e::headless;
        session.desktop = desktop;
        session.output_name = *name;
        append_state("headless " + std::string(compositor::to_string(desktop)) + " " + *name);
        BOOST_LOG(info) << "Virtual display ready: "sv << *name << " (headless "sv << compositor::to_string(desktop) << ")"sv;
        return session;
      }
      BOOST_LOG(warning) << "Virtual display: headless output failed, falling back to KMS: "sv << reason;
    }

    if (!kms::helper_available()) {
      BOOST_LOG(warning) << "Virtual display: helper not available. "sv << install_hint();
      return std::nullopt;
    }

    const auto connector = kms::pick_free_connector(kms::list_connectors());
    if (!connector) {
      BOOST_LOG(warning) << "Virtual display: no free connector (GPU driver without EDID override support, or every port is in use)"sv;
      return std::nullopt;
    }

    const auto edid_bytes = edid::generate(edid::params_t {
      request.width,
      request.height,
      request.refresh_millihz,
      request.client_name.empty() ? std::string("Apollo") : request.client_name,
      request.client_uid,
    });
    if (edid_bytes.empty()) {
      BOOST_LOG(warning) << "EDID could not describe "sv << mode << "; the desktop will use the kernel fallback modes"sv;
    } else if (edid::cvt_rb2(request.width, request.height, request.refresh_millihz).pixel_clock_khz > edid::dtd_max_pixel_clock_khz) {
      BOOST_LOG(warning) << "Virtual display: "sv << mode << " needs a pixel clock above 655.35 MHz, which an EDID cannot describe; the monitor gets a lower refresh rate"sv;
    }

    const std::string state = "kms " + connector->card + " " + connector->name;
    append_state(state);

    std::string reason;
    if (!kms::attach(*connector, edid_bytes, reason)) {
      BOOST_LOG(error) << "Virtual display: attach failed on "sv << connector->name << ": "sv << reason;
      std::string ignored;
      kms::detach(*connector, ignored);
      remove_state(state);
      return std::nullopt;
    }

    if (!compositor::configure_output(desktop, connector->name, request.width, request.height, request.refresh_millihz, reason)) {
      BOOST_LOG(warning) << "Virtual display: could not configure output "sv << connector->name << ": "sv << reason;
    }

    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(3);
    bool enabled = false;
    while (true) {
      if (read_first_line(connector->sysfs_path + "/enabled") == "enabled") {
        enabled = true;
        break;
      }
      if (std::chrono::steady_clock::now() >= deadline) {
        break;
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(100));
    }
    if (!enabled) {
      BOOST_LOG(warning) << "Virtual display: "sv << connector->name << " is not reported as enabled yet; continuing"sv;
    }

    session_t session;
    session.backend = backend_e::kms;
    session.desktop = desktop;
    session.output_name = connector->name;
    session.connector = *connector;
    BOOST_LOG(info) << "Virtual display ready: "sv << connector->name << " ("sv << connector->card << ", "sv << connector->driver << ")"sv;
    return session;
  }

  void remove(const session_t &session) {
    switch (session.backend) {
      case backend_e::headless: {
        const std::string state = "headless " + std::string(compositor::to_string(session.desktop)) + " " + session.output_name;
        std::string reason;
        if (compositor::remove_headless(session.desktop, session.output_name, reason)) {
          BOOST_LOG(info) << "Virtual display removed: "sv << session.output_name;
        } else {
          BOOST_LOG(warning) << "Virtual display: could not remove "sv << session.output_name << ": "sv << reason;
        }
        remove_state(state);
        break;
      }
      case backend_e::kms: {
        const std::string state = "kms " + session.connector.card + " " + session.connector.name;
        std::string reason;
        if (kms::detach(session.connector, reason)) {
          BOOST_LOG(info) << "Virtual display removed: "sv << session.connector.name;
          remove_state(state);
        } else {
          // Keep the state line, so the next start of Apollo tries again (cleanup_stale)
          BOOST_LOG(warning) << "Virtual display: could not detach "sv << session.connector.name << ": "sv << reason << "; Apollo tries again at its next start"sv;
        }
        break;
      }
      case backend_e::none:
        break;
    }
  }

  void cleanup_stale() {
    const auto path = state_file_path();
    const auto lines = read_state();
    std::vector<std::string> failed;
    for (const auto &line : lines) {
      std::istringstream in(line);
      std::string kind;
      std::string first;
      std::string second;
      std::string extra;
      if (!(in >> kind >> first >> second) || (in >> extra)) {
        BOOST_LOG(warning) << "Virtual display: skipping malformed state line: "sv << line;
        continue;
      }

      std::string reason;
      if (kind == "kms") {
        // These fields become sysfs paths and root helper arguments: accept only the exact shapes.
        static const std::regex card_pattern("^card[0-9]{1,3}$");
        static const std::regex connector_pattern("^[A-Za-z][A-Za-z0-9]*(-[A-Za-z])?-[0-9]{1,3}$");
        if (!std::regex_match(first, card_pattern) || !std::regex_match(second, connector_pattern)) {
          BOOST_LOG(warning) << "Virtual display: skipping invalid kms state line: "sv << line;
          continue;
        }

        kms::connector_t connector {};
        connector.card = first;
        connector.name = second;
        connector.sysfs_path = "/sys/class/drm/" + first + "-" + second;
        if (kms::detach(connector, reason)) {
          BOOST_LOG(info) << "Virtual display: cleaned up stale output "sv << first << '-' << second;
        } else {
          BOOST_LOG(warning) << "Virtual display: could not clean up stale output "sv << first << '-' << second << ": "sv << reason;
          failed.push_back(line);
        }
      } else if (kind == "headless") {
        if (!compositor::valid_output_name(second)) {
          BOOST_LOG(warning) << "Virtual display: skipping invalid headless state line: "sv << line;
          continue;
        }

        const auto desktop = compositor::detect();
        if (std::string(compositor::to_string(desktop)) == first) {
          if (compositor::remove_headless(desktop, second, reason)) {
            BOOST_LOG(info) << "Virtual display: cleaned up stale headless output "sv << second;
          } else {
            BOOST_LOG(warning) << "Virtual display: could not clean up stale headless output "sv << second << ": "sv << reason;
          }
        } else {
          BOOST_LOG(warning) << "Virtual display: stale headless output "sv << second << " belongs to "sv << first << ", not to the running desktop; skipped"sv;
        }
      } else {
        BOOST_LOG(warning) << "Virtual display: skipping unknown state line: "sv << line;
      }
    }

    // Change the state file only when it is ours; an untrusted one is left alone (read_state warned).
    if (path.empty() || state_file_missing(path) || !state_file_trusted(path)) {
      return;
    }
    // Keep only the outputs that could not be detached, so the next start tries again.
    for (const auto &line : lines) {
      if (std::find(failed.begin(), failed.end(), line) == failed.end()) {
        remove_state(line);
      }
    }
  }

}  // namespace platf::vdisplay
