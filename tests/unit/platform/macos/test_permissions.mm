/**
 * @file tests/unit/platform/macos/test_permissions.mm
 * @brief Unit tests for src/platform/macos/permissions.*.
 *        Only the functions in detail are tested here. Nothing that resets permissions or restarts Apollo is called.
 */

// Only compile these tests on macOS
#ifdef __APPLE__

  // standard includes
  #include <chrono>
  #include <filesystem>
  #include <fstream>

  // test includes
  #include "../../../tests_common.h"

  // local includes
  #include <src/platform/macos/permissions.h>

namespace permissions = platf::permissions;
namespace detail = platf::permissions::detail;
namespace fs = std::filesystem;

/**
 * @brief is_check accepts exactly the check arguments.
 */
TEST(PermissionsTest, IsCheckValid) {
  const char *argv[] = {"apollo", "--screen-permission-check"};
  EXPECT_TRUE(detail::is_check(2, argv));
}

/**
 * @brief is_check rejects a missing argument.
 */
TEST(PermissionsTest, IsCheckNoArguments) {
  const char *argv[] = {"apollo"};
  EXPECT_FALSE(detail::is_check(1, argv));
}

/**
 * @brief is_check rejects another option.
 */
TEST(PermissionsTest, IsCheckOtherOption) {
  const char *argv[] = {"apollo", "--help"};
  EXPECT_FALSE(detail::is_check(2, argv));
}

/**
 * @brief is_check rejects extra arguments.
 */
TEST(PermissionsTest, IsCheckExtraArguments) {
  const char *argv[] = {"apollo", "--screen-permission-check", "extra"};
  EXPECT_FALSE(detail::is_check(3, argv));
}

/**
 * @brief must_forget is false when the current signature is unknown.
 */
TEST(PermissionsTest, MustForgetEmptyCurrent) {
  EXPECT_FALSE(detail::must_forget("old", ""));
}

/**
 * @brief must_forget is false when the signatures are the same.
 */
TEST(PermissionsTest, MustForgetSame) {
  EXPECT_FALSE(detail::must_forget("same", "same"));
}

/**
 * @brief must_forget is true when nothing was saved yet.
 */
TEST(PermissionsTest, MustForgetNothingStored) {
  EXPECT_TRUE(detail::must_forget("", "current"));
}

/**
 * @brief must_forget is true when the signatures differ.
 */
TEST(PermissionsTest, MustForgetDifferent) {
  EXPECT_TRUE(detail::must_forget("old", "new"));
}

/**
 * @brief code_requirement is not empty for a signed or ad-hoc signed test binary.
 */
TEST(PermissionsTest, CodeRequirementNotEmpty) {
  EXPECT_FALSE(detail::code_requirement().empty());
}

/**
 * @brief code_requirement gives the same text on two calls.
 */
TEST(PermissionsTest, CodeRequirementStable) {
  EXPECT_EQ(detail::code_requirement(), detail::code_requirement());
}

/**
 * @brief save and load round-trip the requirement, without the final line break.
 */
TEST(PermissionsTest, SaveLoadRoundTrip) {
  auto dir = fs::temp_directory_path() / "apollo-permissions-test-roundtrip";
  fs::create_directories(dir);
  auto file = dir / "macos_permissions";

  EXPECT_TRUE(detail::save(file, "identifier \"test\""));
  EXPECT_EQ(detail::load(file), "identifier \"test\"");

  fs::remove_all(dir);
}

/**
 * @brief load returns an empty string for a file that does not exist.
 */
TEST(PermissionsTest, LoadMissingFile) {
  auto dir = fs::temp_directory_path() / "apollo-permissions-test-missing";
  fs::create_directories(dir);

  EXPECT_EQ(detail::load(dir / "does-not-exist"), "");

  fs::remove_all(dir);
}

/**
 * @brief save returns false when the folder does not exist.
 */
TEST(PermissionsTest, SaveMissingFolder) {
  auto dir = fs::temp_directory_path() / "apollo-permissions-test-no-folder";
  fs::remove_all(dir);

  EXPECT_FALSE(detail::save(dir / "macos_permissions", "requirement"));
}

/**
 * @brief run returns 0 for a program that succeeds.
 */
TEST(PermissionsTest, RunTrue) {
  EXPECT_EQ(detail::run({"/usr/bin/true"}, std::chrono::seconds(5)), 0);
}

/**
 * @brief run returns the exit code of a program that fails.
 */
TEST(PermissionsTest, RunFalse) {
  EXPECT_EQ(detail::run({"/usr/bin/false"}, std::chrono::seconds(5)), 1);
}

/**
 * @brief run returns -1 when the program does not exist.
 */
TEST(PermissionsTest, RunMissingProgram) {
  EXPECT_EQ(detail::run({"/nonexistent/apollo-test-program"}, std::chrono::seconds(5)), -1);
}

/**
 * @brief run stops a program that passes the time limit, and returns before it would have ended.
 */
TEST(PermissionsTest, RunTimeout) {
  auto start = std::chrono::steady_clock::now();
  EXPECT_EQ(detail::run({"/bin/sleep", "5"}, std::chrono::milliseconds(100)), -1);
  EXPECT_LT(std::chrono::steady_clock::now() - start, std::chrono::seconds(2));
}

/**
 * @brief run returns -1 for an empty list of arguments.
 */
TEST(PermissionsTest, RunNoArguments) {
  EXPECT_EQ(detail::run({}, std::chrono::seconds(5)), -1);
}

#endif
