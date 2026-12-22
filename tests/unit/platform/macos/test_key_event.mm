/**
 * @file tests/unit/platform/macos/test_key_event.mm
 * @brief Unit tests for src/platform/macos/key_event.h.
 *        The events are created but never sent: nothing is posted to the system.
 */

// Only compile these tests on macOS
#ifdef __APPLE__

  // test includes
  #include "../../../tests_common.h"

  // local includes
  #include <src/platform/macos/key_event.h>

namespace platf {
  int keysym(int keycode);  // defined in input.cpp, which has no header
}

namespace {
  // Everything this test needs from an event, read before the event is released.
  struct sent_t {
    CGEventType type;
    int64_t key;
    CGEventFlags flags;
  };

  // Creates the event the way the keyboard input does, reads it and releases it. Never posted.
  sent_t press(int key, bool release, CGEventFlags &held) {
    const auto event = platf::create_key_event(nullptr, key, release, held);
    EXPECT_NE(event, nullptr);

    const auto result = sent_t {
      CGEventGetType(event),
      CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode),
      CGEventGetFlags(event) & (kCGEventFlagMaskShift | kCGEventFlagMaskCommand | kCGEventFlagMaskAlternate | kCGEventFlagMaskControl),
    };
    CFRelease(event);
    return result;
  }
}  // namespace

/**
 * @brief Releasing Shift after Enter is not another Enter.
 */
TEST(KeyEventTest, ReleasingShiftAfterEnterIsNotAnotherEnter) {
  CGEventFlags held = 0;
  press(kVK_Shift, false, held);
  press(kVK_Return, false, held);
  press(kVK_Return, true, held);

  const auto last = press(kVK_Shift, true, held);
  EXPECT_EQ(last.type, kCGEventFlagsChanged);
  EXPECT_EQ(last.key, kVK_Shift);
  EXPECT_EQ(last.flags, 0);
}

/**
 * @brief A key carries the modifiers that are held when it is pressed and released.
 */
TEST(KeyEventTest, KeyCarriesTheHeldModifiers) {
  CGEventFlags held = 0;
  press(kVK_Shift, false, held);

  const auto down = press(kVK_Return, false, held);
  EXPECT_EQ(down.type, kCGEventKeyDown);
  EXPECT_EQ(down.key, kVK_Return);
  EXPECT_EQ(down.flags, kCGEventFlagMaskShift);

  const auto up = press(kVK_Return, true, held);
  EXPECT_EQ(up.type, kCGEventKeyUp);
  EXPECT_EQ(up.key, kVK_Return);
  EXPECT_EQ(up.flags, kCGEventFlagMaskShift);
}

/**
 * @brief The Windows key is the Command key, on both sides.
 */
TEST(KeyEventTest, WindowsKeyIsCommand) {
  EXPECT_EQ(platf::keysym(0x5B), kVK_Command);
  EXPECT_EQ(platf::keysym(0x5C), kVK_RightCommand);

  for (const int key : {kVK_Command, kVK_RightCommand}) {
    CGEventFlags held = 0;
    const auto sent = press(key, false, held);
    EXPECT_EQ(sent.type, kCGEventFlagsChanged);
    EXPECT_EQ(sent.key, key);
    EXPECT_EQ(sent.flags, kCGEventFlagMaskCommand);
  }
}

/**
 * @brief Each of the 8 modifier keys sends its own key code when pressed and released.
 */
TEST(KeyEventTest, EveryModifierSendsItsOwnKeyCode) {
  for (const int key : {kVK_Shift, kVK_RightShift, kVK_Command, kVK_RightCommand,
                        kVK_Option, kVK_RightOption, kVK_Control, kVK_RightControl}) {
    CGEventFlags held = 0;
    EXPECT_EQ(press(key, false, held).key, key);
    press(kVK_ANSI_A, false, held);
    press(kVK_ANSI_A, true, held);
    EXPECT_EQ(press(key, true, held).key, key);
  }
}

#endif
