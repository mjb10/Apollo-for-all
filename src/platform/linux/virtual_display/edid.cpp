/**
 * @file src/platform/linux/virtual_display/edid.cpp
 * @brief Implementation of the EDID generator for the Linux virtual display.
 */
#include "edid.h"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace platf::vdisplay::edid {

  namespace {

    // CVT 1.2 Reduced Blanking v2 constants.
    constexpr std::uint32_t rb2_h_front_porch = 8;
    constexpr std::uint32_t rb2_h_sync = 32;
    constexpr std::uint32_t rb2_h_back_porch = 40;
    constexpr std::uint32_t rb2_h_blank = rb2_h_front_porch + rb2_h_sync + rb2_h_back_porch;  // 80
    constexpr std::uint32_t rb2_v_sync = 8;
    constexpr std::uint32_t rb2_v_back_porch = 6;
    constexpr std::uint32_t rb2_v_min_front_porch = 1;
    constexpr std::uint32_t rb2_min_vbi_lines = rb2_v_sync + rb2_v_back_porch + rb2_v_min_front_porch;  // 15
    constexpr double rb2_min_v_blank_us = 460.0;

    // EDID Detailed Timing Descriptor limits.
    constexpr std::uint32_t dtd_max_pixel_clock_khz = 655350;  // 65535 units of 10 kHz
    constexpr std::uint32_t dtd_max_active = 4095;
    constexpr std::uint32_t min_refresh_hz = 24;
    constexpr std::uint32_t min_width_height = 64;
    constexpr std::uint32_t min_refresh_millihz = 1000;

    // Display Range Limits: a value above 255 uses the 1.4 offset flag and stores value - 255.
    constexpr std::uint32_t range_max_value = 510;

    constexpr std::size_t block_size = 128;

    // Byte offsets inside the 128-byte base block.
    constexpr std::size_t dtd_offset = 54;
    constexpr std::size_t range_offset = 72;
    constexpr std::size_t monitor_name_offset = 90;
    constexpr std::size_t serial_string_offset = 108;

    /**
     * @brief Fill an 18-byte text descriptor (tag 0xFC or 0xFF) with at most 13 characters.
     */
    void fill_text_descriptor(std::uint8_t *desc, std::uint8_t tag, const std::string &text) {
      desc[0] = 0x00;
      desc[1] = 0x00;
      desc[2] = 0x00;
      desc[3] = tag;
      desc[4] = 0x00;

      const std::size_t count = std::min<std::size_t>(text.size(), 13);
      for (std::size_t i = 0; i < count; ++i) {
        desc[5 + i] = static_cast<std::uint8_t>(text[i]);
      }

      std::size_t pos = count;
      if (pos < 13) {
        desc[5 + pos] = 0x0A;
        ++pos;
      }
      while (pos < 13) {
        desc[5 + pos] = 0x20;
        ++pos;
      }
    }
  }  // namespace

  timing_t cvt_rb2(std::uint32_t width, std::uint32_t height, std::uint32_t refresh_millihz) {
    const double rate = refresh_millihz / 1000.0;

    const double h_period_est_us = ((1000000.0 / rate) - rb2_min_v_blank_us) / height;
    const auto vbi_lines = static_cast<std::uint32_t>(std::floor(rb2_min_v_blank_us / h_period_est_us)) + 1;
    const std::uint32_t act_vbi_lines = std::max(vbi_lines, rb2_min_vbi_lines);

    const std::uint32_t h_total = width + rb2_h_blank;
    const std::uint32_t v_total = height + act_vbi_lines;

    const double pixel_freq_mhz =
      0.001 * std::floor((rate * v_total * h_total / 1000000.0) / 0.001);
    // EDID stores the pixel clock in units of 10 kHz, so round to that grid.
    const auto pixel_clock_khz =
      static_cast<std::uint32_t>(std::round(pixel_freq_mhz * 1000.0 / 10.0)) * 10;

    timing_t timing {};
    timing.pixel_clock_khz = pixel_clock_khz;
    timing.h_active = static_cast<std::uint16_t>(width);
    timing.h_front_porch = static_cast<std::uint16_t>(rb2_h_front_porch);
    timing.h_sync = static_cast<std::uint16_t>(rb2_h_sync);
    timing.h_back_porch = static_cast<std::uint16_t>(rb2_h_back_porch);
    timing.v_active = static_cast<std::uint16_t>(height);
    timing.v_front_porch = static_cast<std::uint16_t>(act_vbi_lines - rb2_v_sync - rb2_v_back_porch);
    timing.v_sync = static_cast<std::uint16_t>(rb2_v_sync);
    timing.v_back_porch = static_cast<std::uint16_t>(rb2_v_back_porch);
    timing.h_sync_positive = true;
    timing.v_sync_positive = false;
    timing.refresh_millihz = static_cast<std::uint32_t>(
      std::round(pixel_clock_khz * 1000000.0 / (static_cast<double>(h_total) * v_total)));
    return timing;
  }

  std::vector<std::uint8_t> generate(const params_t &params) {
    if (params.width < min_width_height || params.width > dtd_max_active ||
        params.height < min_width_height || params.height > dtd_max_active ||
        params.refresh_millihz < min_refresh_millihz) {
      return {};
    }

    timing_t mode = cvt_rb2(params.width, params.height, params.refresh_millihz);
    if (mode.pixel_clock_khz > dtd_max_pixel_clock_khz) {
      // Lower the refresh one Hz at a time. The exact requested rate was already tried above,
      // so for an integer rate start one Hz below it.
      bool fitted = false;
      std::uint32_t hz = params.refresh_millihz / 1000;
      if (hz * 1000 == params.refresh_millihz) {
        --hz;
      }
      for (; hz >= min_refresh_hz; --hz) {
        mode = cvt_rb2(params.width, params.height, hz * 1000);
        if (mode.pixel_clock_khz <= dtd_max_pixel_clock_khz) {
          fitted = true;
          break;
        }
      }
      if (!fitted) {
        return {};
      }
    }

    std::vector<std::uint8_t> edid(block_size, 0x00);

    // Header and vendor/product identification.
    edid[0] = 0x00;
    for (std::size_t i = 1; i <= 6; ++i) {
      edid[i] = 0xFF;
    }
    edid[7] = 0x00;
    edid[8] = 0x31;  // "LNX": L=12, N=14, X=24 packed as 5-bit letters, big-endian
    edid[9] = 0xD8;
    edid[10] = 0x01;  // product code 0xA901, little-endian
    edid[11] = 0xA9;

    const std::uint32_t serial = fnv1a_32(params.client_uid);
    for (std::size_t i = 0; i < 4; ++i) {
      edid[12 + i] = static_cast<std::uint8_t>((serial >> (8 * i)) & 0xFF);
    }

    edid[16] = 1;    // week
    edid[17] = 35;   // year 2025 - 1990
    edid[18] = 1;    // EDID version
    edid[19] = 4;    // EDID revision
    edid[20] = 0xA0;  // digital, 8 bits per color, undefined interface
    edid[21] = 0;    // no physical size
    edid[22] = 0;
    edid[23] = 120;  // gamma 2.2
    edid[24] = 0x06;  // sRGB default, preferred timing is native, RGB 4:4:4

    const std::uint8_t chromaticity[10] = {0xEE, 0x91, 0xA3, 0x54, 0x4C, 0x99, 0x26, 0x0F, 0x50, 0x54};
    std::copy(std::begin(chromaticity), std::end(chromaticity), edid.begin() + 25);

    // 35-37: no established timings. 38-53: standard timings unused.
    for (std::size_t i = 38; i <= 53; ++i) {
      edid[i] = 0x01;
    }

    // Descriptor 1: Detailed Timing Descriptor for the preferred mode.
    {
      const std::uint32_t h_active = mode.h_active;
      const std::uint32_t h_blank_total = mode.h_front_porch + mode.h_sync + mode.h_back_porch;
      const std::uint32_t v_active = mode.v_active;
      const std::uint32_t v_blank_total = mode.v_front_porch + mode.v_sync + mode.v_back_porch;
      const std::uint32_t hfp = mode.h_front_porch;
      const std::uint32_t hsync = mode.h_sync;
      const std::uint32_t vfp = mode.v_front_porch;
      const std::uint32_t vsync = mode.v_sync;
      const std::uint32_t clk_10khz = mode.pixel_clock_khz / 10;

      std::uint8_t *d = &edid[dtd_offset];
      d[0] = static_cast<std::uint8_t>(clk_10khz & 0xFF);
      d[1] = static_cast<std::uint8_t>((clk_10khz >> 8) & 0xFF);
      d[2] = static_cast<std::uint8_t>(h_active & 0xFF);
      d[3] = static_cast<std::uint8_t>(h_blank_total & 0xFF);
      d[4] = static_cast<std::uint8_t>((((h_active >> 8) & 0xF) << 4) | ((h_blank_total >> 8) & 0xF));
      d[5] = static_cast<std::uint8_t>(v_active & 0xFF);
      d[6] = static_cast<std::uint8_t>(v_blank_total & 0xFF);
      d[7] = static_cast<std::uint8_t>((((v_active >> 8) & 0xF) << 4) | ((v_blank_total >> 8) & 0xF));
      d[8] = static_cast<std::uint8_t>(hfp & 0xFF);
      d[9] = static_cast<std::uint8_t>(hsync & 0xFF);
      d[10] = static_cast<std::uint8_t>(((vfp & 0xF) << 4) | (vsync & 0xF));
      d[11] = static_cast<std::uint8_t>((((hfp >> 8) & 3) << 6) | (((hsync >> 8) & 3) << 4) |
                                        (((vfp >> 4) & 3) << 2) | ((vsync >> 4) & 3));
      d[12] = 0;  // image size
      d[13] = 0;
      d[14] = 0;
      d[15] = 0;  // borders
      d[16] = 0;
      d[17] = static_cast<std::uint8_t>(0x18 | (mode.v_sync_positive ? 0x04 : 0x00) |
                                        (mode.h_sync_positive ? 0x02 : 0x00));
    }

    // Descriptor 2: Display Range Limits, wide enough for the preferred mode.
    {
      const std::uint32_t refresh_hz_ceil = (mode.refresh_millihz + 999) / 1000;
      const std::uint32_t min_v = std::min<std::uint32_t>(min_refresh_hz, mode.refresh_millihz / 1000);
      const std::uint32_t max_v = std::max<std::uint32_t>(60, refresh_hz_ceil);
      const std::uint32_t min_h = 1;
      const std::uint32_t h_total = mode.h_total();
      const std::uint32_t max_h = (mode.pixel_clock_khz + h_total - 1) / h_total;  // kHz, rounded up
      const std::uint32_t max_pclk = std::min<std::uint32_t>(255, (mode.pixel_clock_khz + 9999) / 10000);  // 10 MHz

      std::uint8_t flags = 0x00;
      auto encode = [&flags](std::uint32_t value, std::uint8_t offset_bit) -> std::uint8_t {
        value = std::min<std::uint32_t>(value, range_max_value);
        if (value > 255) {
          flags |= offset_bit;
          return static_cast<std::uint8_t>(value - 255);
        }
        return static_cast<std::uint8_t>(value);
      };
      const std::uint8_t min_v_byte = encode(min_v, 0x01);
      const std::uint8_t max_v_byte = encode(max_v, 0x02);
      const std::uint8_t min_h_byte = encode(min_h, 0x04);
      const std::uint8_t max_h_byte = encode(max_h, 0x08);

      std::uint8_t *d = &edid[range_offset];
      d[0] = 0x00;
      d[1] = 0x00;
      d[2] = 0x00;
      d[3] = 0xFD;
      d[4] = flags;
      d[5] = min_v_byte;
      d[6] = max_v_byte;
      d[7] = min_h_byte;
      d[8] = max_h_byte;
      d[9] = static_cast<std::uint8_t>(max_pclk);
      d[10] = 0x01;
      d[11] = 0x0A;
      for (std::size_t i = 12; i < 18; ++i) {
        d[i] = 0x20;
      }
    }

    // Descriptor 3: Monitor Name (only printable ASCII, at most 13 characters).
    {
      std::string name;
      for (const char c : params.monitor_name) {
        if (c >= 0x20 && c <= 0x7E) {
          name.push_back(c);
        }
        if (name.size() == 13) {
          break;
        }
      }
      if (name.empty()) {
        name = "Apollo";
      }
      fill_text_descriptor(&edid[monitor_name_offset], 0xFC, name);
    }

    // Descriptor 4: Display Product Serial Number, "AP" + 8 uppercase hex digits.
    {
      static constexpr char hex_upper[] = "0123456789ABCDEF";
      std::string serial_text = "AP";
      for (int nibble = 7; nibble >= 0; --nibble) {
        serial_text.push_back(hex_upper[(serial >> (4 * nibble)) & 0xF]);
      }
      fill_text_descriptor(&edid[serial_string_offset], 0xFF, serial_text);
    }

    edid[126] = 0x00;  // no extension blocks

    std::uint32_t sum = 0;
    for (std::size_t i = 0; i < block_size - 1; ++i) {
      sum += edid[i];
    }
    edid[block_size - 1] = static_cast<std::uint8_t>((256 - (sum % 256)) % 256);

    return edid;
  }

  std::string to_hex(const std::vector<std::uint8_t> &bytes) {
    static constexpr char digits[] = "0123456789abcdef";
    std::string out;
    out.reserve(bytes.size() * 2);
    for (const std::uint8_t b : bytes) {
      out.push_back(digits[b >> 4]);
      out.push_back(digits[b & 0xF]);
    }
    return out;
  }

  bool checksum_ok(const std::vector<std::uint8_t> &bytes) {
    if (bytes.empty() || bytes.size() % block_size != 0) {
      return false;
    }
    for (std::size_t block = 0; block < bytes.size(); block += block_size) {
      std::uint32_t sum = 0;
      for (std::size_t i = 0; i < block_size; ++i) {
        sum += bytes[block + i];
      }
      if (sum % 256 != 0) {
        return false;
      }
    }
    return true;
  }

  std::uint32_t fnv1a_32(const std::string &text) {
    std::uint32_t hash = 2166136261u;
    for (const char c : text) {
      hash ^= static_cast<std::uint8_t>(c);
      hash *= 16777619u;
    }
    return hash;
  }

}  // namespace platf::vdisplay::edid
