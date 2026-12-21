/**
 * @file src/platform/macos/standby.h
 * @brief Keeps the Mac awake while it is on the charger, so a client can connect with the lid closed.
 */
#pragma once

// standard includes
#include <memory>

// local includes
#include "src/platform/common.h"
#include "src/platform/macos/power.h"

namespace platf::standby {
  /**
   * @brief Start watching the charger. While a Mac with a lid is on the charger, it stays awake, even with the lid closed.
   * @return Object that stops watching and lets the Mac sleep again when destroyed, or nullptr on a Mac without a lid.
   */
  std::unique_ptr<deinit_t> start();

  namespace detail {
    /**
     * @brief Whether the Mac must stay awake while waiting for clients.
     * @param lid State of the lid.
     * @param on_charger Whether the Mac runs on the charger.
     * @return true only for a Mac with a lid that is on the charger.
     */
    bool stay_awake(power::lid_e lid, bool on_charger);
  }  // namespace detail
}  // namespace platf::standby
