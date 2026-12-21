/**
 * @file tests/unit/platform/macos/test_standby.mm
 * @brief Unit tests for src/platform/macos/standby.*.
 *        Only the pure decision function is tested. start() is not called, because it starts a thread that changes the sleep state.
 */

// Only compile these tests on macOS
#ifdef __APPLE__

  // test includes
  #include "../../../tests_common.h"

  // local includes
  #include <src/platform/macos/standby.h>

namespace power = platf::power;
namespace detail = platf::standby::detail;

/**
 * @brief stay_awake is true only for a Mac with a lid that is on the charger.
 */
TEST(StandbyTest, StayAwakeOnlyWithALidOnTheCharger) {
  EXPECT_TRUE(detail::stay_awake(power::lid_e::closed, true));
  EXPECT_TRUE(detail::stay_awake(power::lid_e::open, true));
  EXPECT_FALSE(detail::stay_awake(power::lid_e::none, true));
  EXPECT_FALSE(detail::stay_awake(power::lid_e::closed, false));
  EXPECT_FALSE(detail::stay_awake(power::lid_e::open, false));
  EXPECT_FALSE(detail::stay_awake(power::lid_e::none, false));
}

#endif
