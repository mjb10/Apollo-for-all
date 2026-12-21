/**
 * @file src/platform/macos/virtual_display/virtual_display.h
 * @brief macOS virtual display: the single entry point used by process.cpp and the macOS input code.
 *
 * Uses CGVirtualDisplay, a private CoreGraphics class (Apple has no public API for this). It needs no
 * driver, no root and no entitlement, but a macOS update can change it: every failure is logged and
 * reported as "not available", and Apollo streams the configured display as before.
 * The display belongs to this process, so macOS removes it if Apollo crashes.
 */
#pragma once

// standard includes
#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

// local includes
#include "src/platform/macos/power.h"

namespace platf::vdisplay {

  /**
   * @brief State of the virtual display feature, as last checked or used.
   */
  enum class status_e {
    unknown,  ///< Not checked yet (the option is disabled).
    ready,  ///< It worked the last time it was used or checked.
    unavailable,  ///< This macOS version does not have the private classes Apollo needs.
    failed,  ///< The classes exist, but macOS did not create the display as requested.
  };

  /**
   * @brief Name of a status, for the web interface and the logs.
   */
  std::string_view to_string(status_e status);

  /**
   * @brief Current status. Lock-free.
   */
  status_e status();

  /**
   * @brief Test the virtual display once per macOS build. Creates a temporary display (never made primary)
   *        only when `state_file` does not hold the current build. Thread-safe.
   * @return The new status.
   */
  status_e check(const std::filesystem::path &state_file);

  /**
   * @brief What the client asked for.
   */
  struct request_t {
    std::string client_uid;  ///< Stable identity (client or app identity), used for the display serial.
    std::string client_name;  ///< Shown as the display name.
    std::uint32_t width;  ///< Pixels.
    std::uint32_t height;  ///< Pixels.
    std::uint32_t refresh_millihz;  ///< e.g. 60000, 59940, 120000
    bool hdr = false;  ///< The client asked for HDR: the display is created with HDR headroom.
  };

  /**
   * @brief A virtual display that exists right now.
   */
  struct session_t {
    std::uint32_t display_id {};  ///< CGDirectDisplayID.
    std::string output_name;  ///< The display ID as text, as the capture code expects it.
  };

  /**
   * @brief Create a virtual display for the request and make it the primary display.
   *        Only one exists at a time: a previous one is removed first. Thread-safe.
   * @return The session, or nullopt if it could not be created (the reason is logged).
   */
  std::optional<session_t> create(const request_t &request);

  /**
   * @brief Give the primary role back and remove the display. Does nothing if it is already gone.
   */
  void remove(const session_t &session);

  /**
   * @brief Start following the lid for an app that is being streamed: creates the virtual display now if it is needed,
   *        and from then on creates or removes it when the lid or the monitors change. Replaces a previous call.
   */
  void follow(const request_t &request);

  /**
   * @brief Stop following and remove the virtual display, if any. Does nothing if follow was not called.
   */
  void unfollow();

  /**
   * @brief Tell whether at least one client is connected to the app being followed.
   */
  void set_client_connected(bool connected);

  /**
   * @brief Decide again right now. Called before a capture is opened. Does nothing if follow was not called.
   */
  void refresh();

  /**
   * @brief ID of the virtual display being streamed, or 0 if there is none. Lock-free.
   */
  std::uint32_t active_display();

  /**
   * @brief Pure helpers, exposed for the tests.
   */
  namespace detail {
    /**
     * @brief Mode to ask macOS for. The framebuffer is always the size requested by the client.
     */
    struct display_mode_t {
      std::uint32_t width;  ///< Points (half the pixels when hidpi).
      std::uint32_t height;  ///< Points (half the pixels when hidpi).
      bool hidpi;  ///< Retina (2x) mode.
    };

    /**
     * @brief Position of a display in the global desktop space, in points.
     */
    struct placement_t {
      std::uint32_t display_id;
      std::int32_t x;
      std::int32_t y;
    };

    /**
     * @brief Retina from 1600 pixels of height (4K, iPad, MacBook), so the interface is not tiny. 1x otherwise,
     *        and whenever a side is odd.
     */
    display_mode_t choose_mode(std::uint32_t width, std::uint32_t height);

    /**
     * @brief Stable non-zero serial for a client identity, so macOS remembers each client's display settings.
     */
    std::uint32_t serial_from_uid(std::string_view uid);

    /**
     * @brief Value for the undocumented transferFunction of CGVirtualDisplayMode. 1 gives the display HDR headroom
     *        (EDR 5 on macOS 15.8, tested on 2026-12-20); 0 is SDR. 2 to 4 gave SDR too.
     */
    std::uint32_t transfer_function(bool hdr);

    /**
     * @brief Shift every display so that `primary` ends at (0, 0), which is what makes it primary in macOS.
     * @return The new placements, or an empty list if `primary` is not among them.
     */
    std::vector<placement_t> arrange(const std::vector<placement_t> &displays, std::uint32_t primary);
    /**
     * @brief Build version of macOS (for example "24G416"), used to know when the check must run again.
     * @return The version, or an empty string if it cannot be read.
     */
    std::string os_build();

    /**
     * @brief A display that is online, as seen by the lid logic.
     */
    struct display_info_t {
      std::uint32_t display_id;  ///< CGDirectDisplayID.
      bool builtin;  ///< The panel of the Mac itself.
      bool unnamed = false;  ///< macOS knows the screen but gives it no name: the placeholder it shows when no display is on. It shows no image.
    };

    /**
     * @brief Whether there is a real display somebody can look at. `displays` are the online ones without Apollo's own.
     *        The built-in panel does not count while the lid is closed. A display without a name does not count either.
     */
    bool has_real_display(const std::vector<display_info_t> &displays, power::lid_e lid);

    /**
     * @brief Whether the virtual display must exist: never with the lid open, and only if the app is in use and there is no real display.
     */
    bool wants_virtual(bool in_use, power::lid_e lid, bool real_display);
  }  // namespace detail

}  // namespace platf::vdisplay
