/**
 * @file tests/unit/platform/linux/test_vdisplay_compositor.cpp
 * @brief Test src/platform/linux/virtual_display/compositor.*.
 */
#ifdef __linux__

#include "../../../tests_common.h"

#include <chrono>
#include <cstdlib>
#include <optional>
#include <src/platform/linux/virtual_display/compositor.h>
#include <string>
#include <utility>
#include <vector>

namespace cmp = platf::vdisplay::compositor;

namespace {

  constexpr const char *desktop_env_vars[] = {
    "SWAYSOCK",
    "HYPRLAND_INSTANCE_SIGNATURE",
    "NIRI_SOCKET",
    "XDG_CURRENT_DESKTOP",
    "WAYLAND_DISPLAY",
    "DISPLAY",
  };

}  // namespace

class CompositorEnvTest: public ::testing::Test {
protected:
  void SetUp() override {
    for (const char *name : desktop_env_vars) {
      const char *value = std::getenv(name);
      saved_.emplace_back(name, value ? std::optional<std::string>(value) : std::nullopt);
      unsetenv(name);
    }
  }

  void TearDown() override {
    for (const auto &[name, value] : saved_) {
      if (value) {
        setenv(name.c_str(), value->c_str(), 1);
      } else {
        unsetenv(name.c_str());
      }
    }
  }

private:
  std::vector<std::pair<std::string, std::optional<std::string>>> saved_;
};

TEST_F(CompositorEnvTest, DetectWithNoEnvironmentIsUnknown) {
  ASSERT_EQ(cmp::detect(), cmp::kind_e::unknown);
}

TEST_F(CompositorEnvTest, DetectDisplayIsX11) {
  setenv("DISPLAY", ":0", 1);
  ASSERT_EQ(cmp::detect(), cmp::kind_e::x11);
}

TEST_F(CompositorEnvTest, DetectWaylandDisplayIsOtherWayland) {
  setenv("DISPLAY", ":0", 1);
  setenv("WAYLAND_DISPLAY", "wayland-1", 1);
  ASSERT_EQ(cmp::detect(), cmp::kind_e::other_wayland);
}

TEST_F(CompositorEnvTest, DetectDesktopNames) {
  setenv("WAYLAND_DISPLAY", "wayland-1", 1);
  setenv("XDG_CURRENT_DESKTOP", "ubuntu:GNOME", 1);
  ASSERT_EQ(cmp::detect(), cmp::kind_e::gnome);
  setenv("XDG_CURRENT_DESKTOP", "KDE", 1);
  ASSERT_EQ(cmp::detect(), cmp::kind_e::kde);
}

TEST_F(CompositorEnvTest, DetectCompositorSocketsTakePriority) {
  setenv("WAYLAND_DISPLAY", "wayland-1", 1);
  setenv("XDG_CURRENT_DESKTOP", "KDE", 1);
  setenv("NIRI_SOCKET", "/run/niri", 1);
  ASSERT_EQ(cmp::detect(), cmp::kind_e::niri);
  setenv("HYPRLAND_INSTANCE_SIGNATURE", "abc", 1);
  ASSERT_EQ(cmp::detect(), cmp::kind_e::hyprland);
  setenv("SWAYSOCK", "/run/sway.sock", 1);
  ASSERT_EQ(cmp::detect(), cmp::kind_e::sway);
}

TEST(CompositorFormatTest, FormatModeUsesThreeDecimals) {
  ASSERT_EQ(cmp::format_mode(1920, 1080, 59940), "1920x1080@59.940");
  ASSERT_EQ(cmp::format_mode(1920, 1080, 60000), "1920x1080@60.000");
  ASSERT_EQ(cmp::format_mode(2560, 1440, 143998), "2560x1440@143.998");
}

TEST(CompositorFormatTest, ValidOutputName) {
  ASSERT_TRUE(cmp::valid_output_name("HEADLESS-1"));
  ASSERT_TRUE(cmp::valid_output_name("DP-2.a_b"));
  ASSERT_TRUE(cmp::valid_output_name(std::string(64, 'a')));
  ASSERT_FALSE(cmp::valid_output_name(""));
  ASSERT_FALSE(cmp::valid_output_name(std::string(65, 'a')));
  ASSERT_FALSE(cmp::valid_output_name("a; rm -rf /"));
  ASSERT_FALSE(cmp::valid_output_name("a b"));
  ASSERT_FALSE(cmp::valid_output_name("a/b"));
}

TEST(CompositorRunTest, ReturnsExitCode) {
  ASSERT_EQ(cmp::run({"true"}), 0);
  ASSERT_EQ(cmp::run({"false"}), 1);
}

TEST(CompositorRunTest, MissingProgramIs127) {
  ASSERT_EQ(cmp::run({"apollo-no-such-program-xyz"}), 127);
}

TEST(CompositorRunTest, CapturesOutput) {
  std::string output;
  ASSERT_EQ(cmp::run({"echo", "hello"}, &output), 0);
  ASSERT_EQ(output, "hello\n");
}

TEST(CompositorRunTest, TimeoutKillsChild) {
  const auto start = std::chrono::steady_clock::now();
  ASSERT_EQ(cmp::run({"sleep", "5"}, nullptr, std::chrono::milliseconds(200)), -1);
  const auto elapsed = std::chrono::steady_clock::now() - start;
  ASSERT_LT(elapsed, std::chrono::seconds(4));
}

#endif
