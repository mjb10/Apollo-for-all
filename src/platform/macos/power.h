/**
 * @file src/platform/macos/power.h
 * @brief Lid state and sleep control for macOS: keeps the Mac awake with the lid closed while streaming.
 *
 * A kernel flag (kPMSetClamshellSleepState) lets the Mac stay awake with the lid closed. That flag survives
 * the process that set it, so a small guardian process (this same binary, started with guardian_flag) waits
 * for Apollo to exit and then restores the normal behavior. The guardian also restores block_sleep().
 */
#pragma once

// standard includes
#include <cstdint>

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
   * @brief Block every kind of sleep while somebody streams with the lid closed, or allow it again.
   *
   * prevent_lid_sleep() is not enough: macOS clears its flag when the charger is unplugged. This uses
   * "pmset disablesleep", which needs the administrator permission (see lid_permission.h). Without that
   * permission it does nothing and the stream still works until the charger is unplugged.
   * Never blocks sleep with the battery almost empty. Cheap to call again and again.
   * @return Whether sleep is blocked when the call returns: true if Apollo blocked it, or if the user had already
   *         disabled sleep with pmset. false in every other case.
   */
  bool block_sleep(bool block);

  /**
   * @brief Keep the displays on while somebody is streaming. A normal power assertion: macOS drops it if Apollo exits.
   * @param on true to keep the displays on, false to release the assertion.
   */
  void keep_display_on(bool on);

  /**
   * @brief Whether the Mac can show images. With the lid closed macOS can be half awake (dark wake): programs run, but every display stays off.
   * @return false only when macOS reports that it cannot show images. true if the property cannot be read.
   */
  bool fully_awake();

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

    /// Battery percentage at or below which sleep is never blocked.
    inline constexpr int low_battery_percent = 5;

    /**
     * @brief Whether the battery is too low to keep the Mac awake.
     * @param on_battery true if the Mac runs on the battery.
     * @param percent Charge in percent, or -1 if unknown.
     * @return true only when on the battery with a known charge at or below low_battery_percent.
     */
    bool battery_low(bool on_battery, int percent);

    /// Value of kIOPMSystemCapabilityGraphics, which is not in the public headers.
    inline constexpr std::int64_t capability_graphics = 0x2;

    /**
     * @brief Whether the system capabilities allow showing images.
     * @param capabilities Value of the System Capabilities property of IOPMrootDomain.
     * @return true if the graphics bit is set.
     */
    bool has_graphics(std::int64_t capabilities);
  }  // namespace detail
}  // namespace platf::power
