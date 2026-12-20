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
  #include <cstdint>
  #include <string>
  #include <vector>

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
 * @brief Without a virtual display, nothing is active and the primary/remove calls do nothing.
 */
TEST(VirtualDisplayTest, NoDisplayMeansNoOp) {
  EXPECT_EQ(platf::vdisplay::active_display(), 0u);
  platf::vdisplay::set_primary(true);
  platf::vdisplay::set_primary(false);
  platf::vdisplay::remove(session_t {});
  EXPECT_EQ(platf::vdisplay::active_display(), 0u);
}

#endif
