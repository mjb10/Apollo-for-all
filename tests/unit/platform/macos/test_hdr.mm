/**
 * @file tests/unit/platform/macos/test_hdr.mm
 * @brief Unit tests for src/platform/macos/hdr.*.
 *        Only pure functions and conversions between test buffers are tested here. No display state is read or changed.
 */

// Only compile these tests on macOS
#ifdef __APPLE__

  // standard includes
  #include <cstring>

  // test includes
  #include "../../../tests_common.h"

  // local includes
  #include <src/platform/macos/hdr.h>

namespace hdr = platf::hdr;

namespace {

  /**
   * @brief Create a pixel buffer for the tests. The caller releases it.
   * @param width Width in pixels.
   * @param height Height in pixels.
   * @param format Pixel format.
   * @return The buffer, or nullptr on failure.
   */
  CVPixelBufferRef make_buffer(int width, int height, OSType format) {
    CFMutableDictionaryRef io_surface_properties = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFMutableDictionaryRef attributes = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(attributes, kCVPixelBufferIOSurfacePropertiesKey, io_surface_properties);

    CVPixelBufferRef buffer = nullptr;
    CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attributes, &buffer);

    CFRelease(attributes);
    CFRelease(io_surface_properties);
    return buffer;
  }

  /**
   * @brief Attach the BT.709 color description to a buffer.
   * @param buffer Buffer to change.
   */
  void attach_bt709(CVPixelBufferRef buffer) {
    CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
  }

  /**
   * @brief Attach the BT.2100 PQ color description to a buffer.
   * @param buffer Buffer to change.
   */
  void attach_pq(CVPixelBufferRef buffer) {
    CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, kCVAttachmentMode_ShouldPropagate);
  }

  /**
   * @brief Create a BGRA buffer filled with gray, tagged as BT.709.
   * @param width Width in pixels.
   * @param height Height in pixels.
   * @return The buffer, or nullptr on failure. The caller releases it.
   */
  CVPixelBufferRef make_gray_bgra(int width, int height) {
    CVPixelBufferRef buffer = make_buffer(width, height, kCVPixelFormatType_32BGRA);
    if (!buffer) {
      return nullptr;
    }

    CVPixelBufferLockBaseAddress(buffer, 0);
    auto *base = static_cast<uint8_t *>(CVPixelBufferGetBaseAddress(buffer));
    std::memset(base, 0x80, CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer));
    CVPixelBufferUnlockBaseAddress(buffer, 0);

    attach_bt709(buffer);
    return buffer;
  }
}  // namespace

/**
 * @brief fill_metadata sets every field the client needs.
 */
TEST(HdrTest, FillMetadata) {
  SS_HDR_METADATA metadata {};
  hdr::fill_metadata(metadata);

  EXPECT_EQ(metadata.displayPrimaries[0].x, 35400);
  EXPECT_EQ(metadata.displayPrimaries[0].y, 14600);
  EXPECT_EQ(metadata.displayPrimaries[1].x, 8500);
  EXPECT_EQ(metadata.displayPrimaries[1].y, 39850);
  EXPECT_EQ(metadata.displayPrimaries[2].x, 6550);
  EXPECT_EQ(metadata.displayPrimaries[2].y, 2300);
  EXPECT_EQ(metadata.whitePoint.x, 15635);
  EXPECT_EQ(metadata.whitePoint.y, 16450);
  EXPECT_EQ(metadata.maxDisplayLuminance, 1000);
  EXPECT_EQ(metadata.minDisplayLuminance, 50);
  EXPECT_EQ(metadata.maxContentLightLevel, 0);
  EXPECT_EQ(metadata.maxFrameAverageLightLevel, 0);
  EXPECT_EQ(metadata.maxFullFrameLuminance, 1000);
}

/**
 * @brief is_bt2100_pq is false for a null buffer.
 */
TEST(HdrTest, NullIsNotPq) {
  EXPECT_FALSE(hdr::is_bt2100_pq(nullptr));
}

/**
 * @brief is_bt2100_pq is false for 10-bit without color attachments.
 */
TEST(HdrTest, TenBitWithoutAttachmentsIsNotPq) {
  CVPixelBufferRef buffer = make_buffer(64, 64, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange);
  ASSERT_NE(buffer, nullptr);

  EXPECT_FALSE(hdr::is_bt2100_pq(buffer));

  CVPixelBufferRelease(buffer);
}

/**
 * @brief is_bt2100_pq is true for 10-bit with the PQ attachments.
 */
TEST(HdrTest, TenBitWithPqAttachmentsIsPq) {
  CVPixelBufferRef buffer = make_buffer(64, 64, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange);
  ASSERT_NE(buffer, nullptr);
  attach_pq(buffer);

  EXPECT_TRUE(hdr::is_bt2100_pq(buffer));

  CVPixelBufferRelease(buffer);
}

/**
 * @brief is_bt2100_pq is false for 8-bit even with the PQ attachments.
 */
TEST(HdrTest, EightBitIsNotPq) {
  CVPixelBufferRef buffer = make_buffer(64, 64, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
  ASSERT_NE(buffer, nullptr);
  attach_pq(buffer);

  EXPECT_FALSE(hdr::is_bt2100_pq(buffer));

  CVPixelBufferRelease(buffer);
}

/**
 * @brief convert turns a BT.709 BGRA buffer into a 64x64 BT.2100 PQ buffer.
 */
TEST(HdrTest, ConvertsBgraToPq) {
  CVPixelBufferRef source = make_gray_bgra(64, 64);
  ASSERT_NE(source, nullptr);

  hdr::converter_t converter;
  CVPixelBufferRef converted = converter.convert(source);
  ASSERT_NE(converted, nullptr);

  EXPECT_EQ(CVPixelBufferGetWidth(converted), 64);
  EXPECT_EQ(CVPixelBufferGetHeight(converted), 64);
  EXPECT_TRUE(hdr::is_bt2100_pq(converted));

  CVPixelBufferRelease(converted);
  CVPixelBufferRelease(source);
}

/**
 * @brief convert follows a change of frame size.
 */
TEST(HdrTest, FollowsSizeChange) {
  hdr::converter_t converter;

  CVPixelBufferRef small = make_gray_bgra(64, 64);
  ASSERT_NE(small, nullptr);
  CVPixelBufferRef converted_small = converter.convert(small);
  ASSERT_NE(converted_small, nullptr);
  CVPixelBufferRelease(converted_small);
  CVPixelBufferRelease(small);

  CVPixelBufferRef wide = make_gray_bgra(128, 64);
  ASSERT_NE(wide, nullptr);
  CVPixelBufferRef converted_wide = converter.convert(wide);
  ASSERT_NE(converted_wide, nullptr);

  EXPECT_EQ(CVPixelBufferGetWidth(converted_wide), 128);
  EXPECT_EQ(CVPixelBufferGetHeight(converted_wide), 64);

  CVPixelBufferRelease(converted_wide);
  CVPixelBufferRelease(wide);
}

/**
 * @brief convert gives nullptr for a null source.
 */
TEST(HdrTest, NullSourceGivesNull) {
  hdr::converter_t converter;
  EXPECT_EQ(converter.convert(nullptr), nullptr);
}

/**
 * @brief display_supports_hdr is false for a display that does not exist.
 */
TEST(HdrTest, UnknownDisplayIsNotHdr) {
  EXPECT_FALSE(hdr::display_supports_hdr(0xFFFFFFF0));
}

#endif
