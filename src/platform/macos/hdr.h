/**
 * @file src/platform/macos/hdr.h
 * @brief HDR helpers for macOS capture: detects HDR displays, fills the HDR metadata for the client and converts
 *        captured frames to 10-bit BT.2100 PQ, which is what HEVC Main10 HDR streams need.
 */
#pragma once

// platform includes
#include <CoreGraphics/CoreGraphics.h>
#include <CoreVideo/CoreVideo.h>
#include <VideoToolbox/VideoToolbox.h>

// lib includes
#include <moonlight-common-c/src/Limelight.h>

namespace platf::hdr {

  /**
   * @brief Whether a display can show HDR: its EDR headroom is above 1. False for an unknown display.
   * @param display_id Core Graphics ID of the display.
   * @return true if the display has EDR headroom.
   */
  bool display_supports_hdr(CGDirectDisplayID display_id);

  /**
   * @brief Metadata sent to the client for an HDR stream. The capture is tone-mapped for a canonical HDR display,
   *        so the values describe that display, not this Mac's screen.
   * @param metadata Structure that receives the values.
   */
  void fill_metadata(SS_HDR_METADATA &metadata);

  /**
   * @brief Whether a pixel buffer is already what the encoder needs: 10-bit 4:2:0 with BT.2020 primaries,
   *        PQ transfer and BT.2020 matrix.
   * @param pixel_buffer Pixel buffer to check. nullptr gives false.
   * @return true if the buffer is already BT.2100 PQ.
   */
  bool is_bt2100_pq(CVPixelBufferRef pixel_buffer);

  /**
   * @brief Converts any captured pixel buffer to 10-bit 4:2:0 BT.2100 PQ on the GPU.
   */
  class converter_t {
  public:
    /// Creates an empty converter. The VideoToolbox session is created on the first conversion.
    converter_t() = default;

    /// Releases the VideoToolbox session and the buffer pool.
    ~converter_t();

    converter_t(const converter_t &) = delete;
    converter_t &operator=(const converter_t &) = delete;

    /**
     * @brief Convert a captured buffer to 10-bit BT.2100 PQ.
     * @param source Captured buffer. Not released by this function.
     * @return Converted buffer that the caller releases, or nullptr on failure.
     */
    CVPixelBufferRef convert(CVPixelBufferRef source) CF_RETURNS_RETAINED;

  private:
    VTPixelTransferSessionRef session = nullptr;  ///< Session that does the conversion.
    CVPixelBufferPoolRef pool = nullptr;  ///< Pool of destination buffers, recreated when the size changes.
    int pool_width = 0;  ///< Width of the buffers in the pool.
    int pool_height = 0;  ///< Height of the buffers in the pool.
    bool error_logged = false;  ///< Whether an error was already logged, so the log does not fill up.
  };
}  // namespace platf::hdr
