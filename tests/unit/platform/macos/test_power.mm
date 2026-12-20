/**
 * @file tests/unit/platform/macos/test_power.mm
 * @brief Unit tests for src/platform/macos/power.*.
 *        Only pure functions are tested here. Nothing that changes the sleep or display state is called.
 */

// Only compile these tests on macOS
#ifdef __APPLE__

  // test includes
  #include "../../../tests_common.h"

  // local includes
  #include <src/platform/macos/power.h>

namespace power = platf::power;
namespace detail = platf::power::detail;

/**
 * @brief guardian_pid reads the PID from valid guardian arguments.
 */
TEST(PowerTest, GuardianPidValid) {
  const char *argv[] = {"apollo", "--lid-guardian", "12345"};
  EXPECT_EQ(detail::guardian_pid(3, argv), 12345);
}

/**
 * @brief guardian_pid returns 0 when there are no arguments.
 */
TEST(PowerTest, GuardianPidNoArguments) {
  const char *argv[] = {"apollo"};
  EXPECT_EQ(detail::guardian_pid(1, argv), 0);
}

/**
 * @brief guardian_pid returns 0 for another option.
 */
TEST(PowerTest, GuardianPidOtherOption) {
  const char *argv[] = {"apollo", "--help", "12345"};
  EXPECT_EQ(detail::guardian_pid(3, argv), 0);
}

/**
 * @brief guardian_pid returns 0 for text that is not a number.
 */
TEST(PowerTest, GuardianPidNotNumeric) {
  const char *argv[] = {"apollo", "--lid-guardian", "abc"};
  EXPECT_EQ(detail::guardian_pid(3, argv), 0);
}

/**
 * @brief guardian_pid returns 0 when the number has trailing characters.
 */
TEST(PowerTest, GuardianPidTrailingCharacters) {
  const char *argv[] = {"apollo", "--lid-guardian", "12abc"};
  EXPECT_EQ(detail::guardian_pid(3, argv), 0);
}

/**
 * @brief guardian_pid returns 0 for PID 0.
 */
TEST(PowerTest, GuardianPidZero) {
  const char *argv[] = {"apollo", "--lid-guardian", "0"};
  EXPECT_EQ(detail::guardian_pid(3, argv), 0);
}

/**
 * @brief guardian_pid returns 0 for PID 1.
 */
TEST(PowerTest, GuardianPidOne) {
  const char *argv[] = {"apollo", "--lid-guardian", "1"};
  EXPECT_EQ(detail::guardian_pid(3, argv), 0);
}

/**
 * @brief guardian_pid returns 0 for a negative PID.
 */
TEST(PowerTest, GuardianPidNegative) {
  const char *argv[] = {"apollo", "--lid-guardian", "-5"};
  EXPECT_EQ(detail::guardian_pid(3, argv), 0);
}

/**
 * @brief guardian_pid returns 0 when there are extra arguments.
 */
TEST(PowerTest, GuardianPidExtraArguments) {
  const char *argv[] = {"apollo", "--lid-guardian", "12345", "extra"};
  EXPECT_EQ(detail::guardian_pid(4, argv), 0);
}

/**
 * @brief lid reports the same state on two consecutive reads.
 */
TEST(PowerTest, LidIsStableBetweenReads) {
  EXPECT_EQ(power::lid(), power::lid());
}

#endif
