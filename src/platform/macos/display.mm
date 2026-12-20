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

    // dispatch_time() takes nanoseconds.
    dispatch_time_t dispatch_delay_from_now(std::chrono::nanoseconds delay) {
      return dispatch_time(DISPATCH_TIME_NOW, delay.count());
    }

    /**
     * @brief Wrap a frame from ScreenCaptureKit into the image object used by the encoder.
     *
     * @param sample_buffer Sample buffer to take. It is retained, not consumed.
     * @param img Image object to populate.
     * @return `true` when the sample buffer contained a usable pixel buffer.
     */
    bool process_frame(CMSampleBufferRef sample_buffer, img_t *img) {
      auto pixel_buffer = CMSampleBufferGetImageBuffer(sample_buffer);
      if (!pixel_buffer) {
        return false;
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

      auto ret = process_frame(sample_buffer, img) ? 0 : 1;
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

      width = sc_capture.frameWidth;
      height = sc_capture.frameHeight;
      // We also need set env_width and env_height for absolute mouse coordinates
      env_width = width;
      env_height = height;
      return true;
    }

    /**
     * Logs a capture failure and decides what to do: rebuild the display, or end the stream if it has been failing for too long.
     */
    capture_e capture_failed(std::string_view reason) {
      BOOST_LOG(warning) << reason << " of display "sv << display_id;
      if (!capture_retry.keep_trying(std::chrono::steady_clock::now())) {
        BOOST_LOG(error) << "The screen capture keeps failing; ending the stream"sv;
        return capture_e::error;
      }
      std::this_thread::sleep_for(capture_retry_delay);
      return capture_e::reinit;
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

      bool got_frame = false;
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

          [sc_capture updateCursorVisibility:*cursor];

          CMSampleBufferRef sample_buffer = [sc_capture copyLatestSampleBuffer];
          if (!sample_buffer) {
            if (!got_frame && std::chrono::steady_clock::now() - started > capture_first_frame_timeout) {
              return capture_failed("macOS did not deliver any frame"sv);
            }

            // A still screen gives no frames. Repeat the last image: the encoder may hold an image until the next one arrives, so a longer pause would delay what the user just typed. This also tells the capture that the stream ended.
            std::shared_ptr<img_t> img;
            if (!pull_free_image_cb(img) || !push_captured_image_cb(std::move(img), false)) {
              return capture_e::ok;
            }
            continue;
          }

          auto release_sample_buffer = util::fail_guard([sample_buffer]() {
            CFRelease(sample_buffer);
          });

          if (!got_frame) {
            got_frame = true;
            capture_retry.reset();
          }

          std::shared_ptr<img_t> img;
          if (!pull_free_image_cb(img)) {
            return capture_e::ok;
          }
          if (!process_frame(sample_buffer, img.get())) {
            continue;
          }
          if (!push_captured_image_cb(std::move(img), true)) {
            return capture_e::ok;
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
