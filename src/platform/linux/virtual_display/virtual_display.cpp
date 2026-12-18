/**
 * @file src/platform/linux/virtual_display/virtual_display.cpp
 * @brief Linux virtual display facade: picks the backend, tracks live displays in a state file.
 */
#include "virtual_display.h"

#include "edid.h"

#include "src/logging.h"
#include "src/platform/linux/misc.h"

#include <chrono>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <string>
#include <thread>
#include <unistd.h>
#include <vector>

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
    const char *runtime = std::getenv("XDG_RUNTIME_DIR");
    if (runtime != nullptr && *runtime != '\0') {
      return std::string(runtime) + "/apollo-vdisplay.state";
    }
    return "/tmp/apollo-vdisplay-" + std::to_string(getuid()) + ".state";
  }

  namespace {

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
      try {
        std::ifstream file(state_file_path());
        std::string line;
        while (std::getline(file, line)) {
          if (!line.empty()) {
            lines.push_back(line);
          }
        }
      } catch (...) {
        BOOST_LOG(warning) << "Virtual display: could not read the state file"sv;
      }
      return lines;
    }

    void append_state(const std::string &line) {
      try {
        std::ofstream file(state_file_path(), std::ios::app);
        if (!file) {
          BOOST_LOG(warning) << "Virtual display: could not open the state file for writing"sv;
          return;
        }
        file << line << '\n';
      } catch (...) {
        BOOST_LOG(warning) << "Virtual display: could not write the state file"sv;
      }
    }

    void remove_state(const std::string &line) {
      try {
        const auto path = state_file_path();
        std::vector<std::string> kept;
        for (const auto &entry : read_state()) {
          if (entry != line) {
            kept.push_back(entry);
          }
        }

        if (kept.empty()) {
          std::error_code ec;
          std::filesystem::remove(path, ec);
          return;
        }

        std::ofstream file(path, std::ios::trunc);
        if (!file) {
          BOOST_LOG(warning) << "Virtual display: could not rewrite the state file"sv;
          return;
        }
        for (const auto &entry : kept) {
          file << entry << '\n';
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
        } else {
          BOOST_LOG(warning) << "Virtual display: could not detach "sv << session.connector.name << ": "sv << reason;
        }
        remove_state(state);
        break;
      }
      case backend_e::none:
        break;
    }
  }

  void cleanup_stale() {
    const auto lines = read_state();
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
        kms::connector_t connector {};
        connector.card = first;
        connector.name = second;
        connector.sysfs_path = "/sys/class/drm/" + first + "-" + second;
        if (kms::detach(connector, reason)) {
          BOOST_LOG(info) << "Virtual display: cleaned up stale output "sv << first << '-' << second;
        } else {
          BOOST_LOG(warning) << "Virtual display: could not clean up stale output "sv << first << '-' << second << ": "sv << reason;
        }
      } else if (kind == "headless") {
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

    std::error_code ec;
    std::filesystem::remove(state_file_path(), ec);
  }

}  // namespace platf::vdisplay
