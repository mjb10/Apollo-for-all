/**
 * @file src/platform/linux/virtual_display/edid.h
 * @brief EDID generator for the Linux virtual display.
 *
 * Pure C++ (standard library only): no Boost, no logging, no I/O.
 * The generated EDID describes a monitor whose preferred mode is exactly the
 * resolution/refresh rate requested by the streaming client, as long as its pixel
 * clock fits in a detailed timing (dtd_max_pixel_clock_khz). Above that limit the
 * refresh rate is lowered until it fits (for example 3840x2160 at 120 Hz).
 */
#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace platf::vdisplay::edid {

  /**
   * @brief Highest pixel clock a detailed timing descriptor can carry: 65535 units of 10 kHz.
   */
  constexpr std::uint32_t dtd_max_pixel_clock_khz = 655350;

  /**
   * @brief One video timing, as stored in an EDID Detailed Timing Descriptor.
   */
  struct timing_t {
    std::uint32_t pixel_clock_khz;  ///< Pixel clock in kHz (EDID stores it in units of 10 kHz).
    std::uint16_t h_active;
    std::uint16_t h_front_porch;
    std::uint16_t h_sync;
    std::uint16_t h_back_porch;
    std::uint16_t v_active;
    std::uint16_t v_front_porch;
    std::uint16_t v_sync;
    std::uint16_t v_back_porch;
    bool h_sync_positive;
    bool v_sync_positive;
    std::uint32_t refresh_millihz;  ///< Refresh rate actually produced by this timing, in mHz.

    std::uint32_t h_total() const {
      return h_active + h_front_porch + h_sync + h_back_porch;
    }

    std::uint32_t v_total() const {
      return v_active + v_front_porch + v_sync + v_back_porch;
    }
  };

  /**
   * @brief Compute a VESA CVT 1.2 "Reduced Blanking v2" timing.
   * @param width Horizontal active pixels (>= 64).
   * @param height Vertical active lines (>= 64).
   * @param refresh_millihz Target refresh rate in mHz (e.g. 59940 or 60000 or 120000).
   * @return The timing. The pixel clock is rounded to 10 kHz (EDID resolution) and
   *         `refresh_millihz` is recomputed from the rounded clock.
   */
  timing_t cvt_rb2(std::uint32_t width, std::uint32_t height, std::uint32_t refresh_millihz);

  /**
   * @brief Parameters for generate().
   */
  struct params_t {
    std::uint32_t width;  ///< Horizontal resolution requested by the client.
    std::uint32_t height;  ///< Vertical resolution requested by the client.
    std::uint32_t refresh_millihz;  ///< Refresh rate requested by the client, in mHz.
    std::string monitor_name;  ///< Shown by the desktop. Only the first 13 printable ASCII chars are used.
    std::string client_uid;  ///< Stable client identity. Hashed into the EDID serial number and serial string,
                             ///< so each client always gets "the same monitor" and the desktop remembers its layout.
  };

  /**
   * @brief Build an EDID 1.4 base block (128 bytes) for the requested mode.
   *
   * - Manufacturer ID "LNX", product code 0xA901, week 1, year 2025.
   * - Digital input, 8 bits per color, DisplayPort/undefined interface, no physical size (0x0 cm).
   * - Descriptor 1: Detailed Timing Descriptor with cvt_rb2(width, height, refresh) = preferred mode.
   * - Descriptor 2: Display Range Limits (0xFD) wide enough for the preferred mode.
   * - Descriptor 3: Monitor Name (0xFC).
   * - Descriptor 4: Display Product Serial Number string (0xFF), derived from client_uid.
   * - No established timings, standard timings unused (0x01 0x01), 0 extension blocks, valid checksum.
   *
   * If the mode does not fit in a DTD (h/v active > 4095, or pixel clock > 655.35 MHz)
   * the refresh rate is lowered (in steps of 1 Hz, never below 24 Hz) until it fits.
   *
   * @return The EDID bytes (128), or an empty vector if width/height are out of range
   *         (< 64 or > 4095) or refresh_millihz < 1000.
   */
  std::vector<std::uint8_t> generate(const params_t &params);

  /**
   * @brief Lowercase hex string of the bytes, no separators (256 chars for 128 bytes).
   */
  std::string to_hex(const std::vector<std::uint8_t> &bytes);

  /**
   * @brief Check the checksum of every 128-byte block.
   */
  bool checksum_ok(const std::vector<std::uint8_t> &bytes);

  /**
   * @brief 32-bit FNV-1a hash, used to derive the serial number from client_uid.
   */
  std::uint32_t fnv1a_32(const std::string &text);

}  // namespace platf::vdisplay::edid
