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
 * @brief battery_low never blocks with the charger connected.
 */
TEST(PowerTest, BatteryLowOnCharger) {
  EXPECT_FALSE(detail::battery_low(false, 100));
  EXPECT_FALSE(detail::battery_low(false, 0));
}

/**
 * @brief battery_low is false on the battery above the limit.
 */
TEST(PowerTest, BatteryLowOnBatteryHigh) {
  EXPECT_FALSE(detail::battery_low(true, 100));
  EXPECT_FALSE(detail::battery_low(true, 6));
}

/**
 * @brief battery_low is true on the battery at the limit and below it.
 */
TEST(PowerTest, BatteryLowOnBatteryAtOrBelowLimit) {
  EXPECT_TRUE(detail::battery_low(true, 5));
  EXPECT_TRUE(detail::battery_low(true, 0));
}

/**
 * @brief battery_low is false when the charge is unknown.
 */
TEST(PowerTest, BatteryLowUnknownPercent) {
  EXPECT_FALSE(detail::battery_low(true, -1));
}

/**
 * @brief has_graphics is true when the graphics bit is set.
 */
TEST(PowerTest, HasGraphicsWithBit) {
  EXPECT_TRUE(detail::has_graphics(15));
  EXPECT_TRUE(detail::has_graphics(2));
}

/**
 * @brief has_graphics is false without the graphics bit.
 */
TEST(PowerTest, HasGraphicsWithoutBit) {
  EXPECT_FALSE(detail::has_graphics(0));
  EXPECT_FALSE(detail::has_graphics(1));
  EXPECT_FALSE(detail::has_graphics(0xD));
}

/**
 * @brief keep_lid_awake is true when either the stream or the charger asks for it.
 */
TEST(PowerTest, KeepLidAwakeIfEitherAsks) {
  EXPECT_FALSE(detail::keep_lid_awake(false, false));
  EXPECT_TRUE(detail::keep_lid_awake(true, false));
  EXPECT_TRUE(detail::keep_lid_awake(false, true));
  EXPECT_TRUE(detail::keep_lid_awake(true, true));
}

/**
 * @brief keep_blocked is true with the stream asking whatever the lid state; with only the charger asking, only with the lid closed.
 */
TEST(PowerTest, KeepBlockedOnChargerOnlyWithTheLidClosed) {
  EXPECT_TRUE(detail::keep_blocked(true, false, power::lid_e::open));
  EXPECT_TRUE(detail::keep_blocked(true, false, power::lid_e::closed));
  EXPECT_TRUE(detail::keep_blocked(true, false, power::lid_e::none));
  EXPECT_TRUE(detail::keep_blocked(false, true, power::lid_e::closed));
  EXPECT_FALSE(detail::keep_blocked(false, true, power::lid_e::open));
  EXPECT_FALSE(detail::keep_blocked(false, true, power::lid_e::none));
  EXPECT_FALSE(detail::keep_blocked(false, false, power::lid_e::closed));
}

/**
 * @brief lid reports the same state on two consecutive reads.
 */
TEST(PowerTest, LidIsStableBetweenReads) {
  EXPECT_EQ(power::lid(), power::lid());
}

#endif
