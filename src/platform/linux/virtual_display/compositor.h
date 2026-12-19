/**
 * @file src/platform/linux/virtual_display/compositor.h
 * @brief Talk to the running compositor / X server to create or configure outputs.
 *
 * - sway / wlroots and Hyprland can create "headless" outputs natively: no root and no kernel
 *   support needed, rendered by whatever GPU the compositor uses (NVIDIA, Intel, AMD).
 * - Every other desktop (niri, KDE, GNOME, X11...) gets a real connector from kms_connector.h;
 *   configure_output() then makes sure it is enabled with the requested mode.
 *
 * Standard library + POSIX only: no Boost, no logging. Commands are run with fork/exec, never
 * through a shell, and every name passed to a command is validated first.
 */
#pragma once

#include <chrono>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace platf::vdisplay::compositor {

  enum class kind_e {
    unknown,
    sway,  ///< $SWAYSOCK set
    hyprland,  ///< $HYPRLAND_INSTANCE_SIGNATURE set
    niri,  ///< $NIRI_SOCKET set
    kde,  ///< $XDG_CURRENT_DESKTOP contains "KDE"
    gnome,  ///< $XDG_CURRENT_DESKTOP contains "GNOME"
    other_wayland,  ///< $WAYLAND_DISPLAY set, none of the above
    x11,  ///< only $DISPLAY set
  };

  /**
   * @brief Detect the running desktop from the environment, in the order of the enum above.
   */
  kind_e detect();

  /**
   * @brief "sway", "hyprland", "niri", "kde", "gnome", "wayland", "x11", "unknown".
   */
  std::string_view to_string(kind_e kind);

  /**
   * @brief Whether create_headless() is implemented for this desktop (sway and hyprland).
   */
  bool supports_headless(kind_e kind);

  /**
   * @brief Create a native headless output with the given mode.
   *
   * sway:     `swaymsg -t get_outputs -r` before/after `swaymsg create_output`, find the new
   *           HEADLESS-N, then `swaymsg output HEADLESS-N mode --custom WxH@R.RRRHz`.
   * hyprland: `hyprctl output create headless APOLLO-<n>`, then
   *           `hyprctl keyword monitor APOLLO-<n>,WxH@R.RRR,auto,1`.
   * @return The output name, or nullopt on failure (error filled).
   */
  std::optional<std::string> create_headless(kind_e kind, std::uint32_t width, std::uint32_t height, std::uint32_t refresh_millihz, std::string &error);

  /**
   * @brief Remove an output made by create_headless(): `swaymsg output NAME unplug` /
   *        `hyprctl output remove NAME`.
   */
  bool remove_headless(kind_e kind, const std::string &output_name, std::string &error);

  /**
   * @brief Make sure a freshly connected output is enabled and uses the requested mode.
   *
   * niri:     `niri msg output NAME on`, then `niri msg output NAME mode WxH@R.RRR`; if that
   *           fails, `niri msg output NAME custom-mode WxH@R.RRR`.
   * sway:     `swaymsg output NAME enable mode --custom WxH@R.RRRHz`
   * hyprland: `hyprctl keyword monitor NAME,WxH@R.RRR,auto,1`
   * kde:      `kscreen-doctor output.NAME.enable output.NAME.mode.WxH@R` (R rounded to integer Hz)
   * x11:      `xrandr --output NAME --mode WxH --rate R.RRR`; if the mode is missing, add it first
   *           with `xrandr --newmode` / `--addmode` using a modeline from edid::cvt_rb2(), then
   *           `xrandr --output NAME --mode <name> --right-of <first other connected output>`.
   * gnome / other_wayland / unknown: nothing to do (they enable new monitors with the EDID
   *           preferred mode); return true.
   * A missing tool (command not found) is not an error: return true and leave it to the desktop.
   */
  bool configure_output(kind_e kind, const std::string &output_name, std::uint32_t width, std::uint32_t height, std::uint32_t refresh_millihz, std::string &error);

  /**
   * @brief Run argv[0] (searched in PATH) with fork/execvp, no shell. Captures stdout+stderr
   *        into `output` (if not null). Kills the child (SIGKILL) after `timeout`.
   * @return Exit code, 127 if the program was not found, -1 on timeout or spawn failure.
   */
  int run(const std::vector<std::string> &argv, std::string *output = nullptr, std::chrono::milliseconds timeout = std::chrono::seconds(5));

  /**
   * @brief Accept only output names made of [A-Za-z0-9_.-], 1..64 chars.
   */
  bool valid_output_name(std::string_view name);

  /**
   * @brief "WxH@R.RRR" with three decimals, e.g. format_mode(1920, 1080, 59940) == "1920x1080@59.940".
   */
  std::string format_mode(std::uint32_t width, std::uint32_t height, std::uint32_t refresh_millihz);

}  // namespace platf::vdisplay::compositor
