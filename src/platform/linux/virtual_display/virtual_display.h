/**
 * @file src/platform/linux/virtual_display/virtual_display.h
 * @brief Linux virtual display: the single entry point used by process.cpp and main.cpp.
 *
 * Picks a backend automatically:
 *  1. headless: native compositor output (sway, Hyprland) when Apollo captures through Wayland.
 *     No root, no kernel support needed, works with any GPU.
 *  2. kms: EDID override on a free DRM connector, through the root helper. Any compositor or X11,
 *     drivers i915/xe/amdgpu/radeon/nouveau (Intel, AMD, NVIDIA with nouveau; old and new).
 *  3. none: nothing available; Apollo streams the configured display as before.
 */
#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <string_view>

#include "compositor.h"
#include "kms_connector.h"

namespace platf::vdisplay {

  enum class backend_e {
    none,
    headless,  ///< Native compositor output (sway, Hyprland).
    kms,  ///< Fake monitor on a free DRM connector.
  };

  /**
   * @brief "none", "headless", "kms".
   */
  std::string_view to_string(backend_e backend);

  /**
   * @brief What the client asked for.
   */
  struct request_t {
    std::string client_uid;  ///< Stable identity (client or app identity), used for the EDID serial.
    std::string client_name;  ///< Shown as the monitor name.
    std::uint32_t width;
    std::uint32_t height;
    std::uint32_t refresh_millihz;  ///< e.g. 60000, 59940, 120000
  };

  /**
   * @brief A virtual display that exists right now.
   */
  struct session_t {
    backend_e backend {backend_e::none};
    compositor::kind_e desktop {compositor::kind_e::unknown};
    std::string output_name;  ///< Name the capture backends open: "HDMI-A-1", "HEADLESS-1", "APOLLO-1".
    kms::connector_t connector {};  ///< Only meaningful when backend == kms.
  };

  /**
   * @brief Which backend create() would use now; logs the reason (and how to enable the helper).
   *        Cheap, no side effects. Call after platf::init().
   */
  backend_e probe();

  /**
   * @brief Create a virtual display for the request with the best available backend.
   * @return The session, or nullopt if no backend could create it (reasons are logged).
   */
  std::optional<session_t> create(const request_t &request);

  /**
   * @brief Remove a display returned by create(). Safe to call once per session.
   */
  void remove(const session_t &session);

  /**
   * @brief Remove virtual displays left behind by a previous run that crashed (read from the
   *        state file). Call once at startup, after platf::init().
   */
  void cleanup_stale();

  /**
   * @brief State file path. "$XDG_RUNTIME_DIR/apollo-vdisplay.state" when that directory is private
   *        (absolute, a real directory, owned by the user, not group/other-writable); otherwise
   *        "~/.config/sunshine/apollo-vdisplay.state" (the directory is created if missing).
   *        Empty string when no home directory can be found.
   */
  std::string state_file_path();

}  // namespace platf::vdisplay
