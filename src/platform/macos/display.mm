/**
 * @file src/platform/macos/display.mm
 * @brief Definitions for display capture on macOS.
 */
// local includes
#include "src/config.h"
#include "src/logging.h"
#include "src/platform/common.h"
#include "src/platform/macos/av_img_t.h"
#include "src/platform/macos/capture_retry.h"
#include "src/platform/macos/hdr.h"
#include "src/platform/macos/misc.h"
#include "src/platform/macos/nv12_zero_device.h"
#include "src/platform/macos/power.h"
#import "src/platform/macos/sc_capture.h"
#include "src/platform/macos/virtual_display/virtual_display.h"
#include "src/utility.h"

// standard includes
#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <memory>
#include <optional>
#include <string>
#include <thread>

// Avoid conflict between AVFoundation and libavutil both defining AVMediaType
#define AVMediaType AVMediaType_FFmpeg
#include "src/video.h"
#undef AVMediaType

namespace fs = std::filesystem;

namespace platf {
  using namespace std::literals;

  namespace {
    constexpr auto capture_poll_step = 16ms;          // wait step inside capture(); a still screen repeats its last image at this pace
    constexpr auto capture_first_frame_timeout = 3s;  // no frame after this long: reinit
    constexpr auto capture_retry_delay = 200ms;       // pause before rebuilding a failed capture
    constexpr auto display_wake_timeout = 3s;         // a sleeping display is woken up this long
    constexpr auto display_wake_poll_step = 50ms;     // check the sleep state this often while waking
    capture_retry_t capture_retry;                    // Outlives the display, which is rebuilt after each failure.
    CGDirectDisplayID hdr_rejected_display = 0;       // Display whose HDR capture macOS rejected during this stream; 0 if none. Outlives the display too.

    // dispatch_time() takes nanoseconds.
    dispatch_time_t dispatch_delay_from_now(std::chrono::nanoseconds delay) {
      return dispatch_time(DISPATCH_TIME_NOW, delay.count());
    }

    /**
     * @brief Wrap a pixel buffer in a sample buffer that has the timing of another sample buffer.
     *
     * @param pixel_buffer Pixel buffer to wrap. It is retained, not consumed.
     * @param timing_source Sample buffer whose timing is copied. It is not consumed.
     * @return The new sample buffer, which the caller releases; `nullptr` if anything fails.
     */
    CMSampleBufferRef wrap_pixel_buffer(CVPixelBufferRef pixel_buffer, CMSampleBufferRef timing_source) CF_RETURNS_RETAINED {
      CMSampleTimingInfo timing = {kCMTimeInvalid, kCMTimeInvalid, kCMTimeInvalid};
      if (CMSampleBufferGetSampleTimingInfo(timing_source, 0, &timing) != noErr) {
        timing = {kCMTimeInvalid, kCMTimeInvalid, kCMTimeInvalid};
      }

      CMVideoFormatDescriptionRef format_desc = nullptr;
      auto status = CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pixel_buffer, &format_desc);
      if (status != noErr || !format_desc) {
        BOOST_LOG(error) << "Failed to create format description for converted frame"sv;
        return nullptr;
      }

      CMSampleBufferRef sample_buffer = nullptr;
      status = CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, pixel_buffer, format_desc, &timing, &sample_buffer);
      CFRelease(format_desc);

      if (status != noErr || !sample_buffer) {
        BOOST_LOG(error) << "Failed to create sample buffer for converted frame"sv;
        return nullptr;
      }
      return sample_buffer;
    }

    /**
     * @brief Describe the format of a pixel buffer for the log: FourCC and the color attachments.
     *
     * @param pixel_buffer Pixel buffer to describe. It is not consumed.
     * @return Text such as `x420, primaries ITU_R_2020, transfer SMPTE_ST_2084_PQ, matrix ITU_R_2020`. Missing values are "none".
     */
    std::string describe_pixel_buffer(CVPixelBufferRef pixel_buffer) {
      const auto format = CVPixelBufferGetPixelFormatType(pixel_buffer);
      std::string text {static_cast<char>(format >> 24), static_cast<char>(format >> 16), static_cast<char>(format >> 8), static_cast<char>(format)};

      auto attachment_text = [pixel_buffer](CFStringRef key) {
        std::string result = "none";
        CFTypeRef value = CVBufferCopyAttachment(pixel_buffer, key, nullptr);
        if (value && CFGetTypeID(value) == CFStringGetTypeID()) {
          char buffer[256];
          if (CFStringGetCString(static_cast<CFStringRef>(value), buffer, sizeof(buffer), kCFStringEncodingUTF8)) {
            result = buffer;
          }
        }
        if (value) {
          CFRelease(value);
        }
        return result;
      };

      text += ", primaries " + attachment_text(kCVImageBufferColorPrimariesKey);
      text += ", transfer " + attachment_text(kCVImageBufferTransferFunctionKey);
      text += ", matrix " + attachment_text(kCVImageBufferYCbCrMatrixKey);
      return text;
    }

    /**
     * @brief Wrap a frame from ScreenCaptureKit into the image object used by the encoder.
     *
     * If a converter is given and the frame is not BT.2100 PQ yet, the frame is converted first.
     * If the conversion fails, the original frame is sent: wrong colors are better than no image.
     *
     * @param sample_buffer Sample buffer to take. It is retained, not consumed.
     * @param img Image object to populate.
     * @param converter Converter to BT.2100 PQ, or nullptr when no conversion is needed.
     * @return `true` when the sample buffer contained a usable pixel buffer.
     */
    bool process_frame(CMSampleBufferRef sample_buffer, img_t *img, hdr::converter_t *converter) {
      auto pixel_buffer = CMSampleBufferGetImageBuffer(sample_buffer);
      if (!pixel_buffer) {
        return false;
      }

      CMSampleBufferRef converted_sample = nullptr;
      auto release_converted = util::fail_guard([&converted_sample]() {
        if (converted_sample) {
          CFRelease(converted_sample);
        }
      });
      if (converter && !hdr::is_bt2100_pq(pixel_buffer)) {
        CVPixelBufferRef converted = converter->convert(pixel_buffer);
        if (converted) {
          converted_sample = wrap_pixel_buffer(converted, sample_buffer);
          CVPixelBufferRelease(converted);
        }
        // If the conversion failed, the original frame is sent: wrong colors are better than no image. The converter logs the error.
        if (converted_sample) {
          sample_buffer = converted_sample;
          pixel_buffer = CMSampleBufferGetImageBuffer(sample_buffer);
        }
      }

      auto new_sample_buffer = std::make_shared<av_sample_buf_t>(sample_buffer);
      auto new_pixel_buffer = std::make_shared<av_pixel_buf_t>(new_sample_buffer->buf);

      auto av_img = (av_img_t *) img;

      auto old_data_retainer = std::make_shared<temp_retain_av_img_t>(
        av_img->sample_buffer,
        av_img->pixel_buffer,
        img->data
      );

      av_img->sample_buffer = new_sample_buffer;
      av_img->pixel_buffer = new_pixel_buffer;
      img->data = new_pixel_buffer->data();

      img->width = (int) CVPixelBufferGetWidth(new_pixel_buffer->buf);
      img->height = (int) CVPixelBufferGetHeight(new_pixel_buffer->buf);
      img->row_pitch = CVPixelBufferIsPlanar(new_pixel_buffer->buf) ?
                         (int) CVPixelBufferGetBytesPerRowOfPlane(new_pixel_buffer->buf, 0) :
                         (int) CVPixelBufferGetBytesPerRow(new_pixel_buffer->buf);
      img->pixel_pitch = img->row_pitch / img->width;

      old_data_retainer = nullptr;
      return true;
    }

    // Fills an image with black. Zeros would be green in the YCbCr formats.
    void fill_black(CVPixelBufferRef pixel_buffer) {
      CVPixelBufferLockBaseAddress(pixel_buffer, 0);
      const auto format = CVPixelBufferGetPixelFormatType(pixel_buffer);
      if (CVPixelBufferIsPlanar(pixel_buffer)) {
        for (std::size_t plane = 0; plane < CVPixelBufferGetPlaneCount(pixel_buffer); ++plane) {
          auto *base = CVPixelBufferGetBaseAddressOfPlane(pixel_buffer, plane);
          const auto bytes = CVPixelBufferGetBytesPerRowOfPlane(pixel_buffer, plane) * CVPixelBufferGetHeightOfPlane(pixel_buffer, plane);
          if (format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) {
            // Each 10-bit sample is stored in the high bits of a 16-bit word.
            std::fill_n(static_cast<std::uint16_t *>(base), bytes / sizeof(std::uint16_t), static_cast<std::uint16_t>((plane == 0 ? 64 : 512) << 6));
          } else {
            std::memset(base, plane == 0 ? 16 : 128, bytes);
          }
        }
      } else {
        std::memset(CVPixelBufferGetBaseAddress(pixel_buffer), 0, CVPixelBufferGetBytesPerRow(pixel_buffer) * CVPixelBufferGetHeight(pixel_buffer));
      }
      CVPixelBufferUnlockBaseAddress(pixel_buffer, 0);
    }

    /**
     * @brief Synthesize a blank frame for a capture that only delivers frames when the screen changes.
     *
     * @param img Image object to populate.
     * @param width Frame width in pixels.
     * @param height Frame height in pixels.
     * @param pixel_format Pixel format of the synthesized frame.
     * @return 0 on success; nonzero on failure.
     */
    int make_dummy_img(img_t *img, int width, int height, OSType pixel_format) {
      CVPixelBufferRef pixel_buffer = nullptr;
      NSDictionary *attrs = @{
        (NSString *) kCVPixelBufferIOSurfacePropertiesKey: @ {},
      };

      auto status = CVPixelBufferCreate(
        kCFAllocatorDefault,
        width,
        height,
        pixel_format,
        (__bridge CFDictionaryRef) attrs,
        &pixel_buffer
      );

      if (status != kCVReturnSuccess || !pixel_buffer) {
        BOOST_LOG(error) << "Dummy image: failed to create pixel buffer"sv;
        return 1;
      }

      fill_black(pixel_buffer);

      CMVideoFormatDescriptionRef format_desc = nullptr;
      status = CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pixel_buffer, &format_desc);
      if (status != noErr || !format_desc) {
        CVPixelBufferRelease(pixel_buffer);
        BOOST_LOG(error) << "Dummy image: failed to create format description"sv;
        return 1;
      }

      CMSampleTimingInfo timing = {kCMTimeInvalid, kCMTimeInvalid, kCMTimeInvalid};
      CMSampleBufferRef sample_buffer = nullptr;
      status = CMSampleBufferCreateForImageBuffer(kCFAllocatorDefault, pixel_buffer, YES, nullptr, nullptr, format_desc, &timing, &sample_buffer);
      CFRelease(format_desc);

      if (status != noErr || !sample_buffer) {
        CVPixelBufferRelease(pixel_buffer);
        BOOST_LOG(error) << "Dummy image: failed to create sample buffer"sv;
        return 1;
      }

      auto ret = process_frame(sample_buffer, img, nullptr) ? 0 : 1;
      CFRelease(sample_buffer);
      CVPixelBufferRelease(pixel_buffer);

      return ret;
    }
  }  // namespace

  struct av_display_t: public display_t {
    SCCapture *sc_capture {};
    CGDirectDisplayID display_id {};
    // Virtual display active when this capture was opened; 0 if there is none.
    std::uint32_t virtual_id {};
    // Display name from the configuration, and the framerate. Both are used by open().
    std::string configured_name;
    int framerate {};
    int dynamic_range {};  // Dynamic range asked by the client: 0 is SDR.
    bool hdr_capture {};  // Whether this capture is HDR. Decided once, in open(). If macOS rejects HDR later, the display is opened again.
    hdr::converter_t hdr_converter;  // Converts frames that macOS does not deliver as BT.2100 PQ.
    bool hdr_format_logged {};

    ~av_display_t() override {
      [sc_capture stopCapture];
      [sc_capture release];
    }

    /**
     * Opens the display to stream: the virtual one if it is active, else the configured one, else the main one.
     * Called once, by display(). After a failed capture a new av_display_t is created instead.
     * @return false if the display could not be opened.
     */
    bool open() {
      // Decide now whether a virtual display is needed. Does nothing unless a stream is running.
      vdisplay::refresh();
      // Read after refresh(): the virtual display is only published once it is ready.
      virtual_id = vdisplay::active_display();

      // Default to main display
      display_id = CGMainDisplayID();
      if (virtual_id != 0) {
        display_id = virtual_id;
      }

      // Print all displays available with it's name and id
      auto display_array = [SCCapture displayNames];
      BOOST_LOG(info) << "Detecting displays"sv;
      for (NSDictionary *item in display_array) {
        NSNumber *item_id = item[@"id"];
        // We need show display's product name and corresponding display number given by user
        NSString *name = item[@"displayName"];
        // We are using CGGetActiveDisplayList that only returns active displays so hardcoded connected value in log to true
        BOOST_LOG(info) << "Detected display: "sv << name.UTF8String << " (id: "sv << [NSString stringWithFormat:@"%@", item_id].UTF8String << ") connected: true"sv;
        if (virtual_id == 0 && !configured_name.empty() && std::atoi(configured_name.c_str()) == [item_id unsignedIntValue]) {
          display_id = [item_id unsignedIntValue];
        }
      }
      BOOST_LOG(info) << "Configuring selected display ("sv << display_id << ") to stream"sv;

      // A sleeping display gives no image. Wake it up and give it a moment.
      if (CGDisplayIsAsleep(display_id)) {
        BOOST_LOG(info) << "Waking up display "sv << display_id;
        power::wake_display();

        auto deadline = std::chrono::steady_clock::now() + display_wake_timeout;
        while (CGDisplayIsAsleep(display_id) && std::chrono::steady_clock::now() < deadline) {
          std::this_thread::sleep_for(display_wake_poll_step);
        }

        if (CGDisplayIsAsleep(display_id)) {
          BOOST_LOG(warning) << "Display "sv << display_id << " did not wake up"sv;
        }
      }

      sc_capture = [[SCCapture alloc] initWithDisplay:display_id frameRate:framerate];
      if (!sc_capture) {
        return false;
      }

      if (dynamic_range > 0) {
        if (@available(macOS 15.0, *)) {
          if (display_id == hdr_rejected_display) {
            BOOST_LOG(info) << "HDR capture of display "sv << display_id << ": off, macOS rejected it"sv;
          } else {
            hdr_capture = hdr::display_supports_hdr(display_id);
            BOOST_LOG(info) << "HDR capture of display "sv << display_id << (hdr_capture ? ": on"sv : ": off, the display cannot show HDR"sv);
          }
        } else {
          BOOST_LOG(info) << "HDR capture needs macOS 15 or later"sv;
        }
      }
      sc_capture.hdr = hdr_capture;

      width = sc_capture.frameWidth;
      height = sc_capture.frameHeight;
      // We also need set env_width and env_height for absolute mouse coordinates
      env_width = width;
      env_height = height;
      return true;
    }

    /**
     * @brief Whether this capture delivers HDR frames.
     * @return true if the capture is HDR.
     */
    bool is_hdr() override {
      return hdr_capture;
    }

    /**
     * @brief Metadata for the client. Zeroed and false when the capture is SDR.
     * @param metadata Structure that receives the values.
     * @return true if the metadata is for an HDR stream.
     */
    bool get_hdr_metadata(SS_HDR_METADATA &metadata) override {
      if (!hdr_capture) {
        std::memset(&metadata, 0, sizeof(metadata));
        return false;
      }
      hdr::fill_metadata(metadata);
      return true;
    }

    /**
     * Logs a capture failure and decides what to do: rebuild the display, or end the stream if it has been failing for too long.
     */
    capture_e capture_failed(std::string_view reason) {
      BOOST_LOG(warning) << reason << " of display "sv << display_id;
      if (!capture_retry.keep_trying(std::chrono::steady_clock::now())) {
        BOOST_LOG(error) << "The screen capture keeps failing; ending the stream"sv;
        hdr_rejected_display = 0;
        return capture_e::error;
      }
      std::this_thread::sleep_for(capture_retry_delay);
      return capture_e::reinit;
    }

    /**
     * The encoder asked to stop: the stream ended. The next one starts clean: it may try HDR again, and past failures do not count.
     */
    static capture_e capture_ended() {
      hdr_rejected_display = 0;
      capture_retry.reset();
      return capture_e::ok;
    }

    capture_e capture(const push_captured_image_cb_t &push_captured_image_cb, const pull_free_image_cb_t &pull_free_image_cb, bool *cursor) override {
      @autoreleasepool {
        if (!sc_capture) {
          return capture_e::error;
        }
        if (![sc_capture captureVideoWithCursor:*cursor]) {
          return capture_failed("macOS did not start the screen capture"sv);
        }
      }

      // stopCapture returns when no callback can run anymore, so the display can be destroyed after this.
      auto stop_capture = util::fail_guard([this]() {
        [sc_capture stopCapture];
      });

      // The capture went back to SDR by itself. Open the display again as SDR, so the encoder and the client stop using HDR.
      if (hdr_capture && !sc_capture.hdr) {
        BOOST_LOG(warning) << "macOS rejected the HDR capture of display "sv << display_id << ": streaming it in SDR"sv;
        hdr_rejected_display = display_id;
        return capture_e::reinit;
      }

      std::optional<std::chrono::steady_clock::time_point> first_frame;  // When this capture delivered its first frame.
      const auto started = std::chrono::steady_clock::now();

      while (true) {
        @autoreleasepool {
          dispatch_semaphore_wait(sc_capture.frameSignal, dispatch_delay_from_now(capture_poll_step));

          if (vdisplay::active_display() != virtual_id) {
            BOOST_LOG(info) << "The display to stream changed"sv;
            return capture_e::reinit;
          }

          if (sc_capture.streamFailed) {
            return capture_failed("macOS stopped the screen capture"sv);
          }

          if (first_frame) {
            capture_retry.working(*first_frame, std::chrono::steady_clock::now());
          }

          [sc_capture updateCursorVisibility:*cursor];

          CMSampleBufferRef sample_buffer = [sc_capture copyLatestSampleBuffer];
          if (!sample_buffer) {
            if (!first_frame && std::chrono::steady_clock::now() - started > capture_first_frame_timeout) {
              return capture_failed("macOS did not deliver any frame"sv);
            }

            // A still screen gives no frames. Repeat the last image: the encoder may hold an image until the next one arrives, so a longer pause would delay what the user just typed. This also tells the capture that the stream ended.
            std::shared_ptr<img_t> img;
            if (!pull_free_image_cb(img) || !push_captured_image_cb(std::move(img), false)) {
              return capture_ended();
            }
            continue;
          }

          auto release_sample_buffer = util::fail_guard([sample_buffer]() {
            CFRelease(sample_buffer);
          });

          if (!first_frame) {
            first_frame = std::chrono::steady_clock::now();
          }

          std::shared_ptr<img_t> img;
          if (!pull_free_image_cb(img)) {
            return capture_ended();
          }
          if (hdr_capture && !hdr_format_logged) {
            if (auto captured = CMSampleBufferGetImageBuffer(sample_buffer)) {
              BOOST_LOG(info) << "HDR capture delivers "sv << describe_pixel_buffer(captured) << (hdr::is_bt2100_pq(captured) ? "; converted to BT.2100 PQ: no"sv : "; converted to BT.2100 PQ: yes"sv);
              hdr_format_logged = true;
            }
          }
          if (!process_frame(sample_buffer, img.get(), hdr_capture ? &hdr_converter : nullptr)) {
            continue;
          }
          if (!push_captured_image_cb(std::move(img), true)) {
            return capture_ended();
          }
        }
      }
    }

    std::shared_ptr<img_t> alloc_img() override {
      return std::make_shared<av_img_t>();
    }

    std::unique_ptr<avcodec_encode_device_t> make_avcodec_encode_device(pix_fmt_e pix_fmt) override {
      if (pix_fmt == pix_fmt_e::yuv420p) {
        sc_capture.pixelFormat = kCVPixelFormatType_32BGRA;

        return std::make_unique<avcodec_encode_device_t>();
      } else if (pix_fmt == pix_fmt_e::nv12 || pix_fmt == pix_fmt_e::p010) {
        auto device = std::make_unique<nv12_zero_device>();

        device->init(static_cast<void *>(sc_capture), pix_fmt, setResolution, setPixelFormat);

        return device;
      } else {
        BOOST_LOG(error) << "Unsupported Pixel Format."sv;
        return nullptr;
      }
    }

    int dummy_img(img_t *img) override {
      if (!platf::is_screen_capture_allowed()) {
        // Without the screen capture permission macOS delivers no image at all, so the failure is reported here.
        // A non-zero return value indicates failure to the calling function.
        return 1;
      }

      if (!sc_capture) {
        return -1;
      }

      // ScreenCaptureKit only delivers frames when the screen changes, so use a black image instead of waiting for one.
      return make_dummy_img(img, sc_capture.frameWidth, sc_capture.frameHeight, sc_capture.pixelFormat);
    }

    /**
     * A bridge from the pure C++ code of the hwdevice_t class to the pure Objective C code.
     *
     * display --> an opaque pointer to an object of this class
     * width --> the intended capture width
     * height --> the intended capture height
     */
    static void setResolution(void *display, int width, int height) {
      [static_cast<SCCapture *>(display) setFrameWidth:width frameHeight:height];
    }

    static void setPixelFormat(void *display, OSType pixelFormat) {
      static_cast<SCCapture *>(display).pixelFormat = pixelFormat;
    }
  };

  std::shared_ptr<display_t> display(platf::mem_type_e hwdevice_type, const std::string &display_name, const video::config_t &config) {
    if (hwdevice_type != platf::mem_type_e::system && hwdevice_type != platf::mem_type_e::videotoolbox) {
      BOOST_LOG(error) << "Could not initialize display with the given hw device type."sv;
      return nullptr;
    }

    auto display = std::make_shared<av_display_t>();
    display->configured_name = display_name;
    display->framerate = config.framerate;
    display->dynamic_range = config.dynamicRange;

    if (!display->open()) {
      BOOST_LOG(error) << "Video setup failed."sv;
      return nullptr;
    }

    return display;
  }

  std::vector<std::string> display_names(mem_type_e hwdevice_type) {
    __block std::vector<std::string> display_names;

    auto display_array = [SCCapture displayNames];
    // display() picks the virtual display by itself. If its ID were saved as the configured name,
    // removing the virtual display would lose the configured one.
    auto virtual_id = vdisplay::active_display();

    display_names.reserve([display_array count]);
    [display_array enumerateObjectsUsingBlock:^(NSDictionary *_Nonnull obj, NSUInteger idx, BOOL *_Nonnull stop) {
      NSNumber *display_id = obj[@"id"];
      if (virtual_id != 0 && [display_id unsignedIntValue] == virtual_id) {
        return;
      }

      NSString *name = obj[@"name"];
      display_names.emplace_back(name.UTF8String);
    }];

    return display_names;
  }

  /**
   * @brief Returns if GPUs/drivers have changed since the last call to this function.
   * @return `true` if a change has occurred or if it is unknown whether a change occurred.
   */
  bool needs_encoder_reenumeration() {
    // We don't track GPU state, so we will always reenumerate. Fortunately, it is fast on macOS.
    return true;
  }
}  // namespace platf
