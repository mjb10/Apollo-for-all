/**
 * @file src/platform/macos/encode_wait.cpp
 * @brief Makes the VideoToolbox encoder deliver each frame before the next one starts.
 */
// platform includes
#include <dlfcn.h>
#include <VideoToolbox/VideoToolbox.h>

/**
 * @brief Encode a frame and wait until it is done.
 *
 * FFmpeg returns at most one packet for each frame it gets, and it does not wait for the encoder. So a frame that was late once, such as the first one, delayed all the frames after it until the stream ended.
 * FFmpeg gives no access to its session: this function takes the place of the one in the framework for the static FFmpeg library linked into Apollo.
 *
 * shortcut: one frame at a time, so with demanding images an M4 Pro stays at about 110 fps at 1440p and 58 fps at 4K. If that is not enough, allow two frames in flight and count them in the output callback.
 */
OSStatus VTCompressionSessionEncodeFrame(VTCompressionSessionRef session, CVImageBufferRef image, CMTime pts, CMTime duration, CFDictionaryRef properties, void *frame_context, VTEncodeInfoFlags *info_flags) {
  static const auto encode = reinterpret_cast<decltype(&VTCompressionSessionEncodeFrame)>(dlsym(RTLD_NEXT, "VTCompressionSessionEncodeFrame"));

  const OSStatus status = encode(session, image, pts, duration, properties, frame_context, info_flags);
  if (status == noErr) {
    // The result is not checked: if the wait fails, the frame still arrives later, as it did without the wait
    VTCompressionSessionCompleteFrames(session, pts);
  }
  return status;
}
