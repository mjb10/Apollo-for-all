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
 * @brief Failures every 5 s are retried until the 20 s limit, which gives up at 20 s.
 */
TEST(CaptureRetryTest, GivesUpAfterLimit) {
  capture_retry_t retry;
  EXPECT_TRUE(retry.keep_trying(base + 0s));
  EXPECT_TRUE(retry.keep_trying(base + 5s));
  EXPECT_TRUE(retry.keep_trying(base + 10s));
  EXPECT_TRUE(retry.keep_trying(base + 15s));
  EXPECT_FALSE(retry.keep_trying(base + 20s));
}

/**
 * @brief The failure after giving up starts a new series and is retried.
 */
TEST(CaptureRetryTest, FailureAfterGivingUpRetries) {
  capture_retry_t retry;
  EXPECT_TRUE(retry.keep_trying(base + 0s));
  EXPECT_TRUE(retry.keep_trying(base + 5s));
  EXPECT_TRUE(retry.keep_trying(base + 10s));
  EXPECT_TRUE(retry.keep_trying(base + 15s));
  EXPECT_FALSE(retry.keep_trying(base + 20s));
  EXPECT_TRUE(retry.keep_trying(base + 25s));
}

/**
 * @brief reset() starts the series from zero.
 */
TEST(CaptureRetryTest, ResetStartsOver) {
  capture_retry_t retry;
  EXPECT_TRUE(retry.keep_trying(base + 0s));
  EXPECT_TRUE(retry.keep_trying(base + 15s));
  retry.reset();
  EXPECT_TRUE(retry.keep_trying(base + 25s));
}

/**
 * @brief A failure 40 s after the previous one starts a new series.
 */
TEST(CaptureRetryTest, LongGapStartsNewSeries) {
  capture_retry_t retry;
  EXPECT_TRUE(retry.keep_trying(base + 0s));
  EXPECT_TRUE(retry.keep_trying(base + 40s));
}

/**
 * @brief A single frame between failures does not forget them, so the 20 s limit is still reached.
 */
TEST(CaptureRetryTest, OneFrameDoesNotForgetFailures) {
  capture_retry_t retry;
  for (auto t : {0s, 5s, 10s, 15s}) {
    EXPECT_TRUE(retry.keep_trying(base + t));
    retry.working(base + t + 1s, base + t + 4s);
  }
  EXPECT_FALSE(retry.keep_trying(base + 20s));
}

/**
 * @brief A capture that works for 5 s or more forgets the earlier failures.
 */
TEST(CaptureRetryTest, WorkingLongEnoughForgetsFailures) {
  capture_retry_t retry;
  EXPECT_TRUE(retry.keep_trying(base + 0s));
  EXPECT_TRUE(retry.keep_trying(base + 10s));
  retry.working(base + 11s, base + 16s);
  EXPECT_TRUE(retry.keep_trying(base + 21s));
  EXPECT_TRUE(retry.keep_trying(base + 40s));
  EXPECT_FALSE(retry.keep_trying(base + 41s));
}

#endif
