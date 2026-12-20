/**
 * @file tests/unit/platform/macos/test_capture_retry.mm
 * @brief Unit tests for src/platform/macos/capture_retry.h.
 *        Only fixed times are used, so nothing sleeps.
 */

// Only compile these tests on macOS
#ifdef __APPLE__

  // test includes
  #include "../../../tests_common.h"

  // local includes
  #include <src/platform/macos/capture_retry.h>

namespace {
  using platf::capture_retry_t;
  using namespace std::chrono_literals;

  // Fixed base time, so the tests do not depend on the clock.
  const capture_retry_t::time_point base = capture_retry_t::time_point {} + 1h;
}  // namespace

/**
 * @brief The first failure is retried.
 */
TEST(CaptureRetryTest, FirstFailureRetries) {
  capture_retry_t retry;
  EXPECT_TRUE(retry.keep_trying(base));
}

/**
 * @brief Failures every 3 s are retried until the 10 s limit, which gives up at 12 s.
 */
TEST(CaptureRetryTest, GivesUpAfterLimit) {
  capture_retry_t retry;
  EXPECT_TRUE(retry.keep_trying(base + 0s));
  EXPECT_TRUE(retry.keep_trying(base + 3s));
  EXPECT_TRUE(retry.keep_trying(base + 6s));
  EXPECT_TRUE(retry.keep_trying(base + 9s));
  EXPECT_FALSE(retry.keep_trying(base + 12s));
}

/**
 * @brief The failure after giving up starts a new series and is retried.
 */
TEST(CaptureRetryTest, FailureAfterGivingUpRetries) {
  capture_retry_t retry;
  EXPECT_TRUE(retry.keep_trying(base + 0s));
  EXPECT_TRUE(retry.keep_trying(base + 3s));
  EXPECT_TRUE(retry.keep_trying(base + 6s));
  EXPECT_TRUE(retry.keep_trying(base + 9s));
  EXPECT_FALSE(retry.keep_trying(base + 12s));
  EXPECT_TRUE(retry.keep_trying(base + 15s));
}

/**
 * @brief reset() starts the series from zero.
 */
TEST(CaptureRetryTest, ResetStartsOver) {
  capture_retry_t retry;
  EXPECT_TRUE(retry.keep_trying(base + 0s));
  EXPECT_TRUE(retry.keep_trying(base + 9s));
  retry.reset();
  EXPECT_TRUE(retry.keep_trying(base + 12s));
}

/**
 * @brief A failure 40 s after the previous one starts a new series.
 */
TEST(CaptureRetryTest, LongGapStartsNewSeries) {
  capture_retry_t retry;
  EXPECT_TRUE(retry.keep_trying(base + 0s));
  EXPECT_TRUE(retry.keep_trying(base + 40s));
}

#endif
