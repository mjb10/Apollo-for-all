/**
 * @file src/platform/macos/key_event.h
 * @brief Keyboard events for macOS.
 */
#pragma once

// platform includes
#include <ApplicationServices/ApplicationServices.h>
#include <Carbon/Carbon.h>

namespace platf {
  /**
   * @brief Flag of a modifier key.
   * @return The flag, or 0 if the key is not a modifier.
   */
  inline CGEventFlags modifier_mask(int key) {
    switch (key) {
      case kVK_Shift:
      case kVK_RightShift:
        return kCGEventFlagMaskShift;
      case kVK_Command:
      case kVK_RightCommand:
        return kCGEventFlagMaskCommand;
      case kVK_Option:
      case kVK_RightOption:
        return kCGEventFlagMaskAlternate;
      case kVK_Control:
      case kVK_RightControl:
        return kCGEventFlagMaskControl;
      default:
        return 0;
    }
  }

  /**
   * @brief Create the event for a key that was pressed or released, without sending it.
   *        It is always a new event: a reused one kept the code of the previous key, so releasing Shift after Enter looked like another Enter.
   * @param source Source of the event.
   * @param key macOS virtual key code.
   * @param release `true` if the key was released.
   * @param held Modifiers that are held. Updated if the key is a modifier.
   * @return The event, which the caller must release, or `nullptr` if it could not be created.
   */
  inline CGEventRef create_key_event(CGEventSourceRef source, int key, bool release, CGEventFlags &held) {
    const auto mask = modifier_mask(key);
    if (mask) {
      held = release ? held & ~mask : held | mask;
    }

    const auto event = CGEventCreateKeyboardEvent(source, static_cast<CGKeyCode>(key), !release);
    if (!event) {
      return nullptr;
    }

    if (mask) {
      CGEventSetType(event, kCGEventFlagsChanged);
    }
    CGEventSetFlags(event, held);
    return event;
  }
}  // namespace platf
