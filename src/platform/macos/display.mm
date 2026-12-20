/**
 * @file src/platform/macos/display.mm
 * @brief Definitions for display capture on macOS.
 */
// local includes
#include "src/config.h"
#include "src/logging.h"
#include "src/platform/common.h"
#include "src/platform/macos/av_img_t.h"
#include "src/platform/macos/av_video.h"
#include "src/platform/macos/misc.h"
#include "src/platform/macos/nv12_zero_device.h"
#include "src/platform/macos/power.h"
#include "src/platform/macos/virtual_display/virtual_display.h"

// standard includes
#include <atomic>
#include <chrono>
#include <cstdint>
#include <memory>
#include <mutex>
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
    // Time limits, so a macOS capture that never delivers an image cannot hang Apollo.
    constexpr auto dummy_img_total_timeout = 3s;      // all attempts of dummy_img(), encoder probe
    constexpr auto dummy_img_stream_timeout = 8s;     // all attempts of dummy_img(), while streaming
    constexpr auto dummy_img_attempt_timeout = 1s;    // one attempt of dummy_img()
    constexpr auto dummy_img_poll_step = 20ms;        // wait step inside one attempt
    constexpr auto dummy_img_retry_delay = 100ms;     // pause between attempts
    constexpr auto capture_poll_step = 100ms;         // wait step inside capture()
    constexpr auto capture_first_frame_timeout = 3s;  // no frame after this long: reinit
    constexpr auto display_wake_timeout = 3s;         // a sleeping display is woken up this long
    constexpr auto display_wake_poll_step = 50ms;     // check the sleep state this often while waking

    // dispatch_time() takes nanoseconds.
    dispatch_time_t dispatch_delay_from_now(std::chrono::nanoseconds delay) {
      return dispatch_time(DISPATCH_TIME_NOW, delay.count());
    }
  }  // namespace

  struct av_display_t: public display_t {
    AVVideo *av_capture {};
    CGDirectDisplayID display_id {};
    // Virtual display active when this capture was opened; 0 if there is none.
    std::uint32_t virtual_id {};
    // Display name from the configuration, and the framerate, kept so open() can run again.
    std::string configured_name;
    int framerate {};
    // Set once an encode device points at av_capture. From then on av_capture cannot be replaced.
    bool device_created {false};
    // Serializes the frame callback with the empty-image push in capture().
    std::mutex callback_mutex;
    // Set by the frame callback when a real frame arrives.
    std::atomic<bool> got_frame {false};
    // Number of real frames received; capture() compares it to know whether the screen moves.
    std::atomic<std::uint32_t> frames {0};

    ~av_display_t() override {
      [av_capture release];
    }

    /**
     * Opens the display to stream: the virtual one if it is active, else the configured one, else the main one.
     * dummy_img() calls it again while no encode device exists yet, so the stream can follow a display change.
     * @return false if the display could not be opened.
     */
    bool open() {
      // Decide now whether a virtual display is needed. Does nothing unless a stream is running.
      vdisplay::refresh();
      // Read after refresh(): the virtual display is only published once it can be captured.
      virtual_id = vdisplay::active_display();

      // Default to main display
      display_id = CGMainDisplayID();
      if (virtual_id != 0) {
        display_id = virtual_id;
      }

      // Print all displays available with it's name and id
      auto display_array = [AVVideo displayNames];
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

      if (av_capture) {
        [av_capture release];
        av_capture = nil;
      }
      av_capture = [[AVVideo alloc] initWithDisplay:display_id frameRate:framerate];
      if (!av_capture) {
        return false;
      }

      width = av_capture.frameWidth;
      height = av_capture.frameHeight;
      // We also need set env_width and env_height for absolute mouse coordinates
      env_width = width;
      env_height = height;
      return true;
    }

    capture_e capture(const push_captured_image_cb_t &push_captured_image_cb, const pull_free_image_cb_t &pull_free_image_cb, bool *cursor) override {
      if (!av_capture) {
        return capture_e::error;
      }

      got_frame = false;
      frames = 0;
      std::uint32_t last_frames = 0;
      auto started = std::chrono::steady_clock::now();

      auto signal = [av_capture capture:^(CMSampleBufferRef sampleBuffer) {
        std::lock_guard lock {callback_mutex};
        got_frame = true;
        ++frames;

        auto new_sample_buffer = std::make_shared<av_sample_buf_t>(sampleBuffer);
        auto new_pixel_buffer = std::make_shared<av_pixel_buf_t>(new_sample_buffer->buf);

        std::shared_ptr<img_t> img_out;
        if (!pull_free_image_cb(img_out)) {
          // got interrupt signal
          // returning false here stops capture backend
          return false;
        }
        auto av_img = std::static_pointer_cast<av_img_t>(img_out);

        auto old_data_retainer = std::make_shared<temp_retain_av_img_t>(
          av_img->sample_buffer,
          av_img->pixel_buffer,
          img_out->data
        );

        av_img->sample_buffer = new_sample_buffer;
        av_img->pixel_buffer = new_pixel_buffer;
        img_out->data = new_pixel_buffer->data();

        img_out->width = (int) CVPixelBufferGetWidth(new_pixel_buffer->buf);
        img_out->height = (int) CVPixelBufferGetHeight(new_pixel_buffer->buf);
        img_out->row_pitch = (int) CVPixelBufferGetBytesPerRow(new_pixel_buffer->buf);
        img_out->pixel_pitch = img_out->row_pitch / img_out->width;

        old_data_retainer = nullptr;

        if (!push_captured_image_cb(std::move(img_out), true)) {
          // got interrupt signal
          // returning false here stops capture backend
          return false;
        }

        return true;
      }];

      if (!signal) {
        return capture_e::error;
      }

      while (dispatch_semaphore_wait(signal, dispatch_delay_from_now(capture_poll_step)) != 0) {
        if (vdisplay::active_display() != virtual_id) {
          BOOST_LOG(info) << "The display to stream changed"sv;
          [av_capture cancelCapture:signal];
          return capture_e::reinit;
        }

        if (av_capture.failed) {
          BOOST_LOG(warning) << "The macOS capture session failed"sv;
          [av_capture cancelCapture:signal];
          return capture_e::reinit;
        }

        if (!got_frame && std::chrono::steady_clock::now() - started > capture_first_frame_timeout) {
          BOOST_LOG(warning) << "macOS did not deliver any frame"sv;
          [av_capture cancelCapture:signal];
          return capture_e::reinit;
        }

        // Frames still arriving: nothing to do this round.
        auto frames_now = frames.load();
        bool frames_moved = frames_now != last_frames;
        last_frames = frames_now;
        if (frames_moved) {
          continue;
        }

        // An idle screen may give no frames, so the stream would never learn that it ended.
        // Push the last real image again, without a new frame; if the consumer stops, cancel the capture.
        bool keep_going;
        {
          std::lock_guard lock {callback_mutex};
          std::shared_ptr<img_t> img;
          keep_going = pull_free_image_cb(img) && push_captured_image_cb(std::move(img), false);
        }

        if (!keep_going) {
          [av_capture cancelCapture:signal];
          return capture_e::ok;
        }
      }

      return capture_e::ok;
    }

    std::shared_ptr<img_t> alloc_img() override {
      return std::make_shared<av_img_t>();
    }

    std::unique_ptr<avcodec_encode_device_t> make_avcodec_encode_device(pix_fmt_e pix_fmt) override {
      if (pix_fmt == pix_fmt_e::yuv420p) {
        av_capture.pixelFormat = kCVPixelFormatType_32BGRA;
        device_created = true;

        return std::make_unique<avcodec_encode_device_t>();
      } else if (pix_fmt == pix_fmt_e::nv12 || pix_fmt == pix_fmt_e::p010) {
        auto device = std::make_unique<nv12_zero_device>();

        device->init(static_cast<void *>(av_capture), pix_fmt, setResolution, setPixelFormat);
        device_created = true;

        return device;
      } else {
        BOOST_LOG(error) << "Unsupported Pixel Format."sv;
        return nullptr;
      }
    }

    int dummy_img(img_t *img) override {
      if (!platf::is_screen_capture_allowed()) {
        // If we don't have the screen capture permission, this function will hang
        // indefinitely without doing anything useful. Exit instead to avoid this.
        // A non-zero return value indicates failure to the calling function.
        return 1;
      }

      // While no encode device uses av_capture, it may be replaced; then the stream may wait longer.
      const auto total_limit = device_created ? dummy_img_total_timeout : dummy_img_stream_timeout;
      auto started = std::chrono::steady_clock::now();
      int attempts = 0;
      while (true) {
        ++attempts;

        if (av_capture) {
          auto signal = [av_capture capture:^(CMSampleBufferRef sampleBuffer) {
            auto new_sample_buffer = std::make_shared<av_sample_buf_t>(sampleBuffer);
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
            img->row_pitch = (int) CVPixelBufferGetBytesPerRow(new_pixel_buffer->buf);
            img->pixel_pitch = img->row_pitch / img->width;

            old_data_retainer = nullptr;

            // returning false here stops capture backend
            return false;
          }];

          if (signal) {
            auto attempt_started = std::chrono::steady_clock::now();
            bool delivered = false;
            while (!av_capture.failed) {
              if (dispatch_semaphore_wait(signal, dispatch_delay_from_now(dummy_img_poll_step)) == 0) {
                delivered = true;
                break;
              }
              if (std::chrono::steady_clock::now() - attempt_started >= dummy_img_attempt_timeout) {
                break;
              }
              // Until an encode device uses this display, a virtual display change means a new one is needed.
              if (!device_created && vdisplay::active_display() != virtual_id) {
                break;
              }
            }

            if (delivered) {
              if (attempts > 1) {
                BOOST_LOG(info) << "macOS delivered the image of display "sv << display_id << " on attempt "sv << attempts;
              }
              return 0;
            }

            [av_capture cancelCapture:signal];
          }
        }

        if (std::chrono::steady_clock::now() - started >= total_limit) {
          break;
        }
        std::this_thread::sleep_for(dummy_img_retry_delay);

        // Nothing is using av_capture yet, so it can be reopened on the display that is active now.
        // A failed open counts as one more failed attempt.
        if (!device_created && !open()) {
          BOOST_LOG(warning) << "Could not reopen the display to stream"sv;
        }
      }

      BOOST_LOG(error) << "macOS did not deliver any image of display "sv << display_id << " after "sv << attempts << " attempt(s)"sv;
      return -1;
    }

    /**
     * A bridge from the pure C++ code of the hwdevice_t class to the pure Objective C code.
     *
     * display --> an opaque pointer to an object of this class
     * width --> the intended capture width
     * height --> the intended capture height
     */
    static void setResolution(void *display, int width, int height) {
      [static_cast<AVVideo *>(display) setFrameWidth:width frameHeight:height];
    }

    static void setPixelFormat(void *display, OSType pixelFormat) {
      static_cast<AVVideo *>(display).pixelFormat = pixelFormat;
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

    auto display_array = [AVVideo displayNames];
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
