/**
 * @file src/platform/linux/virtual_display/kms_connector.cpp
 * @brief Implementation of kms_connector.h.
 */
#include "kms_connector.h"

#include "src/platform/child_wait.h"

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <regex>
#include <string>
#include <system_error>
#include <thread>
#include <tuple>

#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <sys/wait.h>
#include <unistd.h>

namespace platf::vdisplay::kms {

  namespace fs = std::filesystem;

  namespace {

    using steady_clock = std::chrono::steady_clock;
    using namespace std::chrono_literals;

    const std::regex &entry_regex() {
      static const std::regex re(R"(^card([0-9]+)-(.+)$)");
      return re;
    }

    const std::regex &pci_regex() {
      static const std::regex re(R"(^[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-9]$)");
      return re;
    }

    std::string trim(const std::string &s) {
      const auto first = s.find_first_not_of(" \t\r\n");
      if (first == std::string::npos) {
        return {};
      }
      const auto last = s.find_last_not_of(" \t\r\n");
      return s.substr(first, last - first + 1);
    }

    // First line of a sysfs attribute, trimmed. Empty on any error.
    std::string read_first_line(const fs::path &file) {
      std::ifstream in(file);
      std::string line;
      if (!in || !std::getline(in, line)) {
        return {};
      }
      return trim(line);
    }

    // Saturating decimal parse; stops at the first non-digit.
    std::size_t parse_number(const std::string &s) {
      std::size_t value = 0;
      for (const char c : s) {
        if (c < '0' || c > '9') {
          break;
        }
        value = std::min<std::size_t>(value * 10 + static_cast<std::size_t>(c - '0'), 1000000000);
      }
      return value;
    }

    std::size_t card_number(const std::string &card) {
      return card.size() > 4 ? parse_number(card.substr(4)) : 0;
    }

    // "HDMI-A-1" -> 1, "DP-2" -> 2. 0 if there is no trailing number.
    std::size_t connector_number(const std::string &name) {
      const auto pos = name.rfind('-');
      return pos == std::string::npos ? 0 : parse_number(name.substr(pos + 1));
    }

    // "HDMI-A-1" -> "HDMI-A", "eDP-1" -> "eDP". The name itself if it has no "-<number>" suffix.
    std::string connector_type(const std::string &name) {
      const auto pos = name.rfind('-');
      if (pos == std::string::npos || pos == 0 || pos + 1 >= name.size()) {
        return name;
      }
      if (name.find_first_not_of("0123456789", pos + 1) != std::string::npos) {
        return name;
      }
      return name.substr(0, pos);
    }

    int type_rank(const std::string &type) {
      static const std::vector<std::string> order = {"HDMI-A", "HDMI-B", "DVI-D", "DVI-I", "DP", "DVI-A", "VGA"};
      const auto it = std::find(order.begin(), order.end(), type);
      return it == order.end() ? static_cast<int>(order.size()) : static_cast<int>(it - order.begin());
    }

    bool is_excluded_type(const std::string &type) {
      static const std::vector<std::string> excluded = {
        "eDP", "LVDS", "DSI", "DPI", "Writeback", "Virtual", "Unknown", "SPI", "USB", "TV", "SVIDEO", "Composite", "Component", "9PinDIN"
      };
      return std::find(excluded.begin(), excluded.end(), type) != excluded.end();
    }

    std::string to_hex(const std::vector<std::uint8_t> &bytes) {
      static constexpr char digits[] = "0123456789abcdef";
      std::string out;
      out.reserve(bytes.size() * 2);
      for (const std::uint8_t b : bytes) {
        out.push_back(digits[b >> 4]);
        out.push_back(digits[b & 0x0F]);
      }
      return out;
    }

    bool is_executable(const char *path) {
      return path && *path && access(path, X_OK) == 0;
    }
  }  // namespace

  std::vector<connector_t> list_connectors(const std::string &sysfs_root) {
    std::vector<connector_t> result;
    try {
      std::error_code ec;
      fs::directory_iterator it(sysfs_root, ec);
      if (ec) {
        return result;
      }
      const fs::directory_iterator end;
      for (; it != end; it.increment(ec)) {
        if (ec) {
          break;
        }
        const std::string name = it->path().filename().string();
        std::smatch m;
        if (!std::regex_match(name, m, entry_regex())) {
          continue;
        }

        connector_t c;
        c.card = name.substr(0, name.find('-'));
        c.name = m[2].str();
        c.sysfs_path = (fs::path(sysfs_root) / name).string();

        const fs::path card_dir = fs::path(sysfs_root) / c.card;

        std::error_code link_ec;
        const fs::path driver_link = fs::read_symlink(card_dir / "device" / "driver", link_ec);
        if (!link_ec) {
          c.driver = driver_link.filename().string();
        }

        std::error_code canon_ec;
        const fs::path device = fs::canonical(card_dir / "device", canon_ec);
        if (!canon_ec) {
          const std::string slot = device.filename().string();
          if (std::regex_match(slot, pci_regex())) {
            c.pci_slot = slot;
          }
        }

        c.connected = read_first_line(fs::path(c.sysfs_path) / "status") == "connected";
        result.push_back(std::move(c));
      }
    } catch (const std::exception &) {
      // Keep whatever was collected so far; this function must not throw.
    }

    std::sort(result.begin(), result.end(), [](const connector_t &a, const connector_t &b) {
      const auto ca = card_number(a.card);
      const auto cb = card_number(b.card);
      if (ca != cb) {
        return ca < cb;
      }
      return a.name < b.name;
    });
    return result;
  }

  bool driver_supports_edid_override(const std::string &driver) {
    return driver != "nvidia";
  }

  std::optional<connector_t> pick_free_connector(const std::vector<connector_t> &connectors, const std::string &preferred_card) {
    // Lower tuple wins: not on the preferred card, type rank, card number, connector number.
    const auto rank_of = [&preferred_card](const connector_t &c) {
      const int off_preferred = (!preferred_card.empty() && c.card != preferred_card) ? 1 : 0;
      return std::make_tuple(off_preferred, type_rank(connector_type(c.name)), card_number(c.card), connector_number(c.name));
    };

    std::optional<connector_t> best;
    for (const auto &c : connectors) {
      if (c.connected) {
        continue;
      }
      if (is_excluded_type(connector_type(c.name))) {
        continue;
      }
      if (!driver_supports_edid_override(c.driver)) {
        continue;
      }
      if (!best || rank_of(c) < rank_of(*best)) {
        best = c;
      }
    }
    return best;
  }

  std::string find_helper() {
    const char *env = std::getenv("APOLLO_VDISPLAY_HELPER");
    if (is_executable(env)) {
      return env;
    }
    static const char *const installed[] = {
      "/usr/local/libexec/apollo/apollo-vdisplay-helper",
      "/usr/libexec/apollo/apollo-vdisplay-helper",
    };
    for (const char *path : installed) {
      if (is_executable(path)) {
        return path;
      }
    }
    return {};
  }

  helper_result_t run_helper(const std::vector<std::string> &args, std::chrono::milliseconds timeout) {
    const std::string helper = find_helper();
    if (helper.empty()) {
      return {-1, "helper not found"};
    }

    std::vector<std::string> cmd;
    if (geteuid() == 0) {
      cmd = {helper};
    } else {
      cmd = {"sudo", "-n", helper};
    }
    cmd.insert(cmd.end(), args.begin(), args.end());

    std::vector<char *> argv;
    argv.reserve(cmd.size() + 1);
    for (auto &s : cmd) {
      argv.push_back(s.data());
    }
    argv.push_back(nullptr);

    // Until the child is collected below, keep the process reaper (proc::proc_t::running) from taking it
    std::shared_lock<std::shared_mutex> child_wait(platf::child_wait_mutex());

    int pipefd[2];
    if (pipe2(pipefd, O_CLOEXEC) != 0) {
      return {-1, std::string("pipe2 failed: ") + std::strerror(errno)};
    }

    const pid_t pid = fork();
    if (pid < 0) {
      const std::string msg = std::string("fork failed: ") + std::strerror(errno);
      close(pipefd[0]);
      close(pipefd[1]);
      return {-1, msg};
    }

    if (pid == 0) {
      // Child: only the calls needed before exec.
      setpgid(0, 0);
      const int devnull = open("/dev/null", O_RDONLY | O_CLOEXEC);
      if (devnull >= 0) {
        dup2(devnull, STDIN_FILENO);
      }
      dup2(pipefd[1], STDOUT_FILENO);
      dup2(pipefd[1], STDERR_FILENO);
      execvp(argv[0], argv.data());
      static const char msg[] = "cannot execute helper\n";
      (void) !write(STDERR_FILENO, msg, sizeof(msg) - 1);
      _exit(127);
    }

    // Parent. Both sides call setpgid so the group exists whichever runs first.
    close(pipefd[1]);
    setpgid(pid, pid);

    std::string output;
    const auto deadline = steady_clock::now() + timeout;
    char buf[4096];
    while (true) {
      const auto remaining = std::chrono::duration_cast<std::chrono::milliseconds>(deadline - steady_clock::now());
      if (remaining.count() <= 0) {
        break;
      }
      pollfd pfd {};
      pfd.fd = pipefd[0];
      pfd.events = POLLIN;
      const int rc = poll(&pfd, 1, static_cast<int>(remaining.count()));
      if (rc < 0) {
        if (errno == EINTR) {
          continue;
        }
        break;
      }
      if (rc == 0) {
        break;  // timeout
      }
      const ssize_t n = read(pipefd[0], buf, sizeof(buf));
      if (n < 0) {
        if (errno == EINTR) {
          continue;
        }
        break;
      }
      if (n == 0) {
        break;  // EOF: the child closed its output
      }
      output.append(buf, static_cast<std::size_t>(n));
    }
    close(pipefd[0]);

    // Wait for the child until the deadline (it may have closed its output and still be running).
    int status = 0;
    bool reaped = false;
    while (true) {
      const pid_t r = waitpid(pid, &status, WNOHANG);
      if (r == pid) {
        reaped = true;
        break;
      }
      if (r < 0 && errno != EINTR) {
        break;
      }
      if (steady_clock::now() >= deadline) {
        break;
      }
      std::this_thread::sleep_for(10ms);
    }

    if (!reaped) {
      kill(-pid, SIGKILL);
      kill(pid, SIGKILL);
      waitpid(pid, &status, 0);
      output += "helper timed out\n";
      return {-1, output};
    }

    int code = -1;
    if (WIFEXITED(status)) {
      code = WEXITSTATUS(status);
    } else if (WIFSIGNALED(status)) {
      code = 128 + WTERMSIG(status);
    }
    return {code, output};
  }

  bool helper_available() {
    return !find_helper().empty() && run_helper({"check"}).exit_code == 0;
  }

  bool wait_for_status(const connector_t &connector, bool connected, std::chrono::milliseconds timeout) {
    const auto deadline = steady_clock::now() + timeout;
    const fs::path status_file = fs::path(connector.sysfs_path) / "status";
    while (true) {
      const bool is_connected = read_first_line(status_file) == "connected";
      if (is_connected == connected) {
        return true;
      }
      if (steady_clock::now() >= deadline) {
        return false;
      }
      std::this_thread::sleep_for(100ms);
    }
  }

  bool attach(const connector_t &connector, const std::vector<std::uint8_t> &edid, std::string &error, std::chrono::milliseconds timeout) {
    const std::string hex = edid.empty() ? std::string("none") : to_hex(edid);
    const auto result = run_helper({"attach", connector.card, connector.name, hex});
    if (result.exit_code != 0) {
      error = "helper attach failed (exit " + std::to_string(result.exit_code) + "): " + trim(result.output);
      return false;
    }
    if (!wait_for_status(connector, true, timeout)) {
      error = "connector " + connector.name + " did not become connected";
      return false;
    }
    error.clear();
    return true;
  }

  bool detach(const connector_t &connector, std::string &error, std::chrono::milliseconds timeout) {
    const auto result = run_helper({"detach", connector.card, connector.name});
    if (result.exit_code != 0) {
      error = "helper detach failed (exit " + std::to_string(result.exit_code) + "): " + trim(result.output);
      return false;
    }
    if (!wait_for_status(connector, false, timeout)) {
      error = "connector " + connector.name + " did not become disconnected";
      return false;
    }
    error.clear();
    return true;
  }

}  // namespace platf::vdisplay::kms
