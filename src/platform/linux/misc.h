/**
 * @file src/platform/linux/misc.h
 * @brief Miscellaneous declarations for Linux.
 */
#pragma once

// standard includes
#include <string>
#include <unistd.h>
#include <vector>

// local includes
#include "src/utility.h"

KITTY_USING_MOVE_T(file_t, int, -1, {
  if (el >= 0) {
    close(el);
  }
});

enum class window_system_e {
  NONE,  ///< No window system
  X11,  ///< X11
  WAYLAND,  ///< Wayland
};

extern window_system_e window_system;

namespace dyn {
  typedef void (*apiproc)(void);

  int load(void *handle, const std::vector<std::tuple<apiproc *, const char *>> &funcs, bool strict = true);
  void *handle(const std::vector<const char *> &libs);

}  // namespace dyn

namespace platf {
  /**
   * @brief True when screen capture uses the Wayland backend (wlr-export-dmabuf).
   */
  bool wayland_capture_active();

  /**
   * @brief Whether a display name selects an output by its name, instead of by a plain index.
   * @param name The display name, for example `HDMI-A-1` or `0`.
   * @return True if the name has any character that is not a digit.
   */
  inline bool is_output_name(const std::string &name) {
    for (char c : name) {
      if (c < '0' || c > '9') {
        return true;
      }
    }

    return false;
  }
}  // namespace platf
