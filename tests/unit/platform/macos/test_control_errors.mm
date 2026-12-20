/**
 * @file tests/unit/platform/macos/test_control_errors.mm
 * @brief Unit tests for src/platform/macos/control_errors.h.
 */

// Only compile these tests on macOS
#ifdef __APPLE__

  // test includes
  #include "../../../tests_common.h"

  // local includes
  #include <src/platform/macos/control_errors.h>

namespace {
  using platf::control_errors_t;
}  // namespace

/**
 * @brief A single failure does not end the stream.
 */
TEST(ControlErrorsTest, SingleFailureContinues) {
  control_errors_t errors;
  EXPECT_FALSE(errors.failed());
}

/**
 * @brief 19 failures in a row do not end the stream; the 20th does.
 */
TEST(ControlErrorsTest, LimitInARow) {
  control_errors_t errors;
  for (int i = 1; i < control_errors_t::max_in_a_row; ++i) {
    EXPECT_FALSE(errors.failed());
  }
  EXPECT_EQ(errors.in_a_row(), control_errors_t::max_in_a_row - 1);
  EXPECT_TRUE(errors.failed());
}

/**
 * @brief ok() resets the count in a row.
 */
TEST(ControlErrorsTest, OkResetsInARow) {
  control_errors_t errors;
  for (int i = 0; i < control_errors_t::max_in_a_row - 1; ++i) {
    errors.failed();
  }
  errors.ok();
  EXPECT_EQ(errors.in_a_row(), 0);
  EXPECT_FALSE(errors.failed());
}

/**
 * @brief total() keeps counting after ok().
 */
TEST(ControlErrorsTest, TotalSurvivesOk) {
  control_errors_t errors;
  errors.failed();
  errors.failed();
  errors.ok();
  errors.failed();
  EXPECT_EQ(errors.total(), 3);
  EXPECT_EQ(errors.in_a_row(), 1);
}

/**
 * @brief Failures interleaved with successes never end the stream.
 */
TEST(ControlErrorsTest, InterleavedNeverEnds) {
  control_errors_t errors;
  for (int i = 0; i < 1000; ++i) {
    EXPECT_FALSE(errors.failed());
    errors.ok();
  }
  EXPECT_EQ(errors.total(), 1000);
  EXPECT_EQ(errors.in_a_row(), 0);
}

#endif
