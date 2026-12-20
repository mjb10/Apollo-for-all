/**
 * @file src/platform/macos/control_errors.h
 * @brief Limit on control messages that could not be verified.
 *
 * A damaged control message must not end the stream: it is dropped, and nothing
 * built from it is used. Messages that do not verify are never used, so tolerating
 * them is safe. There is still a limit: if none of the messages can be verified,
 * the key is wrong and the session is useless, so the stream ends.
 */
#pragma once

namespace platf {
  /**
   * @brief Counts control messages that failed verification.
   *        Not thread-safe: only the control thread uses it.
   */
  class control_errors_t {
  public:
    static constexpr int max_in_a_row = 20;  ///< Give up after this many failures in a row.

    /**
     * @brief Note a failure.
     * @return `true` if the limit was reached and the session must end, `false` to keep going.
     */
    bool failed() {
      ++in_a_row_;
      ++total_;
      return in_a_row_ >= max_in_a_row;
    }

    /**
     * @brief Note that a message verified.
     */
    void ok() {
      in_a_row_ = 0;
    }

    /**
     * @brief Failures since the last message that verified.
     */
    int in_a_row() const {
      return in_a_row_;
    }

    /**
     * @brief All failures in this session. Not reset by ok().
     */
    int total() const {
      return total_;
    }

  private:
    int in_a_row_ = 0;  ///< Failures since the last success.
    int total_ = 0;  ///< All failures in this session.
  };
}  // namespace platf
