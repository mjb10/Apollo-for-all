/**
 * @file src/platform/linux/virtual_display/kms_connector.h
 * @brief "Fake monitor" on a free DRM connector, through an EDID override.
 *
 * Works with any compositor and with X11, on drivers that honour the DRM
 * EDID override (i915, xe, amdgpu, radeon, nouveau and most others).
 * The privileged part (debugfs + sysfs writes) is done by the root helper
 * `apollo-vdisplay-helper`, called with `sudo -n` (or directly when running as root).
 *
 * Standard library + POSIX only: no Boost, no logging (callers log the returned errors).
 */
#pragma once

#include <chrono>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace platf::vdisplay::kms {

  /**
   * @brief A DRM connector as seen in /sys/class/drm/<card>-<name>.
   */
  struct connector_t {
    std::string card;  ///< "card1"
    std::string name;  ///< "HDMI-A-1": same name compositors and xrandr use.
    std::string sysfs_path;  ///< "/sys/class/drm/card1-HDMI-A-1"
    std::string driver;  ///< Kernel driver of the card: "i915", "xe", "amdgpu", "radeon", "nouveau", "nvidia"... ("" if unknown)
    std::string pci_slot;  ///< "0000:00:02.0" (basename of /sys/class/drm/<card>/device), "" if not a PCI device.
    bool connected;  ///< /sys/class/drm/<card>-<name>/status == "connected"
  };

  /**
   * @brief List every connector under sysfs_root (entries named card<N>-<connector>).
   * @param sysfs_root Normally "/sys/class/drm"; tests pass a fake tree.
   */
  std::vector<connector_t> list_connectors(const std::string &sysfs_root = "/sys/class/drm");

  /**
   * @brief Whether the driver is expected to honour an EDID override.
   * @return false only for drivers known not to ("nvidia", the proprietary driver); true otherwise.
   */
  bool driver_supports_edid_override(const std::string &driver);

  /**
   * @brief Pick the best free connector for a virtual monitor.
   *
   * Rules: only disconnected connectors; skip types eDP, LVDS, DSI, DPI, Writeback, Virtual,
   * Unknown, SPI, USB, TV, SVIDEO, Composite, Component, 9PinDIN; skip drivers for which
   * driver_supports_edid_override() is false. Prefer connectors on `preferred_card` when it is
   * not empty, then by type: HDMI-A > HDMI-B > DVI-D > DVI-I > DP > DVI-A > VGA, then by card
   * number and connector number (lowest first).
   */
  std::optional<connector_t> pick_free_connector(const std::vector<connector_t> &connectors, const std::string &preferred_card = {});

  /**
   * @brief Result of running the helper.
   */
  struct helper_result_t {
    int exit_code;  ///< Process exit code; -1 if it could not be started or timed out.
    std::string output;  ///< stdout + stderr, for logs.
  };

  /**
   * @brief Absolute path of the installed helper, or "" if none is found.
   *
   * Search order: $APOLLO_VDISPLAY_HELPER (if set and executable),
   * /usr/local/libexec/apollo/apollo-vdisplay-helper, /usr/libexec/apollo/apollo-vdisplay-helper.
   */
  std::string find_helper();

  /**
   * @brief Run the helper with the given arguments.
   *
   * As root it runs the helper directly; otherwise `sudo -n <helper> args...` (never prompts).
   * Uses fork/exec (no shell) and kills the child after `timeout`.
   */
  helper_result_t run_helper(const std::vector<std::string> &args, std::chrono::milliseconds timeout = std::chrono::seconds(10));

  /**
   * @brief True if the helper is installed and `helper check` exits with 0.
   */
  bool helper_available();

  /**
   * @brief Connect the virtual monitor: `helper attach <card> <name> <edid-hex>`, then wait until
   *        the connector status becomes "connected".
   * @param edid EDID bytes; when empty, "none" is passed and the kernel's fallback modes are used.
   * @param error Filled with a human readable reason on failure.
   */
  bool attach(const connector_t &connector, const std::vector<std::uint8_t> &edid, std::string &error, std::chrono::milliseconds timeout = std::chrono::seconds(5));

  /**
   * @brief Disconnect it again: `helper detach <card> <name>`, then wait for "disconnected".
   */
  bool detach(const connector_t &connector, std::string &error, std::chrono::milliseconds timeout = std::chrono::seconds(5));

  /**
   * @brief Poll <sysfs_path>/status every 100 ms until it matches `connected` or the timeout expires.
   */
  bool wait_for_status(const connector_t &connector, bool connected, std::chrono::milliseconds timeout);

}  // namespace platf::vdisplay::kms
