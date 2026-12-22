/**
 * @file src/platform/macos/encode_wait.h
 * @brief Decides how many frames may wait inside the VideoToolbox encoder.
 */
#pragma once

// standard includes
#include <chrono>

namespace platf {
  /**
   * @brief Tells whether one frame may wait inside the encoder while the next one starts.
   *        With none, each frame comes out sooner. With one, the encoder works without pauses and reaches more frames per second.
   *        More than one only adds delay: see "Video delay on macOS" in STATUS.md.
   */
  class encode_pacer_t {
  public:
    using clock = std::chrono::steady_clock;

    /**
     * @brief Add the time that one frame kept the encoder busy.
     * @param start When the frame was given to the encoder.
     * @param end When the encoder was free for the next frame.
     * @param fps Frames per second of the stream. The load is checked each time this many frames were added.
     * @return `true` the first time that the encoder is at its limit.
     */
    bool add(clock::time_point start, clock::time_point end, int fps) {
      if (since == clock::time_point {}) {
        since = start;
      }
      busy += end - start;
      if (++frames < fps) {
        return false;
      }

      const bool at_limit = busy > (end - since) * 0.9;
      since = end;
      busy = {};
      frames = 0;
      if (!at_limit || one_waits) {
        return false;
      }
      one_waits = true;
      return true;
    }

    // shortcut: it never goes back to `false` in the same stream, because FFmpeg cannot return two packets at once to catch up. If that matters, encode with VideoToolbox directly, without FFmpeg.
    bool one_waits = false;  ///< Whether one frame may wait.

  private:
    clock::time_point since {};  ///< Start of the current check.
    clock::duration busy {};  ///< Time that the encoder was busy since then.
    int frames = 0;  ///< Frames added since then.
  };
}  // namespace platf
