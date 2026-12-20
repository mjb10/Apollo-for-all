/**
 * @file src/platform/macos/power.h
 * @brief Lid state and sleep control for macOS: keeps the Mac awake with the lid closed while streaming.
 *
 * A kernel flag (kPMSetClamshellSleepState) lets the Mac stay awake with the lid closed. That flag survives
 * the process that set it, so a small guardian process (this same binary, started with guardian_flag) waits
 * for Apollo to exit and then restores the normal behavior.
 */
#pragma once

namespace platf::power {

  /**
   * @brief State of the lid.
   */
  enum class lid_e {
    none,  ///< This Mac has no lid (Mac mini, iMac, Mac Studio).
    open,  ///< The lid is open.
    closed,  ///< The lid is closed.
  };

  /**
   * @brief State of the lid, read from the IORegistry. Cheap enough to poll.
   * @return lid_e::none, lid_e::open or lid_e::closed.
   */
  lid_e lid();

  /**
   * @brief Keep the Mac awake when the lid is closed, or go back to the normal behavior.
   * @param prevent true to stay awake with the lid closed, false to restore the normal behavior.
   * @return Whether the change was applied.
   */
  bool prevent_lid_sleep(bool prevent);

  /**
   * @brief Keep the displays on while somebody is streaming. A normal power assertion: macOS drops it if Apollo exits.
   * @param on true to keep the displays on, false to release the assertion.
   */
  void keep_display_on(bool on);

  /**
   * @brief Turn the displays on, as if somebody had touched the keyboard.
   */
  void wake_display();

  /**
   * @brief Undo what an Apollo that crashed may have left. Call once at startup.
   */
  void reset();

  /**
   * @brief Body of the guardian process: waits until @p pid exits, restores the lid behavior and returns the exit code.
   * @param pid Process ID of the Apollo instance to watch.
   * @return 0 on success, 1 if the lid behavior could not be restored or the process could not be watched.
   */
  int guardian(int pid);

  namespace detail {

    /// Argument that makes this binary run as the guardian process.
    inline constexpr char guardian_flag[] = "--lid-guardian";

    /**
     * @brief Read the PID from the guardian arguments.
     * @param argc Number of arguments.
     * @param argv Arguments, as given to main().
     * @return The PID, or 0 if these are not guardian arguments.
     */
    int guardian_pid(int argc, const char *const argv[]);
  }  // namespace detail
}  // namespace platf::power
