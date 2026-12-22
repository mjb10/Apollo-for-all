/**
 * @file tests/unit/platform/macos/test_encode_wait.mm
 * @brief Unit test for src/platform/macos/encode_wait.cpp.
 *        It encodes empty images: no screen capture and no permission needed.
 */

// Only compile these tests on macOS
#ifdef __APPLE__

  // standard includes
  #include <atomic>

  // platform includes
  #include <VideoToolbox/VideoToolbox.h>

  // test includes
  #include "../../../tests_common.h"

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
