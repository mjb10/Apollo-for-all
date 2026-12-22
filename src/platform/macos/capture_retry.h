/**
 * @file src/platform/macos/capture_retry.h
 * @brief Time limit for a macOS capture that keeps failing.
 */
#pragma once

// standard includes
#include <chrono>
#include <optional>

namespace platf {
  /**
   * @brief Decides whether a failing capture is rebuilt again or the stream ends.
   *        Not thread-safe: only the capture thread uses it.
   */
  class capture_retry_t {
  public:
    using time_point = std::chrono::steady_clock::time_point;

    /// Give up after failing for this long. Waking the Mac and creating the virtual display can take several seconds.
    static constexpr auto limit = std::chrono::seconds {20};
    static constexpr auto series_gap = std::chrono::seconds {30};  ///< A failure this long after the previous one starts a new series.
    static constexpr auto healthy_after = std::chrono::seconds {5};  ///< A capture must work for this long before the earlier failures are forgotten.

    /**
     * @brief Note a failure.
     * @return `true` to try again, `false` to give up. After giving up, the next failure starts from zero.
     */
    bool keep_trying(time_point now) {
      if (!first || now - last > series_gap) {
        first = now;
      }
      last = now;
      if (now - *first < limit) {
        return true;
      }
      reset();
      return false;
    }

    /**
     * @brief Forget the failures seen so far.
     */
    void reset() {
      first.reset();
    }

    /**
     * @brief Note that the current capture still works. A single frame is not enough: macOS may deliver one and fail again.
     * @param first_frame When the current capture delivered its first frame.
     */
    void working(time_point first_frame, time_point now) {
      if (now - first_frame >= healthy_after) {
        reset();
      }
    }

  private:
    std::optional<time_point> first;  ///< First failure of the current series.
    time_point last {};  ///< Most recent failure.
  };
}  // namespace platf
