/**
 * @file tests/unit/platform/macos/test_sc_capture.mm
 * @brief Unit tests for src/platform/macos/sc_capture.*.
 *        Only pure functions are tested here. Nothing that starts a capture is called.
 */

// Only compile these tests on macOS
#ifdef __APPLE__

  // test includes
  #include "../../../tests_common.h"

  // local includes
  #include <src/platform/macos/sc_capture.h>

/**
 * @brief The privacy indicator is a window titled StatusIndicator with no owning bundle.
 */
TEST(SCCaptureTest, PrivacyIndicatorWithoutBundle) {
  EXPECT_TRUE(SCIsPrivacyIndicatorWindow(@"StatusIndicator", nil));
}

/**
 * @brief An empty bundle identifier also counts as no owning application.
 */
TEST(SCCaptureTest, PrivacyIndicatorWithEmptyBundle) {
  EXPECT_TRUE(SCIsPrivacyIndicatorWindow(@"StatusIndicator", @""));
}

/**
 * @brief A window owned by an application is never the privacy indicator.
 */
TEST(SCCaptureTest, PrivacyIndicatorOwnedByApp) {
  EXPECT_FALSE(SCIsPrivacyIndicatorWindow(@"StatusIndicator", @"com.example.app"));
}

/**
 * @brief A window without a title is never the privacy indicator.
 */
TEST(SCCaptureTest, PrivacyIndicatorWithoutTitle) {
  EXPECT_FALSE(SCIsPrivacyIndicatorWindow(nil, nil));
}

/**
 * @brief A window with another title is never the privacy indicator.
 */
TEST(SCCaptureTest, PrivacyIndicatorOtherTitle) {
  EXPECT_FALSE(SCIsPrivacyIndicatorWindow(@"Terminal", nil));
}

#endif
