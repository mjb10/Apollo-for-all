/**
 * @file tests/unit/platform/macos/test_lid_permission.mm
 * @brief Unit tests for src/platform/macos/lid_permission.*.
 *        Only the functions in detail are tested here. Nothing that asks for the password, installs the rule or
 *        runs the AppleScript is called.
 */

// Only compile these tests on macOS
#ifdef __APPLE__

  // standard includes
  #include <chrono>
  #include <string>

  // platform includes
  #include <Foundation/Foundation.h>

  // test includes
  #include "../../../tests_common.h"

  // local includes
  #include <src/platform/macos/lid_permission.h>
  #include <src/platform/macos/permissions.h>

namespace lid = platf::lid_permission;
namespace detail = platf::lid_permission::detail;

/**
 * @brief is_request accepts exactly the install arguments.
 */
TEST(LidPermissionTest, IsRequestValid) {
  const char *argv[] = {"apollo", "--lid-permission"};
  EXPECT_TRUE(detail::is_request(2, argv));
}

/**
 * @brief is_request rejects a missing argument.
 */
TEST(LidPermissionTest, IsRequestNoArguments) {
  const char *argv[] = {"apollo"};
  EXPECT_FALSE(detail::is_request(1, argv));
}

/**
 * @brief is_request rejects another option.
 */
TEST(LidPermissionTest, IsRequestOtherOption) {
  const char *argv[] = {"apollo", "--help"};
  EXPECT_FALSE(detail::is_request(2, argv));
}

/**
 * @brief is_request rejects extra arguments.
 */
TEST(LidPermissionTest, IsRequestExtraArguments) {
  const char *argv[] = {"apollo", "--lid-permission", "extra"};
  EXPECT_FALSE(detail::is_request(3, argv));
}

/**
 * @brief rule_path names the sudoers file of the user by its number.
 */
TEST(LidPermissionTest, RulePath) {
  EXPECT_EQ(detail::rule_path(501), "/etc/sudoers.d/apollo-lid-501");
}

/**
 * @brief rule has exactly the two lines that allow the two pmset commands.
 */
TEST(LidPermissionTest, RuleExact) {
  EXPECT_EQ(
    detail::rule(501),
    "# Lets Apollo keep this Mac awake with the lid closed while streaming. Delete this file to undo it.\n"
    "#501 ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0\n"
  );
}

/**
 * @brief rule has no wildcard and no single quote, and allows only the two pmset commands.
 */
TEST(LidPermissionTest, RuleOnlyTwoCommands) {
  auto text = detail::rule(501);
  EXPECT_EQ(text.find('*'), std::string::npos);
  EXPECT_EQ(text.find('\''), std::string::npos);

  std::string command = "/usr/bin/pmset -a disablesleep ";
  size_t count = 0;
  for (auto pos = text.find(command); pos != std::string::npos; pos = text.find(command, pos + 1)) {
    ++count;
  }
  EXPECT_EQ(count, 2u);
}

/**
 * @brief install_script validates the rule before moving it into place, and stops on the first error.
 */
TEST(LidPermissionTest, InstallScriptOrder) {
  auto script = detail::install_script(501);
  auto check = script.find("visudo -cqf");
  auto move = script.find("mv -f");
  EXPECT_NE(check, std::string::npos);
  EXPECT_NE(move, std::string::npos);
  EXPECT_LT(check, move);
  EXPECT_NE(script.find("set -e"), std::string::npos);
  EXPECT_NE(script.find(detail::rule_path(501)), std::string::npos);
}

/**
 * @brief install_script quotes the rule lines with single quotes, and the rule lines contain no single quote.
 */
TEST(LidPermissionTest, InstallScriptQuotesRule) {
  auto script = detail::install_script(501);
  EXPECT_NE(script.find("'#501 ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0'"), std::string::npos);
}

/**
 * @brief apple_script_quote wraps plain text in double quotes.
 */
TEST(LidPermissionTest, AppleScriptQuotePlain) {
  EXPECT_EQ(detail::apple_script_quote("abc"), "\"abc\"");
}

/**
 * @brief apple_script_quote escapes double quotes.
 */
TEST(LidPermissionTest, AppleScriptQuoteDoubleQuote) {
  EXPECT_EQ(detail::apple_script_quote("a\"b"), "\"a\\\"b\"");
}

/**
 * @brief apple_script_quote escapes backslashes.
 */
TEST(LidPermissionTest, AppleScriptQuoteBackslash) {
  EXPECT_EQ(detail::apple_script_quote("a\\b"), "\"a\\\\b\"");
}

/**
 * @brief prompt_text is in Spanish for Spanish systems.
 */
TEST(LidPermissionTest, PromptSpanish) {
  EXPECT_TRUE(detail::prompt_text("es-AR").starts_with("Apollo necesita permiso"));
  EXPECT_TRUE(detail::prompt_text("es").starts_with("Apollo necesita permiso"));
}

/**
 * @brief prompt_text is in English for any other language, or none.
 */
TEST(LidPermissionTest, PromptEnglish) {
  EXPECT_TRUE(detail::prompt_text("en-US").starts_with("Apollo needs administra"));
  EXPECT_TRUE(detail::prompt_text("pt-BR").starts_with("Apollo needs administra"));
  EXPECT_TRUE(detail::prompt_text("").starts_with("Apollo needs administra"));
}

/**
 * @brief The AppleScript compiles. It is never run.
 */
TEST(LidPermissionTest, AppleScriptCompiles) {
  auto source = detail::apple_script(detail::install_script(501), detail::prompt_text("es"));
  NSAppleScript *script = [[NSAppleScript alloc] initWithSource:[NSString stringWithUTF8String:source.c_str()]];
  ASSERT_NE(script, nil);
  NSDictionary *error = nil;
  EXPECT_TRUE([script compileAndReturnError:&error]);
  EXPECT_EQ(error, nil);
  [script release];
}

/**
 * @brief The install script has valid shell syntax. It is only parsed, never run.
 */
TEST(LidPermissionTest, InstallScriptSyntax) {
  EXPECT_EQ(platf::permissions::detail::run({"/bin/sh", "-n", "-c", detail::install_script(501)}, std::chrono::seconds(5)), 0);
}

#endif
