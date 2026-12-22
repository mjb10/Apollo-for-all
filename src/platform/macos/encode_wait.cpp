/**
 * @file src/platform/macos/encode_wait.cpp
 * @brief Keeps the VideoToolbox encoder from holding back more frames than it needs.
 */
// standard includes
#include <chrono>
#include <thread>

// platform includes
#include <dlfcn.h>
#include <VideoToolbox/VideoToolbox.h>

// local includes
#include "src/logging.h"
#include "src/platform/macos/encode_wait.h"

using namespace std::literals;

namespace {
  /**
   * @brief Number of frames that the encoder has not finished.
   */
  int unfinished_frames(VTCompressionSessionRef session) {
    CFNumberRef value = nullptr;
    int count = 0;
    if (VTSessionCopyProperty(session, kVTCompressionPropertyKey_NumberOfPendingFrames, nullptr, &value) == noErr && value) {
      CFNumberGetValue(value, kCFNumberIntType, &count);
      CFRelease(value);
    }
    return count;
  }
}  // namespace

/**
 * @brief Encode a frame, and wait until the encoder has no more unfinished frames than allowed.
 *
 * FFmpeg returns at most one packet for each frame it gets, and it does not wait for the encoder. So a frame that was late once, such as the first one, delayed all the frames after it until the stream ended.
 * FFmpeg gives no access to its session: this function takes the place of the one in the framework for the static FFmpeg library linked into Apollo.
 */
OSStatus VTCompressionSessionEncodeFrame(VTCompressionSessionRef session, CVImageBufferRef image, CMTime pts, CMTime duration, CFDictionaryRef properties, void *frame_context, VTEncodeInfoFlags *info_flags) {
  static const auto encode = reinterpret_cast<decltype(&VTCompressionSessionEncodeFrame)>(dlsym(RTLD_NEXT, "VTCompressionSessionEncodeFrame"));

  // One thread encodes all the streams. With two clients, this starts again on every frame, so no frame waits.
  static thread_local platf::encode_pacer_t pacer;
  static thread_local VTCompressionSessionRef last_session = nullptr;
  static thread_local CMTimeValue last_pts = 0;
  if (session != last_session || pts.value < last_pts) {
    pacer = {};
  }
  last_session = session;
  last_pts = pts.value;

  const auto start = platf::encode_pacer_t::clock::now();
  const OSStatus status = encode(session, image, pts, duration, properties, frame_context, info_flags);
  if (status != noErr) {
    return status;
  }

  // If a wait fails or reaches its limit, the frame still arrives later, as it did without the wait
  if (pacer.one_waits) {
    for (int i = 0; i < 500 && unfinished_frames(session) > 1; ++i) {
      std::this_thread::sleep_for(200us);
    }
  } else {
    VTCompressionSessionCompleteFrames(session, pts);
  }

  if (pacer.add(start, platf::encode_pacer_t::clock::now(), pts.timescale)) {
    BOOST_LOG(info) << "The encoder is at its limit: one frame may wait in it, to keep the frames per second"sv;
  }
  return status;
}
