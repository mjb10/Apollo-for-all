/**
 * @file tests/unit/platform/linux/test_vdisplay_state.cpp
 * @brief Test the state file location and validation in src/platform/linux/virtual_display/virtual_display.cpp.
 */
#ifdef __linux__
  #include "../../../tests_common.h"

  #include <src/platform/linux/virtual_display/virtual_display.h>

  #include <cstdlib>
  #include <filesystem>
  #include <fstream>
  #include <optional>
  #include <sstream>
  #include <string>
  #include <unistd.h>

  namespace fs = std::filesystem;
  using namespace platf::vdisplay;

  namespace {

    /**
     * @brief Unique temporary directory with the given permissions, removed on destruction.
     */
    class temp_dir_t {
    public:
      explicit temp_dir_t(fs::perms perms) {
        static int counter = 0;
        path_ = fs::temp_directory_path() / ("apollo-vdisplay-state-test-" + std::to_string(::getpid()) + "-" + std::to_string(counter++));
        fs::create_directories(path_);
        fs::permissions(path_, perms);
      }

      ~temp_dir_t() {
        std::error_code ec;
        fs::remove_all(path_, ec);
      }

      const fs::path &path() const {
        return path_;
      }

    private:
      fs::path path_;
    };

    /**
     * @brief Saves XDG_RUNTIME_DIR, HOME and APOLLO_VDISPLAY_HELPER and restores them on destruction.
     */
    class env_guard_t {
    public:
      env_guard_t():
          xdg_(saved("XDG_RUNTIME_DIR")),
          home_(saved("HOME")),
          helper_(saved("APOLLO_VDISPLAY_HELPER")) {}

      ~env_guard_t() {
        restore("XDG_RUNTIME_DIR", xdg_);
        restore("HOME", home_);
        restore("APOLLO_VDISPLAY_HELPER", helper_);
      }

    private:
      static std::optional<std::string> saved(const char *name) {
        const char *value = std::getenv(name);
        if (value == nullptr) {
          return std::nullopt;
        }
        return std::string(value);
      }

      static void restore(const char *name, const std::optional<std::string> &value) {
        if (value) {
          ::setenv(name, value->c_str(), 1);
        } else {
          ::unsetenv(name);
        }
      }

      std::optional<std::string> xdg_;
      std::optional<std::string> home_;
      std::optional<std::string> helper_;
    };

    /**
     * @brief Points APOLLO_VDISPLAY_HELPER to a helper in dir that always fails, so every detach fails.
     */
    void use_failing_helper(const fs::path &dir) {
      const fs::path helper = dir / "failing-helper";
      {
        std::ofstream out(helper);
        out << "#!/bin/sh\nexit 1\n";
      }
      fs::permissions(helper, fs::perms::owner_all);
      ::setenv("APOLLO_VDISPLAY_HELPER", helper.c_str(), 1);
    }

    /**
     * @brief Whole content of a file, or "" if it cannot be read.
     */
    std::string read_file(const fs::path &path) {
      std::ifstream in(path);
      std::stringstream content;
      content << in.rdbuf();
      return content.str();
    }

  }  // namespace

  TEST(VdisplayState, RuntimeDirUsedWhenPrivate) {
    env_guard_t env;
    temp_dir_t xdg(fs::perms::owner_all);
    temp_dir_t home(fs::perms::owner_all);
    ::setenv("XDG_RUNTIME_DIR", xdg.path().c_str(), 1);
    ::setenv("HOME", home.path().c_str(), 1);

    EXPECT_EQ(state_file_path(), (xdg.path() / "apollo-vdisplay.state").string());
  }

  TEST(VdisplayState, RuntimeDirWorldWritableFallsBackToHome) {
    env_guard_t env;
    temp_dir_t xdg(fs::perms::owner_all | fs::perms::group_all | fs::perms::others_all);
    temp_dir_t home(fs::perms::owner_all);
    ::setenv("XDG_RUNTIME_DIR", xdg.path().c_str(), 1);
    ::setenv("HOME", home.path().c_str(), 1);

    const std::string path = state_file_path();
    EXPECT_NE(path.rfind(xdg.path().string(), 0), 0u) << "state file must not be inside the world-writable dir";
    EXPECT_EQ(path, (home.path() / ".config" / "sunshine" / "apollo-vdisplay.state").string());
    EXPECT_TRUE(fs::is_directory(home.path() / ".config" / "sunshine"));
  }

  TEST(VdisplayState, RelativeRuntimeDirFallsBackToHome) {
    env_guard_t env;
    temp_dir_t home(fs::perms::owner_all);
    ::setenv("XDG_RUNTIME_DIR", "relative/dir", 1);
    ::setenv("HOME", home.path().c_str(), 1);

    EXPECT_EQ(state_file_path(), (home.path() / ".config" / "sunshine" / "apollo-vdisplay.state").string());
  }

  TEST(VdisplayState, CleanupStaleNeverFollowsSymlink) {
    env_guard_t env;
    temp_dir_t xdg(fs::perms::owner_all);
    temp_dir_t home(fs::perms::owner_all);
    ::setenv("XDG_RUNTIME_DIR", xdg.path().c_str(), 1);
    ::setenv("HOME", home.path().c_str(), 1);

    const fs::path target = xdg.path() / "target.txt";
    {
      std::ofstream out(target);
      out << "kms card1 HDMI-A-1\n";
    }
    const fs::path state = state_file_path();
    ASSERT_EQ(::symlink(target.c_str(), state.c_str()), 0);

    cleanup_stale();

    EXPECT_TRUE(fs::exists(target)) << "the symlink target must not be deleted";
    EXPECT_TRUE(fs::is_symlink(state)) << "an untrusted state file is left alone";
  }

  TEST(VdisplayState, CleanupStaleKeepsOutputsThatFailToDetach) {
    env_guard_t env;
    temp_dir_t xdg(fs::perms::owner_all);
    temp_dir_t home(fs::perms::owner_all);
    ::setenv("XDG_RUNTIME_DIR", xdg.path().c_str(), 1);
    ::setenv("HOME", home.path().c_str(), 1);
    use_failing_helper(xdg.path());

    const fs::path state = state_file_path();
    {
      std::ofstream out(state);
      out << "kms card1 HDMI-A-1\nnot a valid line\n";
    }
    // Only an owner-only state file is trusted: do not depend on the umask
    fs::permissions(state, fs::perms::owner_read | fs::perms::owner_write);

    cleanup_stale();

    EXPECT_EQ(read_file(state), "kms card1 HDMI-A-1\n") << "the output that failed to detach stays for the next start";
  }

  TEST(VdisplayState, RemoveKeepsOutputThatFailsToDetach) {
    env_guard_t env;
    temp_dir_t xdg(fs::perms::owner_all);
    temp_dir_t home(fs::perms::owner_all);
    ::setenv("XDG_RUNTIME_DIR", xdg.path().c_str(), 1);
    ::setenv("HOME", home.path().c_str(), 1);
    use_failing_helper(xdg.path());

    const fs::path state = state_file_path();
    {
      std::ofstream out(state);
      out << "kms card1 HDMI-A-1\n";
    }
    // Only an owner-only state file is trusted: do not depend on the umask
    fs::permissions(state, fs::perms::owner_read | fs::perms::owner_write);

    session_t session;
    session.backend = backend_e::kms;
    session.output_name = "HDMI-A-1";
    session.connector.card = "card1";
    session.connector.name = "HDMI-A-1";
    session.connector.sysfs_path = "/sys/class/drm/card1-HDMI-A-1";

    platf::vdisplay::remove(session);

    EXPECT_EQ(read_file(state), "kms card1 HDMI-A-1\n") << "the output that failed to detach stays for the next start";
  }
#endif
