/**
 * @file src/platform/macos/permissions.h
 * @brief Renews the macOS permissions when the signature of Apollo changes.
 *
 * macOS ties the permissions (screen recording, accessibility, audio) to the signature of the app. When the
 * signature changes, the permission saved for the old one never matches again, and turning it off and on in
 * Settings does not fix it. The only way out is to reset the permissions with tccutil and grant them again.
 * This module does that once per signature, every time Apollo opens with a new one (each version has its own),
 * remembers which signature has the permission, and restarts Apollo when the user grants screen capture, because
 * macOS only applies that permission on the next launch.
 */
#pragma once

// standard includes
#include <chrono>
#include <filesystem>
#include <string>
#include <vector>

namespace platf::permissions {

  /**
   * @brief Forget the permissions given to an Apollo signed differently, and start again if there was something to forget.
   * Called at every start, before checking the permissions: does nothing when the signature did not change.
   * @param file File where the signature that has the permission is saved.
   */
  void forget_stale(const std::filesystem::path &file);

  /**
   * @brief Remember the signature that has the screen capture permission.
   * @param file File where the signature is saved.
   */
  void remember(const std::filesystem::path &file);

  /**
   * @brief Wait in the background until the user grants screen capture, then restart Apollo.
   */
  void restart_when_granted();

  /**
   * @brief Ask for the accessibility permission, needed for the mouse and the keyboard, if it is missing.
   */
  void request_accessibility();

  /**
   * @brief Body of the process started with check_flag: 0 if screen capture is allowed, 1 if not.
   * @return 0 or 1, as described above.
   */
  int check();

  namespace detail {

    /// Argument that makes this binary run as the screen capture check process.
    inline constexpr char check_flag[] = "--screen-permission-check";

    /**
     * @brief Read the check argument.
     * @param argc Number of arguments.
     * @param argv Arguments, as given to main().
     * @return true if these are exactly the check arguments.
     */
    bool is_check(int argc, const char *const argv[]);

    /**
     * @brief Decide whether the saved permissions belong to another signature.
     * @param stored Signature saved in the file.
     * @param current Signature of this process.
     * @return true if current is known and differs from stored.
     */
    bool must_forget(const std::string &stored, const std::string &current);

    /**
     * @brief Signature requirement of this process.
     * @return The requirement, or an empty string if it could not be read.
     */
    std::string code_requirement();

    /**
     * @brief Read a file saved by save().
     * @param file File to read.
     * @return The content without the final line breaks, or an empty string if the file does not exist.
     */
    std::string load(const std::filesystem::path &file);

    /**
     * @brief Save a signature requirement.
     * @param file File to write.
     * @param requirement Requirement to save.
     * @return Whether the file was written.
     */
    bool save(const std::filesystem::path &file, const std::string &requirement);

    /**
     * @brief Run a program and wait for it, with a time limit.
     * @param args Program path (absolute) followed by its arguments.
     * @param timeout Longest time to wait. The program is killed after it.
     * @return The exit code, or -1 if it could not run, was killed by a signal or passed the time limit.
     */
    int run(const std::vector<std::string> &args, std::chrono::milliseconds timeout);
  }  // namespace detail
}  // namespace platf::permissions
