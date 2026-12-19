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
     * @brief Saves XDG_RUNTIME_DIR and HOME and restores them on destruction.
     */
    class env_guard_t {
    public:
      env_guard_t():
          xdg_(saved("XDG_RUNTIME_DIR")),
          home_(saved("HOME")) {}

      ~env_guard_t() {
        restore("XDG_RUNTIME_DIR", xdg_);
        restore("HOME", home_);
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
    };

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
#endif
