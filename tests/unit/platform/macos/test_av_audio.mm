/**
 * @file tests/unit/platform/macos/test_av_audio.mm
 * @brief Unit tests for src/platform/macos/av_audio.*.
 */

// Only compile these tests on macOS
#ifdef __APPLE__

  // test includes
  #include "../../../tests_common.h"

  // standard includes
  #include <algorithm>
  #include <chrono>
  #include <cstdint>
  #include <cmath>
  #include <cstring>
  #include <string>
  #include <vector>

  // platform includes
  #import <AVFoundation/AVFoundation.h>
  #import <CoreAudio/CATapDescription.h>
  #import <CoreAudio/CoreAudio.h>
  #import <Foundation/Foundation.h>
  #import <objc/runtime.h>

  // local includes
  #include <src/audio.h>
  #import <src/platform/macos/av_audio.h>
  #include <src/thread_safe.h>

namespace {
  bool permission_probe_unmuted = false;  ///< Whether the test tap leaves host audio audible.
  int permission_probe_result = 0;  ///< Simulated Core Audio tap setup result.

  /**
   * @brief Replace native tap setup while testing the startup permission probe.
   *
   * @param audio Temporary capture object created by the permission request.
   * @param selector Objective-C selector for the intercepted setup call.
   * @param sample_rate Requested capture sample rate.
   * @param frame_size Requested audio frame size.
   * @param channels Requested channel count.
   * @return Simulated tap setup result.
   */
  int test_permission_tap_setup(AVAudio *audio, [[maybe_unused]] SEL selector, UInt32 sample_rate, UInt32 frame_size, UInt8 channels) {
    permission_probe_unmuted = audio.hostAudioEnabled == YES;
    EXPECT_EQ(sample_rate, 48000U);
    EXPECT_EQ(frame_size, 512U);
    EXPECT_EQ(channels, 2U);
    return permission_probe_result;
  }
}  // namespace

/**
 * @brief Test parameters for processSystemAudioIOProc tests.
 * Contains various audio configuration parameters to test different scenarios.
 */
struct ProcessSystemAudioIOProcTestParams {
  UInt32 frameCount;  ///< Number of audio frames to process
  UInt32 channels;  ///< Number of audio channels (1=mono, 2=stereo)
  UInt32 sampleRate;  ///< Sample rate in Hz
  bool useNilInput;  ///< Whether to test with nil input data
  const char *testName;  ///< Descriptive name for the test case
};

/**
 * @brief Test suite for AVAudio class functionality.
 * Parameterized test class for testing Core Audio system tap functionality.
 */
class AVAudioTest: public ::testing::Test, public ::testing::WithParamInterface<ProcessSystemAudioIOProcTestParams> {};

/**
 * @brief Test that findMicrophone handles nil input gracefully.
 * Verifies the method returns nil when passed a nil microphone name.
 */
TEST_F(AVAudioTest, FindMicrophoneWithNilReturnsNil) {
  @try {
  #pragma clang diagnostic push
  #pragma clang diagnostic ignored "-Wnonnull"
    AVCaptureDevice *device = [AVAudio findMicrophone:nil];
  #pragma clang diagnostic pop
    EXPECT_EQ(device, nil);
  }
  @catch (NSException *exception) {
    FAIL() << "Caught NSException: " << ([exception.reason UTF8String] ?: "unknown reason");
  }
}

/**
 * @brief Test that findMicrophone handles empty string input gracefully.
 * Verifies the method returns nil when passed an empty microphone name.
 */
TEST_F(AVAudioTest, FindMicrophoneWithEmptyStringReturnsNil) {
  @try {
    AVCaptureDevice *device = [AVAudio findMicrophone:@""];
    EXPECT_EQ(device, nil);  // Should return nil for empty string
  }
  @catch (NSException *exception) {
    FAIL() << "Caught NSException: " << ([exception.reason UTF8String] ?: "unknown reason");
  }
}

/**
 * @brief Test that existing microphone permission is accepted without another request.
 */
TEST_F(AVAudioTest, AuthorizedMicrophonePermissionDoesNotRequestAccess) {
  bool request_called = false;

  EXPECT_TRUE(platf::request_microphone_permission(AVAuthorizationStatusAuthorized, [&](platf::microphone_permission_callback_t callback) {
    request_called = true;
    callback(false);
  }));
  EXPECT_FALSE(request_called);
}

/**
 * @brief Test that denied, restricted, and unknown microphone states are rejected without another request.
 */
TEST_F(AVAudioTest, UnavailableMicrophonePermissionDoesNotRequestAccess) {
  bool request_called = false;
  const auto request_access = [&](platf::microphone_permission_callback_t callback) {
    request_called = true;
    callback(true);
  };

  EXPECT_FALSE(platf::request_microphone_permission(AVAuthorizationStatusDenied, request_access));
  EXPECT_FALSE(platf::request_microphone_permission(AVAuthorizationStatusRestricted, request_access));
  EXPECT_FALSE(platf::request_microphone_permission(static_cast<AVAuthorizationStatus>(-1), request_access));
  EXPECT_FALSE(request_called);
}

/**
 * @brief Test that an undetermined microphone permission returns the user's decision.
 */
TEST_F(AVAudioTest, UndeterminedMicrophonePermissionRequestsAccess) {
  bool request_called = false;

  EXPECT_TRUE(platf::request_microphone_permission(AVAuthorizationStatusNotDetermined, [&](platf::microphone_permission_callback_t callback) {
    request_called = true;
    callback(true);
  }));
  EXPECT_TRUE(request_called);

  request_called = false;
  EXPECT_FALSE(platf::request_microphone_permission(AVAuthorizationStatusNotDetermined, [&](platf::microphone_permission_callback_t callback) {
    request_called = true;
    callback(false);
  }));
  EXPECT_TRUE(request_called);
}

/**
 * @brief Verify the startup probe never mutes host audio and reports tap failure.
 */
TEST(MacosAudioPermissionTest, SystemAudioPermissionProbeUsesUnmutedTemporaryTap) {
  Method method = class_getInstanceMethod([AVAudio class], @selector(setupSystemTap:frameSize:channels:));
  ASSERT_NE(method, nullptr);
  IMP original = method_setImplementation(method, reinterpret_cast<IMP>(test_permission_tap_setup));

  permission_probe_result = 0;
  permission_probe_unmuted = false;
  EXPECT_TRUE(platf::request_system_audio_permission());
  EXPECT_TRUE(permission_probe_unmuted);

  permission_probe_result = -1;
  permission_probe_unmuted = false;
  EXPECT_FALSE(platf::request_system_audio_permission());
  EXPECT_TRUE(permission_probe_unmuted);

  method_setImplementation(method, original);
}

/**
 * @brief Test that setupMicrophone handles nil device input properly.
 * Verifies the method returns an error code when passed a nil device.
 */
TEST_F(AVAudioTest, SetupMicrophoneWithNilDeviceReturnsError) {
  @try {
    AVAudio *avAudio = [[AVAudio alloc] init];
  #pragma clang diagnostic push
  #pragma clang diagnostic ignored "-Wnonnull"
    int result = [avAudio setupMicrophone:nil sampleRate:48000 frameSize:512 channels:2];
  #pragma clang diagnostic pop
    [avAudio release];
    EXPECT_EQ(result, -1);  // Should fail with nil device
  }
  @catch (NSException *exception) {
    FAIL() << "Caught NSException: " << ([exception.reason UTF8String] ?: "unknown reason");
  }
}

/**
 * @brief Test basic AVAudio object lifecycle.
 * Verifies that AVAudio objects can be created and destroyed without issues.
 */
TEST_F(AVAudioTest, ObjectLifecycle) {
  @try {
    AVAudio *avAudio = [[AVAudio alloc] init];
    EXPECT_NE(avAudio, nil);  // Should create successfully
    [avAudio release];  // Should not crash
  }
  @catch (NSException *exception) {
    FAIL() << "Caught NSException: " << ([exception.reason UTF8String] ?: "unknown reason");
  }
}

/**
 * @brief Test that multiple AVAudio objects can coexist.
 * Verifies that multiple instances can be created simultaneously.
 */
TEST_F(AVAudioTest, MultipleObjectsCoexist) {
  @try {
    AVAudio *avAudio1 = [[AVAudio alloc] init];
    AVAudio *avAudio2 = [[AVAudio alloc] init];

    EXPECT_NE(avAudio1, nil);
    EXPECT_NE(avAudio2, nil);
    EXPECT_NE(avAudio1, avAudio2);  // Should be different objects

    [avAudio1 release];
    [avAudio2 release];
  }
  @catch (NSException *exception) {
    FAIL() << "Caught NSException: " << ([exception.reason UTF8String] ?: "unknown reason");
  }
}

/**
 * @brief Test audio buffer initialization with various channel configurations.
 * Verifies that the audio buffer can be initialized with different channel counts.
 */
TEST_F(AVAudioTest, InitializeAudioBuffer) {
  @try {
    AVAudio *avAudio = [[AVAudio alloc] init];
    uint32_t avail = 0;

    // Test with various channel counts
    // The ring holds platf::audio_ring_frames (200 ms at 48 kHz) for any channel count
    [avAudio initializeAudioBuffer:1];  // Mono
    EXPECT_NE(avAudio->audioSemaphore, nullptr);
    TPCircularBufferHead(&avAudio->audioSampleBuffer, &avail);
    EXPECT_GE(avail, platf::audio_ring_frames * 1 * sizeof(float));
    [avAudio cleanupAudioBuffer];

    [avAudio initializeAudioBuffer:2];  // Stereo
    EXPECT_NE(avAudio->audioSemaphore, nullptr);
    TPCircularBufferHead(&avAudio->audioSampleBuffer, &avail);
    EXPECT_GE(avail, platf::audio_ring_frames * 2 * sizeof(float));
    [avAudio cleanupAudioBuffer];

    [avAudio initializeAudioBuffer:8];  // 7.1 Surround
    EXPECT_NE(avAudio->audioSemaphore, nullptr);
    TPCircularBufferHead(&avAudio->audioSampleBuffer, &avail);
    EXPECT_GE(avail, platf::audio_ring_frames * 8 * sizeof(float));
    [avAudio cleanupAudioBuffer];

    [avAudio release];
  }
  @catch (NSException *exception) {
    FAIL() << "Caught NSException: " << ([exception.reason UTF8String] ?: "unknown reason");
  }
}

/**
 * @brief Test audio buffer cleanup functionality.
 * Verifies that cleanup works correctly even with uninitialized buffers.
 */
TEST_F(AVAudioTest, CleanupUninitializedBuffer) {
  @try {
    AVAudio *avAudio = [[AVAudio alloc] init];

    // Should not crash even if buffer was never initialized
    [avAudio cleanupAudioBuffer];

    // Initialize then cleanup
    [avAudio initializeAudioBuffer:2];
    EXPECT_NE(avAudio->audioSemaphore, nullptr);
    [avAudio cleanupAudioBuffer];
    EXPECT_EQ(avAudio->audioSemaphore, nullptr);

    [avAudio release];
  }
  @catch (NSException *exception) {
    FAIL() << "Caught NSException: " << ([exception.reason UTF8String] ?: "unknown reason");
  }
}

/**
 * @brief Test audio converter complex input callback with valid data.
 * Verifies that the audio converter callback properly processes valid audio data.
 */
TEST_F(AVAudioTest, AudioConverterComplexInputProc) {
  @try {
    AVAudio *avAudio = [[AVAudio alloc] init];

    // Create test input data
    UInt32 frameCount = 256;
    UInt32 channels = 2;
    float *testData = (float *) calloc(frameCount * channels, sizeof(float));

    // Fill with deterministic ramp data (channel-encoded constants)
    for (UInt32 frame = 0; frame < frameCount; frame++) {
      for (UInt32 channel = 0; channel < channels; channel++) {
        testData[frame * channels + channel] = channel + frame * 0.001f;
      }
    }

    AudioConverterInputData inputInfo = {};
    inputInfo.inputData = testData;
    inputInfo.inputFrames = frameCount;
    inputInfo.framesProvided = 0;
    inputInfo.deviceChannels = channels;

    // Test the method
    UInt32 requestedPackets = 128;
    AudioBufferList bufferList = {};
    // Use a dummy AudioConverterRef (can be null for our test since our implementation doesn't use it)
    AudioConverterRef dummyConverter = nullptr;
    OSStatus result = platf::audioConverterComplexInputProc(dummyConverter, &requestedPackets, &bufferList, nullptr, &inputInfo);

    EXPECT_EQ(result, noErr);
    EXPECT_EQ(requestedPackets, 128);  // Should provide requested frames
    EXPECT_EQ(inputInfo.framesProvided, 128);  // Should update frames provided

    free(testData);
    [avAudio release];
  }
  @catch (NSException *exception) {
    FAIL() << "Caught NSException: " << ([exception.reason UTF8String] ?: "unknown reason");
  }
}

/**
 * @brief Test audio converter callback when no more data is available.
 * Verifies that the callback handles end-of-data scenarios correctly.
 */
TEST_F(AVAudioTest, AudioConverterInputProcNoMoreData) {
  @try {
    AVAudio *avAudio = [[AVAudio alloc] init];

    UInt32 frameCount = 256;
    UInt32 channels = 2;
    float *testData = (float *) calloc(frameCount * channels, sizeof(float));

    AudioConverterInputData inputInfo = {};
    inputInfo.inputData = testData;
    inputInfo.inputFrames = frameCount;
    inputInfo.framesProvided = frameCount;  // Already provided all frames
    inputInfo.deviceChannels = channels;

    UInt32 requestedPackets = 128;
    AudioBufferList bufferList = {};
    // Use a dummy AudioConverterRef (can be null for our test since our implementation doesn't use it)
    AudioConverterRef dummyConverter = nullptr;
    OSStatus result = platf::audioConverterComplexInputProc(dummyConverter, &requestedPackets, &bufferList, nullptr, &inputInfo);

    EXPECT_EQ(result, noErr);
    EXPECT_EQ(requestedPackets, 0);  // Should return 0 packets when no more data

    free(testData);
    [avAudio release];
  }
  @catch (NSException *exception) {
    FAIL() << "Caught NSException: " << ([exception.reason UTF8String] ?: "unknown reason");
  }
}

/**
 * @brief Test that audio buffer cleanup can be called multiple times safely.
 * Verifies that repeated cleanup calls don't cause crashes or issues.
 */
TEST_F(AVAudioTest, CleanupAudioBufferMultipleTimes) {
  @try {
    AVAudio *avAudio = [[AVAudio alloc] init];

    [avAudio initializeAudioBuffer:2];
    EXPECT_NE(avAudio->audioSemaphore, nullptr);

    // Multiple cleanup calls should not crash
    [avAudio cleanupAudioBuffer];
    EXPECT_EQ(avAudio->audioSemaphore, nullptr);

    [avAudio cleanupAudioBuffer];  // Second call should be safe
    [avAudio cleanupAudioBuffer];  // Third call should be safe

    [avAudio release];
  }
  @catch (NSException *exception) {
    FAIL() << "Caught NSException: " << ([exception.reason UTF8String] ?: "unknown reason");
  }
}

/**
 * @brief Test buffer management with edge case channel configurations.
 * Verifies that buffer management works with minimum and maximum channel counts.
 */
TEST_F(AVAudioTest, BufferManagementEdgeCases) {
  @try {
    AVAudio *avAudio = [[AVAudio alloc] init];

    // Test with minimum reasonable channel count (1 channel)
    [avAudio initializeAudioBuffer:1];
    EXPECT_NE(avAudio->audioSemaphore, nullptr);
    [avAudio cleanupAudioBuffer];

    // Test with very high channel count
    [avAudio initializeAudioBuffer:32];
    EXPECT_NE(avAudio->audioSemaphore, nullptr);
    [avAudio cleanupAudioBuffer];

    [avAudio release];
  }
  @catch (NSException *exception) {
    FAIL() << "Caught NSException: " << ([exception.reason UTF8String] ?: "unknown reason");
  }
}

// Type alias for parameterized audio processing tests
using ProcessSystemAudioIOProcTest = AVAudioTest;

// Test parameters - representative configurations to cover a range of scenarios
// Channels: 1 (mono), 2 (stereo), 6 (5.1), 8 (7.1)
// Sample rates: 48000 (common), 44100 (legacy), 192000 (edge)
// Frame counts: 64 (small), 256 (typical), 1024 (large)
INSTANTIATE_TEST_SUITE_P(
  AVAudioTest,
  ProcessSystemAudioIOProcTest,
  ::testing::Values(
    // Representative channel configurations at common sample rate
    ProcessSystemAudioIOProcTestParams {256, 1, 48000, false, "Mono48kHz"},
    ProcessSystemAudioIOProcTestParams {256, 2, 48000, false, "Stereo48kHz"},
    ProcessSystemAudioIOProcTestParams {256, 6, 48000, false, "Surround51_48kHz"},
    ProcessSystemAudioIOProcTestParams {256, 8, 48000, false, "Surround71_48kHz"},

    // Frame count variations (small, typical, large)
    ProcessSystemAudioIOProcTestParams {64, 2, 48000, false, "SmallFrameCount"},
    ProcessSystemAudioIOProcTestParams {1024, 2, 48000, false, "LargeFrameCount"},

    // Sample rate edge cases
    ProcessSystemAudioIOProcTestParams {256, 2, 44100, false, "LegacySampleRate44kHz"},
    ProcessSystemAudioIOProcTestParams {256, 2, 192000, false, "HighSampleRate192kHz"},

    // Edge case: nil input handling
    ProcessSystemAudioIOProcTestParams {256, 2, 48000, true, "NilInputHandling"},

    // Combined edge case: max channels + large frames
    ProcessSystemAudioIOProcTestParams {1024, 8, 48000, false, "MaxChannelsLargeFrames"}
  ),
  [](const ::testing::TestParamInfo<ProcessSystemAudioIOProcTestParams> &info) {
    return std::string(info.param.testName);
  }
);

TEST_P(ProcessSystemAudioIOProcTest, ProcessAudioInput) {
  ProcessSystemAudioIOProcTestParams params = GetParam();

  @try {
    AVAudio *avAudio = [[AVAudio alloc] init];

    // Use the new buffer initialization method instead of manual setup
    [avAudio initializeAudioBuffer:params.channels];

    // Create timestamps
    AudioTimeStamp timeStamp = {};
    timeStamp.mFlags = kAudioTimeStampSampleTimeValid;
    timeStamp.mSampleTime = 0;

    AudioBufferList *inputBufferList = nullptr;
    float *testInputData = nullptr;
    UInt32 inputDataSize = 0;

    // Only create input data if not testing nil input
    if (!params.useNilInput) {
      inputDataSize = params.frameCount * params.channels * sizeof(float);
      testInputData = (float *) calloc(params.frameCount * params.channels, sizeof(float));

      // Fill with deterministic ramp data (channel-encoded constants)
      // This is faster than sine waves and provides channel separation + frame ordering
      for (UInt32 frame = 0; frame < params.frameCount; frame++) {
        for (UInt32 channel = 0; channel < params.channels; channel++) {
          testInputData[frame * params.channels + channel] = channel + frame * 0.001f;
        }
      }

      // Create AudioBufferList
      inputBufferList = (AudioBufferList *) malloc(sizeof(AudioBufferList));
      inputBufferList->mNumberBuffers = 1;
      inputBufferList->mBuffers[0].mNumberChannels = params.channels;
      inputBufferList->mBuffers[0].mDataByteSize = inputDataSize;
      inputBufferList->mBuffers[0].mData = testInputData;
    }

    // Get initial buffer state
    uint32_t initialAvailableBytes = 0;
    TPCircularBufferTail(&avAudio->audioSampleBuffer, &initialAvailableBytes);

    // Create IOProc data structure for the C++ function
    AVAudioIOProcData procData = {};
    procData.avAudio = avAudio;
    procData.clientRequestedChannels = params.channels;
    procData.clientRequestedFrameSize = params.frameCount;
    procData.aggregateDeviceChannels = params.channels;  // For simplicity in tests
    procData.audioConverter = nullptr;  // No conversion needed for most tests

    // Create a dummy output buffer (not used in our implementation but required by signature)
    AudioBufferList dummyOutputBufferList = {};

    // Test the systemAudioIOProcWrapper function
    OSStatus result = platf::systemAudioIOProc(0,  // device ID (not used in our logic)
                                               &timeStamp,
                                               inputBufferList,
                                               &timeStamp,
                                               &dummyOutputBufferList,
                                               &timeStamp,
                                               &procData);

    // Verify the method returns success
    EXPECT_EQ(result, noErr);

    if (!params.useNilInput) {
      // Verify data was written to the circular buffer
      uint32_t finalAvailableBytes = 0;
      void *bufferData = TPCircularBufferTail(&avAudio->audioSampleBuffer, &finalAvailableBytes);
      EXPECT_GT(finalAvailableBytes, initialAvailableBytes);  // Should have more data than before
      EXPECT_GT(finalAvailableBytes, 0);  // Should have data in buffer

      // Verify we wrote the expected amount of data (input size for direct passthrough)
      EXPECT_EQ(finalAvailableBytes, inputDataSize);

      // Verify the actual audio data matches what we put in (first few samples)
      // Limit validation to min(8, channels * 2) samples to keep test efficient
      UInt32 samplesToTest = std::min(8U, params.channels * 2);
      if (bufferData && finalAvailableBytes >= sizeof(float) * samplesToTest) {
        float *outputSamples = (float *) bufferData;
        for (UInt32 i = 0; i < samplesToTest; i++) {
          EXPECT_FLOAT_EQ(outputSamples[i], testInputData[i]) << "Sample " << i << " mismatch";
        }
      }
    }

    // Cleanup
    if (testInputData) {
      free(testInputData);
    }
    if (inputBufferList) {
      free(inputBufferList);
    }
    [avAudio cleanupAudioBuffer];
    [avAudio release];
  }
  @catch (NSException *exception) {
    FAIL() << "Caught NSException: " << ([exception.reason UTF8String] ?: "unknown reason");
  }
}

/**
 * @brief Test that a full ring's backlog fits the queues between capture, encoder, and sender.
 *
 * When the capture thread resumes after a stall, it drains the ring into the encoder's queue faster than the encoder
 * can keep up, and a full queue drops everything it holds. Hold the encoder and check that nothing is lost.
 */
TEST_F(AVAudioTest, RingBacklogFitsEncoderQueue) {
  @try {
    const UInt32 frames_per_packet = 240;  // 5 ms at 48 kHz, the packet duration Moonlight requests
    for (const UInt32 channels : {2U, 6U, 8U}) {
      AVAudio *avAudio = [[AVAudio alloc] init];
      [avAudio initializeAudioBuffer:channels];

      // Fill the ring with as many whole packets as it holds, as a stalled capture thread would find it
      std::vector<float> packet(frames_per_packet * channels, 0.5f);
      const auto packet_bytes = static_cast<uint32_t>(packet.size() * sizeof(float));
      std::uint32_t queued = 0;
      while (TPCircularBufferProduceBytes(&avAudio->audioSampleBuffer, packet.data(), packet_bytes)) {
        ++queued;
      }

      // Drain it into a queue sized as audio::capture sizes it, with the encoder not running
      safe::queue_t<std::vector<float>> samples(audio::max_queued_packets);
      for (std::uint32_t i = 0; i < queued; ++i) {
        uint32_t available = 0;
        void *tail = TPCircularBufferTail(&avAudio->audioSampleBuffer, &available);
        ASSERT_GE(available, packet_bytes);
        std::memcpy(packet.data(), tail, packet_bytes);
        TPCircularBufferConsume(&avAudio->audioSampleBuffer, packet_bytes);
        samples.raise(packet);
      }

      EXPECT_EQ(samples.unsafe().size(), queued) << channels << " channels";

      [avAudio cleanupAudioBuffer];
      [avAudio release];
    }
  }
  @catch (NSException *exception) {
    FAIL() << "Caught NSException: " << ([exception.reason UTF8String] ?: "unknown reason");
  }
}

/**
 * @brief Test that the system tap IOProc counts audio it can't write into a full ring.
 */
TEST_F(AVAudioTest, SystemAudioIOProcCountsDroppedBytes) {
  @try {
    AVAudio *avAudio = [[AVAudio alloc] init];
    const UInt32 channels = 2;
    const UInt32 frames = 960;
    [avAudio initializeAudioBuffer:channels];

    // Fill the ring so the next write can't fit
    uint32_t space = 0;
    TPCircularBufferHead(&avAudio->audioSampleBuffer, &space);
    std::vector<uint8_t> filler(space, 0);
    ASSERT_TRUE(TPCircularBufferProduceBytes(&avAudio->audioSampleBuffer, filler.data(), space));
    EXPECT_EQ([avAudio takeDroppedBytes], 0U);

    std::vector<float> samples(frames * channels, 0.5f);
    AudioBufferList input = {};
    input.mNumberBuffers = 1;
    input.mBuffers[0].mNumberChannels = channels;
    input.mBuffers[0].mDataByteSize = (UInt32) (samples.size() * sizeof(float));
    input.mBuffers[0].mData = samples.data();

    AVAudioIOProcData procData = {};
    procData.avAudio = avAudio;
    procData.clientRequestedChannels = channels;
    procData.clientRequestedFrameSize = frames;
    procData.aggregateDeviceChannels = channels;

    AudioTimeStamp timeStamp = {};
    AudioBufferList output = {};
    EXPECT_EQ(platf::systemAudioIOProc(0, &timeStamp, &input, &timeStamp, &output, &timeStamp, &procData), noErr);

    // The whole buffer was lost, counted once, and the count resets when read
    EXPECT_EQ([avAudio takeDroppedBytes], input.mBuffers[0].mDataByteSize);
    EXPECT_EQ([avAudio takeDroppedBytes], 0U);

    // Once there's room again, writes go through and nothing more is counted
    TPCircularBufferClear(&avAudio->audioSampleBuffer);
    EXPECT_EQ(platf::systemAudioIOProc(0, &timeStamp, &input, &timeStamp, &output, &timeStamp, &procData), noErr);
    EXPECT_EQ([avAudio takeDroppedBytes], 0U);

    [avAudio cleanupAudioBuffer];
    [avAudio release];
  }
  @catch (NSException *exception) {
    FAIL() << "Caught NSException: " << ([exception.reason UTF8String] ?: "unknown reason");
  }
}

/**
 * @brief Test that the system tap IOProc sends silence when the AudioConverter fails.
 *
 * No conversion buffer is given, so the converter has nowhere to write its output and fails. The raw device audio
 * must not be written in its place, since it is in the device's format and not the client's: silence of the client's
 * size is expected instead.
 */
TEST_F(AVAudioTest, ConverterFailureGivesSilence) {
  @try {
    AVAudio *avAudio = [[AVAudio alloc] init];
    const UInt32 clientChannels = 8;
    const UInt32 deviceChannels = 2;
    const UInt32 frames = 240;
    [avAudio initializeAudioBuffer:clientChannels];

    AudioStreamBasicDescription sourceFormat {};
    sourceFormat.mSampleRate = 44100.0;
    sourceFormat.mFormatID = kAudioFormatLinearPCM;
    sourceFormat.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    sourceFormat.mBytesPerPacket = sizeof(float) * deviceChannels;
    sourceFormat.mFramesPerPacket = 1;
    sourceFormat.mBytesPerFrame = sizeof(float) * deviceChannels;
    sourceFormat.mChannelsPerFrame = deviceChannels;
    sourceFormat.mBitsPerChannel = 32;

    AudioStreamBasicDescription targetFormat {};
    targetFormat.mSampleRate = 48000.0;
    targetFormat.mFormatID = kAudioFormatLinearPCM;
    targetFormat.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    targetFormat.mBytesPerPacket = sizeof(float) * clientChannels;
    targetFormat.mFramesPerPacket = 1;
    targetFormat.mBytesPerFrame = sizeof(float) * clientChannels;
    targetFormat.mChannelsPerFrame = clientChannels;
    targetFormat.mBitsPerChannel = 32;

    AudioConverterRef converter = nullptr;
    ASSERT_EQ(AudioConverterNew(&sourceFormat, &targetFormat, &converter), noErr);

    // No conversion buffer: the converter has no room for its output, so it cannot deliver anything
    AVAudioIOProcData procData = {};
    procData.avAudio = avAudio;
    procData.clientRequestedChannels = clientChannels;
    procData.clientRequestedFrameSize = frames;
    procData.aggregateDeviceChannels = deviceChannels;
    procData.audioConverter = converter;
    procData.conversionBuffer = nullptr;
    procData.conversionBufferSize = 0;

    std::vector<float> samples(frames * deviceChannels, 0.5f);
    AudioBufferList input = {};
    input.mNumberBuffers = 1;
    input.mBuffers[0].mNumberChannels = deviceChannels;
    input.mBuffers[0].mDataByteSize = static_cast<UInt32>(samples.size() * sizeof(float));
    input.mBuffers[0].mData = samples.data();

    AudioTimeStamp timeStamp = {};
    AudioBufferList output = {};
    EXPECT_EQ(platf::systemAudioIOProc(0, &timeStamp, &input, &timeStamp, &output, &timeStamp, &procData), noErr);

    // Exactly one callback of silence in the client's format, and no device audio
    uint32_t available = 0;
    const auto *data = static_cast<const float *>(TPCircularBufferTail(&avAudio->audioSampleBuffer, &available));
    EXPECT_EQ(available, static_cast<uint32_t>(frames * clientChannels * sizeof(float)));
    const size_t sampleCount = available / sizeof(float);
    EXPECT_TRUE(std::all_of(data, data + sampleCount, [](float s) { return s == 0.0f; }));

    AudioConverterDispose(converter);
    [avAudio cleanupAudioBuffer];
    [avAudio release];
  }
  @catch (NSException *exception) {
    FAIL() << "Caught NSException: " << ([exception.reason UTF8String] ?: "unknown reason");
  }
}

/**
 * @brief Test that the AudioConverter keeps producing audio on every callback, not only the first.
 *
 * Feeds a continuous 1 kHz sine through real AudioConverters and checks the total output frame count against the
 * rate ratio, the level of channels 0 and 1, and that the last callbacks still produce audio.
 */
TEST_F(AVAudioTest, ConverterKeepsProducingAcrossCallbacks) {
  struct ConverterCase {
    const char *name;  ///< Case name used in failure messages
    Float64 inRate;  ///< Device sample rate in Hz
    UInt32 outChannels;  ///< Client channel count
    Float64 outRate;  ///< Client sample rate in Hz
  };

  const std::vector<ConverterCase> cases = {
    {"44100/2 -> 48000/2", 44100.0, 2, 48000.0},
    {"48000/2 -> 48000/6", 48000.0, 6, 48000.0},
    {"48000/2 -> 48000/8", 48000.0, 8, 48000.0},
    {"96000/2 -> 48000/2", 96000.0, 2, 48000.0},
  };
  const UInt32 inChannels = 2;
  const UInt32 frames = 240;  // Input frames per callback
  const int callbacks = 100;
  const int tailCallbacks = 10;
  const double kPi = 3.14159265358979323846;

  // Root mean square from a running sum of squares and the number of samples it covers
  auto rms = [](double sumSquares, std::uint64_t samples) {
    return samples > 0 ? std::sqrt(sumSquares / static_cast<double>(samples)) : 0.0;
  };

  for (const auto &c : cases) {
    @try {
      AVAudio *avAudio = [[AVAudio alloc] init];
      [avAudio initializeAudioBuffer:c.outChannels];

      AudioStreamBasicDescription sourceFormat {};
      sourceFormat.mSampleRate = c.inRate;
      sourceFormat.mFormatID = kAudioFormatLinearPCM;
      sourceFormat.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
      sourceFormat.mBytesPerPacket = sizeof(float) * inChannels;
      sourceFormat.mFramesPerPacket = 1;
      sourceFormat.mBytesPerFrame = sizeof(float) * inChannels;
      sourceFormat.mChannelsPerFrame = inChannels;
      sourceFormat.mBitsPerChannel = 32;

      AudioStreamBasicDescription targetFormat {};
      targetFormat.mSampleRate = c.outRate;
      targetFormat.mFormatID = kAudioFormatLinearPCM;
      targetFormat.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
      targetFormat.mBytesPerPacket = sizeof(float) * c.outChannels;
      targetFormat.mFramesPerPacket = 1;
      targetFormat.mBytesPerFrame = sizeof(float) * c.outChannels;
      targetFormat.mChannelsPerFrame = c.outChannels;
      targetFormat.mBitsPerChannel = 32;

      AudioConverterRef converter = nullptr;
      OSStatus status = AudioConverterNew(&sourceFormat, &targetFormat, &converter);
      EXPECT_EQ(status, noErr) << c.name;
      if (status != noErr) {
        [avAudio cleanupAudioBuffer];
        [avAudio release];
        continue;
      }

      // Same sizing as the real setup: 8x the requested frame size, in the client's channel count
      std::vector<float> conversionBuffer(frames * 8 * c.outChannels);

      AVAudioIOProcData procData = {};
      procData.avAudio = avAudio;
      procData.clientRequestedChannels = c.outChannels;
      procData.clientRequestedFrameSize = frames;
      procData.aggregateDeviceChannels = inChannels;
      procData.audioConverter = converter;
      procData.conversionBuffer = conversionBuffer.data();
      procData.conversionBufferSize = static_cast<UInt32>(conversionBuffer.size() * sizeof(float));

      std::vector<float> input(frames * inChannels);
      AudioBufferList inputList = {};
      inputList.mNumberBuffers = 1;
      inputList.mBuffers[0].mNumberChannels = inChannels;
      inputList.mBuffers[0].mDataByteSize = static_cast<UInt32>(input.size() * sizeof(float));
      inputList.mBuffers[0].mData = input.data();

      AudioTimeStamp timeStamp = {};
      AudioBufferList outputList = {};

      const UInt32 frameBytes = c.outChannels * sizeof(float);
      std::uint64_t sampleIndex = 0;
      std::uint64_t totalFrames = 0;
      double totalSumSquares = 0.0;
      std::uint64_t totalSamples = 0;
      std::uint64_t tailFrames = 0;
      double tailSumSquares = 0.0;
      std::uint64_t tailSamples = 0;

      for (int i = 0; i < callbacks; ++i) {
        // Continuous sine: the phase carries over from one callback to the next
        for (UInt32 f = 0; f < frames; ++f) {
          const auto v = static_cast<float>(0.5 * std::sin(2.0 * kPi * 1000.0 * static_cast<double>(sampleIndex + f) / c.inRate));
          for (UInt32 ch = 0; ch < inChannels; ++ch) {
            input[f * inChannels + ch] = v;
          }
        }
        sampleIndex += frames;

        EXPECT_EQ(platf::systemAudioIOProc(0, &timeStamp, &inputList, &timeStamp, &outputList, &timeStamp, &procData), noErr) << c.name << ", callback " << i;

        // Drain the ring as the encoder would, measuring channels 0 and 1
        uint32_t available = 0;
        const auto *data = static_cast<const float *>(TPCircularBufferTail(&avAudio->audioSampleBuffer, &available));
        const UInt32 outFrames = available / frameBytes;
        double sumSquares = 0.0;
        for (UInt32 f = 0; f < outFrames; ++f) {
          for (UInt32 ch = 0; ch < 2; ++ch) {
            const double s = data[f * c.outChannels + ch];
            sumSquares += s * s;
          }
        }
        TPCircularBufferConsume(&avAudio->audioSampleBuffer, outFrames * frameBytes);

        totalFrames += outFrames;
        totalSumSquares += sumSquares;
        totalSamples += static_cast<std::uint64_t>(outFrames) * 2;
        if (i >= callbacks - tailCallbacks) {
          tailFrames += outFrames;
          tailSumSquares += sumSquares;
          tailSamples += static_cast<std::uint64_t>(outFrames) * 2;
        }
      }

      const double expectedFrames = static_cast<double>(callbacks) * frames * c.outRate / c.inRate;
      EXPECT_GE(static_cast<double>(totalFrames), 0.95 * expectedFrames) << c.name << ": " << totalFrames << " frames out";
      EXPECT_LE(static_cast<double>(totalFrames), 1.01 * expectedFrames) << c.name << ": " << totalFrames << " frames out";
      EXPECT_GT(rms(totalSumSquares, totalSamples), 0.2) << c.name;
      EXPECT_GT(tailFrames, 0U) << c.name << ": the last " << tailCallbacks << " callbacks produced no audio";
      EXPECT_GT(rms(tailSumSquares, tailSamples), 0.2) << c.name << ": the last " << tailCallbacks << " callbacks";

      AudioConverterDispose(converter);
      [avAudio cleanupAudioBuffer];
      [avAudio release];
    }
    @catch (NSException *exception) {
      FAIL() << c.name << ": caught NSException: " << ([exception.reason UTF8String] ?: "unknown reason");
    }
  }
}

#endif  // __APPLE__
