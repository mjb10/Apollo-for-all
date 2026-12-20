/**
 * @file src/platform/macos/hdr.mm
 * @brief HDR helpers for macOS capture. See hdr.h.
 *
 * Manual reference counting (no ARC): every CoreFoundation, CoreVideo and VideoToolbox object created here is released
 * by the code that created it, also on the error paths.
 */

// standard includes
#include <cstring>

// platform includes
#include <AppKit/AppKit.h>

// local includes
#include "src/logging.h"
#include "src/platform/macos/hdr.h"

namespace platf::hdr {
  using namespace std::literals;

  namespace {

    /// Primaries of BT.2020, in units of 1/50000: red, green and blue, in RGB order.
    constexpr uint16_t bt2020_primaries[3][2] = {
      {35400, 14600},  // red
      {8500, 39850},  // green
      {6550, 2300},  // blue
    };

    /// White point of D65, in units of 1/50000.
    constexpr uint16_t d65_white_point[2] = {15635, 16450};

    /// Peak luminance of the canonical HDR display, in nits.
    constexpr uint16_t max_display_luminance = 1000;

    /// Minimum luminance of the canonical HDR display, in units of 1/10000 nit (0.005 nits).
    constexpr uint16_t min_display_luminance = 50;

    /// Full frame luminance of the canonical HDR display, in nits.
    constexpr uint16_t max_full_frame_luminance = 1000;

    /**
     * @brief Whether a buffer attachment has the expected value.
     * @param buffer Pixel buffer to read.
     * @param key Attachment key, for example kCVImageBufferColorPrimariesKey.
     * @param expected Expected value, for example kCVImageBufferColorPrimaries_ITU_R_2020.
     * @return true if the attachment is present and equal to @p expected.
     */
    bool attachment_equals(CVPixelBufferRef buffer, CFStringRef key, CFStringRef expected) {
      CFTypeRef value = CVBufferCopyAttachment(buffer, key, nullptr);
      if (!value) {
        return false;
      }
      bool equal = CFEqual(value, expected);
      CFRelease(value);
      return equal;
    }
  }  // namespace

  bool display_supports_hdr(CGDirectDisplayID display_id) {
    bool supported = false;

    @autoreleasepool {
      for (NSScreen *screen in [NSScreen screens]) {
        NSNumber *number = [screen.deviceDescription objectForKey:@"NSScreenNumber"];
        if (number && [number unsignedIntValue] == display_id) {
          supported = screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.0;
          break;
        }
      }
    }

    return supported;
  }

  void fill_metadata(SS_HDR_METADATA &metadata) {
    std::memset(&metadata, 0, sizeof(metadata));

    // The primaries are BT.2020, like on Windows, because the stream is converted to BT.2020.
    for (int i = 0; i < 3; ++i) {
      metadata.displayPrimaries[i].x = bt2020_primaries[i][0];
      metadata.displayPrimaries[i].y = bt2020_primaries[i][1];
    }

    metadata.whitePoint.x = d65_white_point[0];
    metadata.whitePoint.y = d65_white_point[1];

    metadata.maxDisplayLuminance = max_display_luminance;
    metadata.minDisplayLuminance = min_display_luminance;

    // The content values are unknown, like on Windows.
    metadata.maxContentLightLevel = 0;
    metadata.maxFrameAverageLightLevel = 0;

    metadata.maxFullFrameLuminance = max_full_frame_luminance;
  }

  bool is_bt2100_pq(CVPixelBufferRef pixel_buffer) {
    if (!pixel_buffer) {
      return false;
    }

    if (CVPixelBufferGetPixelFormatType(pixel_buffer) != kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) {
      return false;
    }

    return attachment_equals(pixel_buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020) &&
           attachment_equals(pixel_buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ) &&
           attachment_equals(pixel_buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020);
  }

  converter_t::~converter_t() {
    if (session) {
      VTPixelTransferSessionInvalidate(session);
      CFRelease(session);
    }

    if (pool) {
      CVPixelBufferPoolRelease(pool);
    }
  }

  CVPixelBufferRef converter_t::convert(CVPixelBufferRef source) {
    if (!source) {
      return nullptr;
    }

    if (!session) {
      OSStatus status = VTPixelTransferSessionCreate(kCFAllocatorDefault, &session);
      if (status == noErr && session) {
        status = VTSessionSetProperty(session, kVTPixelTransferPropertyKey_DestinationColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_2020);
        if (status == noErr) {
          status = VTSessionSetProperty(session, kVTPixelTransferPropertyKey_DestinationTransferFunction, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ);
        }
        if (status == noErr) {
          status = VTSessionSetProperty(session, kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_2020);
        }
      }

      if (status != noErr || !session) {
        if (!error_logged) {
          BOOST_LOG(error) << "HDR: failed to create the pixel transfer session, OSStatus "sv << static_cast<int>(status);
          error_logged = true;
        }
        if (session) {
          VTPixelTransferSessionInvalidate(session);
          CFRelease(session);
          session = nullptr;
        }
        return nullptr;
      }
    }

    const int width = static_cast<int>(CVPixelBufferGetWidth(source));
    const int height = static_cast<int>(CVPixelBufferGetHeight(source));

    if (!pool || pool_width != width || pool_height != height) {
      if (pool) {
        CVPixelBufferPoolRelease(pool);
        pool = nullptr;
      }

      const int32_t format = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange;
      CFNumberRef format_number = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &format);
      CFNumberRef width_number = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &width);
      CFNumberRef height_number = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &height);
      CFMutableDictionaryRef io_surface_properties = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
      CFMutableDictionaryRef attributes = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);

      CFDictionarySetValue(attributes, kCVPixelBufferPixelFormatTypeKey, format_number);
      CFDictionarySetValue(attributes, kCVPixelBufferWidthKey, width_number);
      CFDictionarySetValue(attributes, kCVPixelBufferHeightKey, height_number);
      CFDictionarySetValue(attributes, kCVPixelBufferIOSurfacePropertiesKey, io_surface_properties);

      CVReturn result = CVPixelBufferPoolCreate(kCFAllocatorDefault, nullptr, attributes, &pool);

      CFRelease(attributes);
      CFRelease(io_surface_properties);
      CFRelease(height_number);
      CFRelease(width_number);
      CFRelease(format_number);

      if (result != kCVReturnSuccess || !pool) {
        pool = nullptr;
        if (!error_logged) {
          BOOST_LOG(error) << "HDR: failed to create the pixel buffer pool, CVReturn "sv << static_cast<int>(result);
          error_logged = true;
        }
        return nullptr;
      }

      pool_width = width;
      pool_height = height;
    }

    CVPixelBufferRef destination = nullptr;
    CVReturn result = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &destination);
    if (result != kCVReturnSuccess || !destination) {
      if (!error_logged) {
        BOOST_LOG(error) << "HDR: failed to create a pixel buffer, CVReturn "sv << static_cast<int>(result);
        error_logged = true;
      }
      return nullptr;
    }

    CVBufferSetAttachment(destination, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(destination, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(destination, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, kCVAttachmentMode_ShouldPropagate);

    OSStatus status = VTPixelTransferSessionTransferImage(session, source, destination);
    if (status != noErr) {
      if (!error_logged) {
        BOOST_LOG(error) << "HDR: failed to convert the frame to BT.2100 PQ, OSStatus "sv << static_cast<int>(status);
        error_logged = true;
      }
      CFRelease(destination);
      return nullptr;
    }

    return destination;
  }
}  // namespace platf::hdr
