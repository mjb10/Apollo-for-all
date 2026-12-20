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
     * @brief Note that the capture works.
     */
    void reset() {
      first.reset();
    }

  private:
    std::optional<time_point> first;  ///< First failure of the current series.
    time_point last {};  ///< Most recent failure.
  };
}  // namespace platf
