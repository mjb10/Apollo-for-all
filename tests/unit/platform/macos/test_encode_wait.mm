/**
 * @file tests/unit/platform/macos/test_encode_wait.mm
 * @brief Unit tests for src/platform/macos/encode_wait.{h,cpp}.
 *        It encodes empty images: no screen capture and no permission needed.
 */

// Only compile these tests on macOS
#ifdef __APPLE__

  // standard includes
  #include <algorithm>
  #include <atomic>
  #include <chrono>

  // platform includes
  #include <VideoToolbox/VideoToolbox.h>

  // local includes
  #include <src/platform/macos/encode_wait.h>

  // test includes
  #include "../../../tests_common.h"

  using namespace std::literals;

  namespace {
    // Adds one second of frames that keep the encoder busy for `busy` each. They are not encoded: the time is made up.
    void add_second(platf::encode_pacer_t &pacer, platf::encode_pacer_t::clock::time_point &now, int fps, std::chrono::nanoseconds busy) {
      for (int frame = 0; frame < fps; ++frame) {
        pacer.add(now, now + busy, fps);
        now += std::max<std::chrono::nanoseconds>(busy, 1'000'000'000ns / fps);
      }
    }
  }  // namespace

  TEST(EncodeWaitTest, NoFrameWaitsWhileTheEncoderKeepsUp) {
    platf::encode_pacer_t pacer;
    platf::encode_pacer_t::clock::time_point now {1h};
    for (int second = 0; second < 10; ++second) {
      add_second(pacer, now, 144, 5600us);
    }
    EXPECT_FALSE(pacer.one_waits);
  }

  TEST(EncodeWaitTest, OneFrameWaitsWhenTheEncoderIsAtItsLimit) {
    platf::encode_pacer_t pacer;
    platf::encode_pacer_t::clock::time_point now {1h};
    add_second(pacer, now, 144, 8900us);
    EXPECT_TRUE(pacer.one_waits);

    // It stays so: the packets of FFmpeg cannot catch up
    add_second(pacer, now, 144, 2ms);
    EXPECT_TRUE(pacer.one_waits);
  }

  // Without the wait, the callback runs some milliseconds after the call returns.
  TEST(EncodeWaitTest, FrameIsDoneWhenTheCallReturns) {
    std::atomic<int> done = 0;
    const auto on_frame = [](void *counter, void *, OSStatus status, VTEncodeInfoFlags, CMSampleBufferRef buffer) {
      if (status == noErr && buffer) {
        ++*static_cast<std::atomic<int> *>(counter);
      }
    };

    VTCompressionSessionRef session = nullptr;
    ASSERT_EQ(VTCompressionSessionCreate(nullptr, 1280, 720, kCMVideoCodecType_HEVC, nullptr, nullptr, nullptr, on_frame, &done, &session), noErr);
    VTSessionSetProperty(session, kVTCompressionPropertyKey_RealTime, kCFBooleanTrue);
    VTSessionSetProperty(session, kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse);

    CVPixelBufferRef image = nullptr;
    EXPECT_EQ(CVPixelBufferCreate(nullptr, 1280, 720, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nullptr, &image), kCVReturnSuccess);

    for (int frame = 1; image && frame <= 5; ++frame) {
      EXPECT_EQ(VTCompressionSessionEncodeFrame(session, image, CMTimeMake(frame, 60), kCMTimeInvalid, nullptr, nullptr, nullptr), noErr);
      EXPECT_EQ(done, frame);
    }

    VTCompressionSessionInvalidate(session);
    CFRelease(session);
    CVPixelBufferRelease(image);
  }

#endif
