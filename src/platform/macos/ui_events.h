/**
 * @file src/platform/macos/ui_events.h
 * @brief Pumps AppKit events on the main thread for macOS.
 *
 * macOS only refreshes the list of displays a process sees while its main thread handles AppKit events.
 * If nothing handles them, the list stays frozen and a new virtual display does not show up, even though it exists.
 * The startup check runs before the main loop exists, so it pumps events too.
 */
#pragma once

namespace platf::ui {

  /**
   * @brief Handle the pending AppKit event, if any. Never waits. Does nothing outside the main thread.
   */
  void process_events();

}  // namespace platf::ui
