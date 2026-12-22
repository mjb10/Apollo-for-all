/**
 * @file tests/unit/platform/linux/test_output_name.cpp
 * @brief Test platf::is_output_name in src/platform/linux/misc.h.
 */
#ifdef __linux__
  #include "../../../tests_common.h"

  #include <src/platform/linux/misc.h>

  TEST(OutputName, PlainIndexIsNotAName) {
    EXPECT_FALSE(platf::is_output_name(""));
    EXPECT_FALSE(platf::is_output_name("0"));
    EXPECT_FALSE(platf::is_output_name("12"));
  }

  TEST(OutputName, AnythingElseIsAName) {
    EXPECT_TRUE(platf::is_output_name("HDMI-A-1"));
    EXPECT_TRUE(platf::is_output_name("1a"));
    EXPECT_TRUE(platf::is_output_name("-1"));
  }
#endif
