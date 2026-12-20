/**
 * @file src/platform/macos/lid_permission.h
 * @brief Asks once for the administrator permission that keeps the Mac awake with the lid closed.
 *
 * Keeping the Mac awake with the lid closed and the charger unplugged needs `pmset -a disablesleep`, which only root
 * can run. This module asks the user once, with the standard macOS password dialog, to install a sudoers rule that
 * lets this user run exactly two commands without a password: `pmset -a disablesleep 1` and `pmset -a disablesleep 0`.
 * The password is requested and received by macOS, never by Apollo.
 */
#pragma once

// standard includes
#include <filesystem>
#include <string>

namespace platf::lid_permission {

  /**
   * @brief Ask once, in the background, for the administrator permission that keeps the Mac awake with the lid closed.
   * @param file File where the answer is saved, so the question is not asked again.
   */
  void request(const std::filesystem::path &file);

  /**
   * @brief Body of the process started with request_flag: shows the macOS password dialog and installs the rule.
   * @return 0 if the rule was installed, 2 if the user cancelled, 1 for any other failure.
   */
  int install();

  namespace detail {

    /// Argument that makes this binary run as the install process.
    inline constexpr char request_flag[] = "--lid-permission";

    /**
     * @brief Read the install argument.
     * @param argc Number of arguments.
     * @param argv Arguments, as given to main().
     * @return true if these are exactly the install arguments.
     */
    bool is_request(int argc, const char *const argv[]);

    /**
     * @brief Path of the sudoers rule of a user.
     * @param uid Numeric user id.
     * @return "/etc/sudoers.d/apollo-lid-<uid>".
     */
    std::string rule_path(unsigned int uid);

    /**
     * @brief Text of the sudoers rule of a user.
     * @param uid Numeric user id.
     * @return Two lines, each ending in a line break: a comment and the NOPASSWD rule for the two pmset commands.
     */
    std::string rule(unsigned int uid);

    /**
     * @brief Shell script that installs the rule. It runs as root.
     * @param uid Numeric user id. It is the only variable part of the script.
     * @return Script for /bin/sh.
     */
    std::string install_script(unsigned int uid);

    /**
     * @brief Quote a text as an AppleScript string literal.
     * @param text Text to quote.
     * @return The text between double quotes, with backslashes and double quotes escaped.
     */
    std::string apple_script_quote(const std::string &text);

    /**
     * @brief AppleScript that runs a shell script with administrator privileges.
     * @param shell Shell script to run.
     * @param prompt Text shown in the password dialog.
     * @return AppleScript source.
     */
    std::string apple_script(const std::string &shell, const std::string &prompt);

    /**
     * @brief Text of the password dialog in the language of the system.
     * @param language Preferred language, for example "es-AR". Spanish if it starts with "es", English otherwise.
     * @return The prompt.
     */
    std::string prompt_text(const std::string &language);
  }  // namespace detail
}  // namespace platf::lid_permission
