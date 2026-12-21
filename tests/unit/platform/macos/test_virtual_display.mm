/**
 * @file tests/unit/platform/macos/test_virtual_display.mm
 * @brief Unit tests for src/platform/macos/virtual_display/virtual_display.*.
 *        Only pure helpers and cases that do not create a display are tested here.
 */

// Only compile these tests on macOS
#ifdef __APPLE__

  // test includes
  #include "../../../tests_common.h"

  // standard includes
  #include <chrono>
  #include <cstdint>
  #include <filesystem>
  #include <fstream>
  #include <string>
  #include <vector>

  // platform includes
  #include <CoreGraphics/CoreGraphics.h>

  // local includes
  #include <src/platform/macos/virtual_display/virtual_display.h>

using platf::vdisplay::request_t;
using platf::vdisplay::session_t;
namespace detail = platf::vdisplay::detail;

/**
 * @brief choose_mode picks Retina (half points) for tall even modes and 1x otherwise.
 */
TEST(VirtualDisplayTest, ChooseModeUsesOneXForSmallOrOddModes) {
  auto m1 = detail::choose_mode(1920, 1080);
  EXPECT_EQ(m1.width, 1920u);
  EXPECT_EQ(m1.height, 1080u);
  EXPECT_FALSE(m1.hidpi);

  auto m2 = detail::choose_mode(2560, 1440);
  EXPECT_EQ(m2.width, 2560u);
  EXPECT_EQ(m2.height, 1440u);
  EXPECT_FALSE(m2.hidpi);

  auto m3 = detail::choose_mode(2340, 1080);
  EXPECT_EQ(m3.width, 2340u);
  EXPECT_EQ(m3.height, 1080u);
  EXPECT_FALSE(m3.hidpi);

  auto m4 = detail::choose_mode(2881, 1800);
  EXPECT_EQ(m4.width, 2881u);
  EXPECT_EQ(m4.height, 1800u);
  EXPECT_FALSE(m4.hidpi);
}

/**
 * @brief choose_mode uses HiDPI with half the points for tall even modes.
 */
TEST(VirtualDisplayTest, ChooseModeUsesHiDpiForTallEvenModes) {
  auto m1 = detail::choose_mode(3840, 2160);
  EXPECT_EQ(m1.width, 1920u);
  EXPECT_EQ(m1.height, 1080u);
  EXPECT_TRUE(m1.hidpi);

  auto m2 = detail::choose_mode(2880, 1800);
  EXPECT_EQ(m2.width, 1440u);
  EXPECT_EQ(m2.height, 900u);
  EXPECT_TRUE(m2.hidpi);

  auto m3 = detail::choose_mode(2732, 2048);
  EXPECT_EQ(m3.width, 1366u);
  EXPECT_EQ(m3.height, 1024u);
  EXPECT_TRUE(m3.hidpi);
}

/**
 * @brief serial_from_uid is stable, differs between identities, and is never 0.
 */
TEST(VirtualDisplayTest, SerialFromUid) {
  EXPECT_EQ(detail::serial_from_uid("client-a"), detail::serial_from_uid("client-a"));
  EXPECT_NE(detail::serial_from_uid("client-a"), detail::serial_from_uid("client-b"));
  EXPECT_NE(detail::serial_from_uid(""), 0u);
  EXPECT_NE(detail::serial_from_uid("client-a"), 0u);
}

/**
 * @brief HDR headroom is transferFunction 1; SDR is 0.
 */
TEST(VirtualDisplayTest, TransferFunctionHdr) {
  EXPECT_EQ(detail::transfer_function(true), 1u);
}

/**
 * @brief SDR is transferFunction 0.
 */
TEST(VirtualDisplayTest, TransferFunctionSdr) {
  EXPECT_EQ(detail::transfer_function(false), 0u);
}

/**
 * @brief A single display ends at the origin.
 */
TEST(VirtualDisplayTest, ArrangeSingleDisplay) {
  std::vector<detail::placement_t> displays {{5, 100, 200}};
  auto result = detail::arrange(displays, 5);
  ASSERT_EQ(result.size(), 1u);
  EXPECT_EQ(result[0].display_id, 5u);
  EXPECT_EQ(result[0].x, 0);
  EXPECT_EQ(result[0].y, 0);
}

/**
 * @brief With two displays, the second one becomes the origin and the first moves to its left.
 */
TEST(VirtualDisplayTest, ArrangeTwoDisplaysMakesSecondPrimary) {
  std::vector<detail::placement_t> displays {{1, 0, 0}, {2, 1920, 0}};
  auto result = detail::arrange(displays, 2);
  ASSERT_EQ(result.size(), 2u);
  EXPECT_EQ(result[0].display_id, 1u);
  EXPECT_EQ(result[0].x, -1920);
  EXPECT_EQ(result[0].y, 0);
  EXPECT_EQ(result[1].display_id, 2u);
  EXPECT_EQ(result[1].x, 0);
  EXPECT_EQ(result[1].y, 0);
}

/**
 * @brief With negative coordinates, relative distances between displays are kept.
 */
TEST(VirtualDisplayTest, ArrangeThreeDisplaysKeepsRelativeDistances) {
  std::vector<detail::placement_t> displays {{1, -100, -50}, {2, 500, 0}, {3, 0, 300}};
  auto result = detail::arrange(displays, 2);
  ASSERT_EQ(result.size(), 3u);
  EXPECT_EQ(result[0].x, -600);
  EXPECT_EQ(result[0].y, -50);
  EXPECT_EQ(result[1].x, 0);
  EXPECT_EQ(result[1].y, 0);
  EXPECT_EQ(result[2].x, -500);
  EXPECT_EQ(result[2].y, 300);
}

/**
 * @brief An ID that is not in the list gives an empty result.
 */
TEST(VirtualDisplayTest, ArrangeMissingPrimaryGivesEmpty) {
  std::vector<detail::placement_t> displays {{1, 0, 0}};
  EXPECT_TRUE(detail::arrange(displays, 9).empty());
}

/**
 * @brief Requests with a zero width, height or refresh rate are rejected without creating anything.
 */
TEST(VirtualDisplayTest, CreateRejectsZeroValues) {
  EXPECT_FALSE(platf::vdisplay::create(request_t {"uid", "name", 0, 1080, 60000}).has_value());
  EXPECT_FALSE(platf::vdisplay::create(request_t {"uid", "name", 1920, 0, 60000}).has_value());
  EXPECT_FALSE(platf::vdisplay::create(request_t {"uid", "name", 1920, 1080, 0}).has_value());
}

/**
 * @brief Without a virtual display, nothing is active and the follow-related calls do nothing.
 */
TEST(VirtualDisplayTest, NoDisplayMeansNoOp) {
  EXPECT_EQ(platf::vdisplay::active_display(), 0u);
  platf::vdisplay::unfollow();
  platf::vdisplay::refresh();
  platf::vdisplay::set_client_connected(true);
  platf::vdisplay::set_client_connected(false);
  platf::vdisplay::remove(session_t {});
  EXPECT_EQ(platf::vdisplay::active_display(), 0u);
}

/**
 * @brief follow with a zero value creates nothing and does not start following.
 */
TEST(VirtualDisplayTest, FollowRejectsZeroValues) {
  platf::vdisplay::follow(request_t {"uid", "name", 0, 1080, 60000});
  EXPECT_EQ(platf::vdisplay::active_display(), 0u);
  platf::vdisplay::unfollow();
  EXPECT_EQ(platf::vdisplay::active_display(), 0u);
}

/**
 * @brief The real display counts unless the built-in panel is the only one and the lid is closed.
 */
TEST(VirtualDisplayTest, HasRealDisplay) {
  using platf::power::lid_e;
  using detail::display_info_t;
  const std::vector<display_info_t> builtin {{1, true}};
  const std::vector<display_info_t> external {{2, false}};
  EXPECT_TRUE(detail::has_real_display(builtin, lid_e::open));
  EXPECT_FALSE(detail::has_real_display(builtin, lid_e::closed));
  EXPECT_TRUE(detail::has_real_display(external, lid_e::closed));
  EXPECT_FALSE(detail::has_real_display({}, lid_e::none));
  EXPECT_TRUE(detail::has_real_display(external, lid_e::none));
  EXPECT_TRUE(detail::has_real_display(builtin, lid_e::none));
}

/**
 * @brief A display with an empty name is the macOS placeholder, not a real monitor.
 */
TEST(VirtualDisplayTest, UnnamedDisplayIsNotReal) {
  using platf::power::lid_e;
  using detail::display_info_t;
  const std::vector<display_info_t> unnamed {{24, false, true}};
  const std::vector<display_info_t> unnamed_and_named {{24, false, true}, {2, false, false}};
  EXPECT_FALSE(detail::has_real_display(unnamed, lid_e::closed));
  EXPECT_FALSE(detail::has_real_display(unnamed, lid_e::none));
  EXPECT_TRUE(detail::has_real_display(unnamed_and_named, lid_e::closed));
}

/**
 * @brief The virtual display is wanted only with the lid closed or absent, the app in use and no real display.
 */
TEST(VirtualDisplayTest, WantsVirtual) {
  using platf::power::lid_e;
  EXPECT_TRUE(detail::wants_virtual(true, lid_e::closed, false));
  EXPECT_TRUE(detail::wants_virtual(true, lid_e::none, false));
  EXPECT_FALSE(detail::wants_virtual(false, lid_e::closed, false));
  EXPECT_FALSE(detail::wants_virtual(false, lid_e::none, false));
  EXPECT_FALSE(detail::wants_virtual(true, lid_e::closed, true));
  EXPECT_FALSE(detail::wants_virtual(true, lid_e::none, true));
  EXPECT_FALSE(detail::wants_virtual(false, lid_e::closed, true));

  // With the lid open, never, whatever the rest is.
  for (const bool in_use : {false, true}) {
    for (const bool real : {false, true}) {
      EXPECT_FALSE(detail::wants_virtual(in_use, lid_e::open, real));
    }
  }
}

/**
 * @brief Each status has its name.
 */
TEST(VirtualDisplayTest, StatusNames) {
  EXPECT_EQ(platf::vdisplay::to_string(platf::vdisplay::status_e::unknown), "unknown");
  EXPECT_EQ(platf::vdisplay::to_string(platf::vdisplay::status_e::ready), "ready");
  EXPECT_EQ(platf::vdisplay::to_string(platf::vdisplay::status_e::unavailable), "unavailable");
  EXPECT_EQ(platf::vdisplay::to_string(platf::vdisplay::status_e::failed), "failed");
}

/**
 * @brief The build string is a single word: no spaces or line breaks.
 */
TEST(VirtualDisplayTest, OsBuildIsPlain) {
  const auto build = detail::os_build();
  EXPECT_FALSE(build.empty());
  EXPECT_EQ(build.find_first_of(" \t\r\n"), std::string::npos);
}

/**
 * @brief An invalid request does not change the status.
 */
TEST(VirtualDisplayTest, CreateRejectsZeroValuesKeepsStatus) {
  const auto before = platf::vdisplay::status();
  EXPECT_FALSE(platf::vdisplay::create(request_t {"uid", "name", 0, 1080, 60000}).has_value());
  EXPECT_EQ(platf::vdisplay::status(), before);
}

namespace {
  std::uint32_t online_display_count() {
    CGDirectDisplayID ids[64];
    uint32_t count = 0;
    CGGetOnlineDisplayList(64, ids, &count);
    return count;
  }

  std::filesystem::path unique_state_file() {
    return std::filesystem::temp_directory_path() / ("apollo-vdisplay-test-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
  }

  void write_build(const std::filesystem::path &file, const std::string &build) {
    std::ofstream out(file);
    out << build << '\n';
  }
}  // namespace

/**
 * @brief When the state file already holds this macOS build, check returns ready and creates nothing.
 */
TEST(VirtualDisplayTest, CheckWithVerifiedBuildCreatesNothing) {
  const auto build = detail::os_build();
  ASSERT_FALSE(build.empty());

  const auto file = unique_state_file();
  write_build(file, build);

  const auto before = online_display_count();
  const auto result = platf::vdisplay::check(file);
  std::error_code ec;
  std::filesystem::remove(file, ec);

  if (result == platf::vdisplay::status_e::unavailable) {
    GTEST_SKIP() << "CGVirtualDisplay is not available on this macOS version";
  }
  EXPECT_EQ(result, platf::vdisplay::status_e::ready);
  EXPECT_EQ(platf::vdisplay::status(), platf::vdisplay::status_e::ready);
  EXPECT_EQ(platf::vdisplay::active_display(), 0u);
  EXPECT_EQ(online_display_count(), before);
}

/**
 * @brief An invalid create after a verified check does not remove the state file.
 */
TEST(VirtualDisplayTest, InvalidCreateKeepsVerification) {
  const auto build = detail::os_build();
  ASSERT_FALSE(build.empty());

  const auto file = unique_state_file();
  write_build(file, build);

  const auto result = platf::vdisplay::check(file);
  if (result == platf::vdisplay::status_e::unavailable) {
    std::error_code ec;
    std::filesystem::remove(file, ec);
    GTEST_SKIP() << "CGVirtualDisplay is not available on this macOS version";
  }
  EXPECT_EQ(result, platf::vdisplay::status_e::ready);

  EXPECT_FALSE(platf::vdisplay::create(request_t {"uid", "name", 0, 720, 60000}).has_value());

  std::error_code ec;
  EXPECT_TRUE(std::filesystem::exists(file, ec));
  std::filesystem::remove(file, ec);
}

#endif
