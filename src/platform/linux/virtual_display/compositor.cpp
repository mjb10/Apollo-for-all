/**
 * @file src/platform/linux/virtual_display/compositor.cpp
 * @brief Talk to the running compositor / X server to create or configure outputs.
 */
#include "src/platform/linux/virtual_display/compositor.h"

#include "src/platform/child_wait.h"
#include "src/platform/linux/virtual_display/edid.h"

#include <algorithm>
#include <cerrno>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <poll.h>
#include <regex>
#include <set>
#include <signal.h>
#include <sstream>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

namespace platf::vdisplay::compositor {

  namespace {

    constexpr int rc_not_found = 127;

    struct cmd_result_t {
      int rc = -1;  ///< Exit code; 127 = not found; -1 = timeout, spawn failure or signalled.
      std::string out;  ///< stdout + stderr.
    };

    bool env_set(const char *name) {
      const char *value = std::getenv(name);
      return value != nullptr && *value != '\0';
    }

    std::string env_value(const char *name) {
      const char *value = std::getenv(name);
      return value ? std::string(value) : std::string();
    }

    bool contains(const std::string &haystack, std::string_view needle) {
      return haystack.find(needle) != std::string::npos;
    }

    bool is_name_char(char c) {
      return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '.' || c == '-';
    }

    // True if `token` occurs in `text` as a whole name, not as the prefix of a longer one.
    bool contains_name(const std::string &text, const std::string &token) {
      for (std::size_t pos = text.find(token); pos != std::string::npos; pos = text.find(token, pos + 1)) {
        const bool left_ok = pos == 0 || !is_name_char(text[pos - 1]);
        const std::size_t end = pos + token.size();
        const bool right_ok = end >= text.size() || !is_name_char(text[end]);
        if (left_ok && right_ok) {
          return true;
        }
      }
      return false;
    }

    // Three-digit fractional part of v / 1000, e.g. 59940 -> "59.940", 60000 -> "60.000".
    std::string fixed3(std::uint32_t v) {
      std::string frac = std::to_string(v % 1000);
      frac.insert(0, 3 - frac.size(), '0');
      return std::to_string(v / 1000) + "." + frac;
    }

    std::uint32_t rounded_hz(std::uint32_t refresh_millihz) {
      return (refresh_millihz + 500) / 1000;
    }

    bool valid_mode(std::uint32_t width, std::uint32_t height, std::uint32_t refresh_millihz) {
      return width > 0 && height > 0 && refresh_millihz > 0;
    }

    std::string join_argv(const std::vector<std::string> &argv) {
      std::string joined;
      for (const auto &arg : argv) {
        if (!joined.empty()) {
          joined += ' ';
        }
        joined += arg;
      }
      return joined;
    }

    std::string brief(const std::string &out) {
      std::string text = out.substr(0, 300);
      while (!text.empty() && (text.back() == '\n' || text.back() == '\r' || text.back() == ' ')) {
        text.pop_back();
      }
      return text;
    }

    cmd_result_t capture(const std::vector<std::string> &argv, std::chrono::milliseconds timeout = std::chrono::seconds(5)) {
      cmd_result_t result;
      result.rc = run(argv, &result.out, timeout);
      return result;
    }

    void set_failure(std::string &error, const std::vector<std::string> &argv, const cmd_result_t &result) {
      error = join_argv(argv);
      if (result.rc < 0) {
        error += " did not complete";
      } else {
        error += " failed (exit " + std::to_string(result.rc) + ")";
      }
      const std::string tail = brief(result.out);
      if (!tail.empty()) {
        error += ": " + tail;
      }
    }

    // True when the command succeeded or the tool is not installed (the desktop handles it).
    bool accept(const std::vector<std::string> &argv, const cmd_result_t &result, std::string &error) {
      if (result.rc == 0 || result.rc == rc_not_found) {
        return true;
      }
      set_failure(error, argv, result);
      return false;
    }

    bool step(const std::vector<std::string> &argv, std::string &error) {
      return accept(argv, capture(argv), error);
    }

    // hyprctl exits 0 even on errors, so success means it printed "ok".
    bool hypr_ok(const cmd_result_t &result) {
      return result.rc == 0 && contains(result.out, "ok");
    }

    void set_hypr_failure(std::string &error, const std::vector<std::string> &argv, const cmd_result_t &result) {
      if (result.rc != 0) {
        set_failure(error, argv, result);
      } else {
        error = join_argv(argv) + " did not report ok: " + brief(result.out);
      }
    }

    std::vector<std::string> parse_names(const std::string &json) {
      static const std::regex name_re(R"re("name"\s*:\s*"([^"]+)")re");
      std::vector<std::string> names;
      for (std::sregex_iterator it(json.begin(), json.end(), name_re), end; it != end; ++it) {
        names.push_back((*it)[1].str());
      }
      return names;
    }

    std::optional<std::string> create_sway(const std::string &mode, std::string &error) {
      const std::vector<std::string> list = {"swaymsg", "-t", "get_outputs", "-r"};
      const auto before = capture(list);
      if (before.rc != 0) {
        set_failure(error, list, before);
        return std::nullopt;
      }
      const auto before_names = parse_names(before.out);

      const std::vector<std::string> create = {"swaymsg", "create_output"};
      const auto created = capture(create);
      if (created.rc != 0) {
        set_failure(error, create, created);
        return std::nullopt;
      }

      const auto after = capture(list);
      if (after.rc != 0) {
        set_failure(error, list, after);
        return std::nullopt;
      }

      std::string name;
      for (const auto &candidate : parse_names(after.out)) {
        const bool is_new = std::find(before_names.begin(), before_names.end(), candidate) == before_names.end();
        if (is_new && candidate.rfind("HEADLESS-", 0) == 0 && valid_output_name(candidate)) {
          name = candidate;
          break;
        }
      }
      if (name.empty()) {
        error = "swaymsg create_output: no new HEADLESS output found";
        return std::nullopt;
      }

      const std::vector<std::string> set_mode = {"swaymsg", "output", name, "mode", "--custom", mode + "Hz"};
      const auto set = capture(set_mode);
      if (set.rc != 0) {
        set_failure(error, set_mode, set);
        // Do not leave a half-configured output behind.
        capture({"swaymsg", "output", name, "unplug"});
        return std::nullopt;
      }
      return name;
    }

    std::optional<std::string> create_hyprland(const std::string &mode, std::string &error) {
      const std::vector<std::string> monitors = {"hyprctl", "monitors", "all"};
      const auto list = capture(monitors);
      if (list.rc != 0) {
        set_failure(error, monitors, list);
        return std::nullopt;
      }

      std::string name;
      for (int n = 1; name.empty(); ++n) {
        const std::string candidate = "APOLLO-" + std::to_string(n);
        if (!contains_name(list.out, candidate)) {
          name = candidate;
        }
      }

      const std::vector<std::string> create = {"hyprctl", "output", "create", "headless", name};
      const auto created = capture(create);
      if (!hypr_ok(created)) {
        set_hypr_failure(error, create, created);
        return std::nullopt;
      }

      const std::vector<std::string> keyword = {"hyprctl", "keyword", "monitor", name + "," + mode + ",auto,1"};
      const auto set = capture(keyword);
      if (!hypr_ok(set)) {
        set_hypr_failure(error, keyword, set);
        capture({"hyprctl", "output", "remove", name});
        return std::nullopt;
      }
      return name;
    }

    // First output in `xrandr --query` (other than `name`) that is connected, or "".
    std::string first_other_connected(const std::string &query, const std::string &name) {
      std::istringstream lines(query);
      std::string line;
      while (std::getline(lines, line)) {
        if (line.empty() || line[0] == ' ' || line[0] == '\t') {
          continue;
        }
        std::istringstream tokens(line);
        std::string output_name;
        std::string state;
        tokens >> output_name >> state;
        if (output_name != name && state == "connected") {
          return output_name;
        }
      }
      return "";
    }

    // True if `mode` is listed in the mode block that `xrandr --query` prints under `output`.
    bool mode_listed(const std::string &query, const std::string &output, const std::string &mode) {
      std::istringstream lines(query);
      std::string line;
      bool in_block = false;
      while (std::getline(lines, line)) {
        if (line.empty()) {
          continue;
        }
        if (line[0] != ' ' && line[0] != '\t') {
          std::istringstream tokens(line);
          std::string output_name;
          tokens >> output_name;
          in_block = output_name == output;
          continue;
        }
        if (in_block) {
          std::istringstream tokens(line);
          std::string listed;
          tokens >> listed;
          if (listed == mode) {
            return true;
          }
        }
      }
      return false;
    }

    bool configure_niri(const std::string &name, const std::string &mode, std::string &error) {
      if (!step({"niri", "msg", "output", name, "on"}, error)) {
        return false;
      }
      const auto set = capture({"niri", "msg", "output", name, "mode", mode});
      if (set.rc == 0 || set.rc == rc_not_found) {
        return true;
      }
      return step({"niri", "msg", "output", name, "custom-mode", mode}, error);
    }

    bool configure_sway(const std::string &name, const std::string &mode, std::string &error) {
      return step({"swaymsg", "output", name, "enable", "mode", "--custom", mode + "Hz"}, error);
    }

    bool configure_hyprland(const std::string &name, const std::string &mode, std::string &error) {
      const std::vector<std::string> keyword = {"hyprctl", "keyword", "monitor", name + "," + mode + ",auto,1"};
      const auto set = capture(keyword);
      if (set.rc == rc_not_found) {
        return true;
      }
      if (!hypr_ok(set)) {
        set_hypr_failure(error, keyword, set);
        return false;
      }
      return true;
    }

    bool configure_kde(const std::string &name, std::uint32_t width, std::uint32_t height, std::uint32_t refresh_millihz, std::string &error) {
      const std::string target = "output." + name + ".mode." + std::to_string(width) + "x" + std::to_string(height) + "@" + std::to_string(rounded_hz(refresh_millihz));
      return step({"kscreen-doctor", "output." + name + ".enable", target}, error);
    }

    bool configure_x11(const std::string &name, std::uint32_t width, std::uint32_t height, std::uint32_t refresh_millihz, std::string &error) {
      const std::vector<std::string> query = {"xrandr", "--query"};
      const auto q = capture(query);
      if (q.rc == rc_not_found) {
        return true;
      }
      if (q.rc != 0) {
        set_failure(error, query, q);
        return false;
      }

      const std::string size = std::to_string(width) + "x" + std::to_string(height);
      if (mode_listed(q.out, name, size)) {
        return step({"xrandr", "--output", name, "--mode", size, "--rate", fixed3(refresh_millihz)}, error);
      }

      const std::string modeline = size + "_" + std::to_string(rounded_hz(refresh_millihz));
      if (!contains_name(q.out, modeline)) {
        const auto t = edid::cvt_rb2(width, height, refresh_millihz);
        const std::uint32_t h_sync_start = t.h_active + t.h_front_porch;
        const std::uint32_t h_sync_end = h_sync_start + t.h_sync;
        const std::uint32_t v_sync_start = t.v_active + t.v_front_porch;
        const std::uint32_t v_sync_end = v_sync_start + t.v_sync;
        const std::vector<std::string> newmode = {
          "xrandr",
          "--newmode",
          modeline,
          fixed3(t.pixel_clock_khz),
          std::to_string(t.h_active),
          std::to_string(h_sync_start),
          std::to_string(h_sync_end),
          std::to_string(t.h_total()),
          std::to_string(t.v_active),
          std::to_string(v_sync_start),
          std::to_string(v_sync_end),
          std::to_string(t.v_total()),
          t.h_sync_positive ? "+hsync" : "-hsync",
          t.v_sync_positive ? "+vsync" : "-vsync",
        };
        if (!step(newmode, error)) {
          return false;
        }
      }
      if (!step({"xrandr", "--addmode", name, modeline}, error)) {
        return false;
      }

      std::vector<std::string> set = {"xrandr", "--output", name, "--mode", modeline};
      const std::string other = first_other_connected(q.out, name);
      if (!other.empty()) {
        set.push_back("--right-of");
        set.push_back(other);
      }
      return step(set, error);
    }

  }  // namespace

  kind_e detect() {
    if (env_set("SWAYSOCK")) {
      return kind_e::sway;
    }
    if (env_set("HYPRLAND_INSTANCE_SIGNATURE")) {
      return kind_e::hyprland;
    }
    if (env_set("NIRI_SOCKET")) {
      return kind_e::niri;
    }
    const std::string desktop = env_value("XDG_CURRENT_DESKTOP");
    if (contains(desktop, "KDE")) {
      return kind_e::kde;
    }
    if (contains(desktop, "GNOME")) {
      return kind_e::gnome;
    }
    if (env_set("WAYLAND_DISPLAY")) {
      return kind_e::other_wayland;
    }
    if (env_set("DISPLAY")) {
      return kind_e::x11;
    }
    return kind_e::unknown;
  }

  std::string_view to_string(kind_e kind) {
    switch (kind) {
      case kind_e::sway:
        return "sway";
      case kind_e::hyprland:
        return "hyprland";
      case kind_e::niri:
        return "niri";
      case kind_e::kde:
        return "kde";
      case kind_e::gnome:
        return "gnome";
      case kind_e::other_wayland:
        return "wayland";
      case kind_e::x11:
        return "x11";
      case kind_e::unknown:
        break;
    }
    return "unknown";
  }

  bool supports_headless(kind_e kind) {
    return kind == kind_e::sway || kind == kind_e::hyprland;
  }

  std::optional<std::string> create_headless(kind_e kind, std::uint32_t width, std::uint32_t height, std::uint32_t refresh_millihz, std::string &error) {
    if (!supports_headless(kind)) {
      error = "headless outputs not supported on " + std::string(to_string(kind));
      return std::nullopt;
    }
    if (!valid_mode(width, height, refresh_millihz)) {
      error = "invalid mode";
      return std::nullopt;
    }

    const std::string mode = format_mode(width, height, refresh_millihz);
    if (kind == kind_e::sway) {
      return create_sway(mode, error);
    }
    return create_hyprland(mode, error);
  }

  bool remove_headless(kind_e kind, const std::string &output_name, std::string &error) {
    if (!valid_output_name(output_name)) {
      error = "invalid output name";
      return false;
    }

    std::vector<std::string> argv;
    switch (kind) {
      case kind_e::sway:
        argv = {"swaymsg", "output", output_name, "unplug"};
        break;
      case kind_e::hyprland:
        argv = {"hyprctl", "output", "remove", output_name};
        break;
      default:
        error = "headless outputs not supported on " + std::string(to_string(kind));
        return false;
    }

    const auto result = capture(argv);
    if (result.rc != 0) {
      set_failure(error, argv, result);
      return false;
    }
    return true;
  }

  bool configure_output(kind_e kind, const std::string &output_name, std::uint32_t width, std::uint32_t height, std::uint32_t refresh_millihz, std::string &error) {
    if (!valid_output_name(output_name)) {
      error = "invalid output name";
      return false;
    }
    if (!valid_mode(width, height, refresh_millihz)) {
      error = "invalid mode";
      return false;
    }

    const std::string mode = format_mode(width, height, refresh_millihz);
    switch (kind) {
      case kind_e::niri:
        return configure_niri(output_name, mode, error);
      case kind_e::sway:
        return configure_sway(output_name, mode, error);
      case kind_e::hyprland:
        return configure_hyprland(output_name, mode, error);
      case kind_e::kde:
        return configure_kde(output_name, width, height, refresh_millihz, error);
      case kind_e::x11:
        return configure_x11(output_name, width, height, refresh_millihz, error);
      case kind_e::gnome:
      case kind_e::other_wayland:
      case kind_e::unknown:
        return true;
    }
    return true;
  }

  int run(const std::vector<std::string> &argv, std::string *output, std::chrono::milliseconds timeout) {
    if (argv.empty()) {
      return -1;
    }

    std::vector<char *> args;
    args.reserve(argv.size() + 1);
    for (const auto &arg : argv) {
      args.push_back(const_cast<char *>(arg.c_str()));
    }
    args.push_back(nullptr);

    // Until the child is collected below, keep the process reaper (proc::proc_t::running) from taking it
    std::shared_lock<std::shared_mutex> child_wait(platf::child_wait_mutex());

    int pipefd[2];
    if (pipe2(pipefd, O_CLOEXEC) != 0) {
      return -1;
    }
    const int devnull = open("/dev/null", O_RDONLY | O_CLOEXEC);
    if (devnull < 0) {
      close(pipefd[0]);
      close(pipefd[1]);
      return -1;
    }

    const pid_t pid = fork();
    if (pid < 0) {
      close(pipefd[0]);
      close(pipefd[1]);
      close(devnull);
      return -1;
    }
    if (pid == 0) {
      // Child: dup2 clears FD_CLOEXEC on the new descriptors; the originals close on exec.
      dup2(devnull, STDIN_FILENO);
      dup2(pipefd[1], STDOUT_FILENO);
      dup2(pipefd[1], STDERR_FILENO);
      execvp(args[0], args.data());
      _exit(127);
    }

    close(devnull);
    close(pipefd[1]);

    std::string captured;
    char chunk[4096];
    bool eof = false;
    bool timed_out = false;
    bool failed = false;
    const auto deadline = std::chrono::steady_clock::now() + timeout;
    while (!eof) {
      const auto left = std::chrono::duration_cast<std::chrono::milliseconds>(deadline - std::chrono::steady_clock::now());
      if (left.count() <= 0) {
        timed_out = true;
        break;
      }
      pollfd pfd {pipefd[0], POLLIN, 0};
      const int wait_ms = static_cast<int>(std::min<std::int64_t>(left.count(), 100));
      const int ready = poll(&pfd, 1, wait_ms);
      if (ready < 0) {
        if (errno == EINTR) {
          continue;
        }
        failed = true;
        break;
      }
      if (ready == 0) {
        continue;
      }
      const ssize_t n = read(pipefd[0], chunk, sizeof chunk);
      if (n > 0) {
        captured.append(chunk, static_cast<std::size_t>(n));
      } else if (n == 0 || errno != EINTR) {
        eof = true;
      }
    }
    close(pipefd[0]);

    if (output) {
      *output = captured;
    }

    int status = 0;
    bool reaped = false;
    if (!timed_out && !failed) {
      // Output is closed: the child should be exiting. Give it the rest of the budget.
      while (true) {
        const pid_t waited = waitpid(pid, &status, WNOHANG);
        if (waited == pid) {
          reaped = true;
          break;
        }
        if (waited < 0 && errno != EINTR) {
          break;
        }
        if (std::chrono::steady_clock::now() >= deadline) {
          break;
        }
        timespec nap {0, 5 * 1000 * 1000};
        nanosleep(&nap, nullptr);
      }
    }

    if (!reaped) {
      kill(pid, SIGKILL);
      while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
      }
      return -1;
    }
    if (WIFEXITED(status)) {
      return WEXITSTATUS(status);
    }
    return -1;
  }

  bool valid_output_name(std::string_view name) {
    if (name.empty() || name.size() > 64) {
      return false;
    }
    return std::all_of(name.begin(), name.end(), is_name_char);
  }

  std::string format_mode(std::uint32_t width, std::uint32_t height, std::uint32_t refresh_millihz) {
    return std::to_string(width) + "x" + std::to_string(height) + "@" + fixed3(refresh_millihz);
  }

}  // namespace platf::vdisplay::compositor
