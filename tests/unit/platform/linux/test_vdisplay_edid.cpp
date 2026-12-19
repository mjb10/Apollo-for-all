/**
 * @file tests/unit/platform/linux/test_vdisplay_edid.cpp
 * @brief Test src/platform/linux/virtual_display/edid.*.
 */
#ifdef __linux__

  #include "../../../tests_common.h"

  #include <src/platform/linux/virtual_display/edid.h>

  #include <string>
  #include <vector>

  using namespace platf::vdisplay::edid;

  namespace {

    params_t make_params(std::uint32_t width, std::uint32_t height, std::uint32_t refresh_millihz, const std::string &uid = "client-a") {
      params_t params {};
      params.width = width;
      params.height = height;
      params.refresh_millihz = refresh_millihz;
      params.monitor_name = "Apollo Virtual Display";
      params.client_uid = uid;
      return params;
    }

    /// Pixel clock of the first DTD, in kHz (EDID stores 10 kHz units).
    std::uint32_t dtd_pixel_clock_khz(const std::vector<std::uint8_t> &edid) {
      return (edid[54] | (edid[55] << 8)) * 10u;
    }

    std::vector<std::uint8_t> slice(const std::vector<std::uint8_t> &v, std::size_t from, std::size_t to) {
      return std::vector<std::uint8_t>(v.begin() + from, v.begin() + to);
    }

  }  // namespace

  TEST(VdisplayEdidCvt, Reference1080p60) {
    const auto t = cvt_rb2(1920, 1080, 60000);
    EXPECT_EQ(t.h_total(), 2000u);
    EXPECT_EQ(t.v_total(), 1111u);
    EXPECT_EQ(t.v_front_porch, 17);
    EXPECT_EQ(t.v_sync, 8);
    EXPECT_EQ(t.v_back_porch, 6);
    EXPECT_EQ(t.h_front_porch, 8);
    EXPECT_EQ(t.h_sync, 32);
    EXPECT_EQ(t.h_back_porch, 40);
    EXPECT_EQ(t.pixel_clock_khz, 133320u);
    EXPECT_EQ(t.refresh_millihz, 60000u);
    EXPECT_TRUE(t.h_sync_positive);
    EXPECT_FALSE(t.v_sync_positive);
  }

  TEST(VdisplayEdidCvt, Reference4k60) {
    const auto t = cvt_rb2(3840, 2160, 60000);
    EXPECT_EQ(t.h_total(), 3920u);
    EXPECT_EQ(t.v_total(), 2222u);
    EXPECT_EQ(t.pixel_clock_khz % 10, 0u);
    EXPECT_NEAR(t.pixel_clock_khz / 1000.0, 522.6, 0.1);
  }

  TEST(VdisplayEdidGenerate, HeaderBytes) {
    const auto edid = generate(make_params(1920, 1080, 60000));
    ASSERT_EQ(edid.size(), 128u);

    const std::vector<std::uint8_t> header {0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00};
    EXPECT_EQ(slice(edid, 0, 8), header);
    EXPECT_EQ(edid[8], 0x31);
    EXPECT_EQ(edid[9], 0xD8);
    EXPECT_EQ(edid[10], 0x01);
    EXPECT_EQ(edid[11], 0xA9);
    EXPECT_EQ(edid[16], 1);
    EXPECT_EQ(edid[17], 35);
    EXPECT_EQ(edid[18], 1);
    EXPECT_EQ(edid[19], 4);
    EXPECT_EQ(edid[20], 0xA0);
    EXPECT_EQ(edid[23], 120);
    EXPECT_EQ(edid[24], 0x06);
    EXPECT_EQ(edid[126], 0x00);
    EXPECT_EQ(dtd_pixel_clock_khz(edid), 133320u);
    EXPECT_EQ(edid[72 + 3], 0xFD);
    EXPECT_EQ(edid[90 + 3], 0xFC);
    EXPECT_EQ(edid[108 + 3], 0xFF);
  }

  TEST(VdisplayEdidGenerate, Dtd1080p60Bytes) {
    const auto edid = generate(make_params(1920, 1080, 60000));
    ASSERT_EQ(edid.size(), 128u);
    EXPECT_EQ(edid[56], 0x80);  // h_active 1920 = 0x780, low byte
    EXPECT_EQ(edid[57], 0x50);  // h_blank 80
    EXPECT_EQ(edid[58], 0x70);  // (1920 >> 8) << 4 | (80 >> 8)
    EXPECT_EQ(edid[59], 0x38);  // v_active 1080 = 0x438, low byte
    EXPECT_EQ(edid[60], 0x1F);  // v_blank 31 = 0x1F (V total 1111)
    EXPECT_EQ(edid[61], 0x40);
  }

  TEST(VdisplayEdidGenerate, ChecksumIsValid) {
    EXPECT_TRUE(checksum_ok(generate(make_params(1920, 1080, 60000))));
    EXPECT_TRUE(checksum_ok(generate(make_params(3840, 2160, 60000))));
  }

  TEST(VdisplayEdidGenerate, Mode4kDtdHighNibble) {
    const auto edid = generate(make_params(3840, 2160, 60000));
    ASSERT_EQ(edid.size(), 128u);
    EXPECT_EQ(edid[56], 0x00);  // h_active 3840 = 0xF00, low byte
    EXPECT_EQ(edid[58], 0xF0);  // high nibble of h_active
    EXPECT_TRUE(checksum_ok(edid));
  }

  TEST(VdisplayEdidGenerate, MonitorNameTruncatedTo13Chars) {
    auto params = make_params(1920, 1080, 60000);
    params.monitor_name = "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
    const auto edid = generate(params);
    ASSERT_EQ(edid.size(), 128u);
    const std::vector<std::uint8_t> expected {'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M'};
    EXPECT_EQ(slice(edid, 95, 108), expected);
    EXPECT_TRUE(checksum_ok(edid));
  }

  TEST(VdisplayEdidGenerate, EmptyNameFallsBackToApollo) {
    auto params = make_params(1920, 1080, 60000);
    params.monitor_name = "";
    const auto edid = generate(params);
    const std::vector<std::uint8_t> expected {'A', 'p', 'o', 'l', 'l', 'o', 0x0A};
    EXPECT_EQ(slice(edid, 95, 102), expected);
    EXPECT_EQ(edid[102], 0x20);
  }

  TEST(VdisplayEdidGenerate, SerialFromClientUid) {
    const auto a1 = generate(make_params(1920, 1080, 60000, "uid-1"));
    const auto a2 = generate(make_params(1920, 1080, 60000, "uid-1"));
    const auto b = generate(make_params(1920, 1080, 60000, "uid-2"));
    ASSERT_EQ(a1.size(), 128u);
    ASSERT_EQ(b.size(), 128u);
    EXPECT_EQ(slice(a1, 12, 16), slice(a2, 12, 16));
    EXPECT_NE(slice(a1, 12, 16), slice(b, 12, 16));
    EXPECT_EQ(slice(a1, 108, 126), slice(a2, 108, 126));
    EXPECT_NE(slice(a1, 108, 126), slice(b, 108, 126));
  }

  TEST(VdisplayEdidGenerate, InvalidSizesReturnEmpty) {
    EXPECT_TRUE(generate(make_params(63, 1080, 60000)).empty());
    EXPECT_TRUE(generate(make_params(1920, 63, 60000)).empty());
    EXPECT_TRUE(generate(make_params(4096, 1080, 60000)).empty());
    EXPECT_TRUE(generate(make_params(1920, 4096, 60000)).empty());
    EXPECT_TRUE(generate(make_params(1920, 1080, 999)).empty());
  }

  TEST(VdisplayEdidGenerate, HighClockModeLowersRefresh) {
    // 4095x4095 at 120 Hz needs well over 655.35 MHz, so the refresh must be lowered.
    const auto edid = generate(make_params(4095, 4095, 120000));
    ASSERT_EQ(edid.size(), 128u);
    EXPECT_TRUE(checksum_ok(edid));
    EXPECT_LE(dtd_pixel_clock_khz(edid), 655350u);
    // Precondition: without lowering, this mode would not fit in a DTD.
    EXPECT_GT(cvt_rb2(4095, 4095, 120000).pixel_clock_khz, 655350u);  // raw mode exceeds the EDID DTD limit
  }

  TEST(VdisplayEdidHelpers, ToHexLength256Lowercase) {
    const auto hex = to_hex(generate(make_params(1920, 1080, 60000)));
    EXPECT_EQ(hex.size(), 256u);
    EXPECT_EQ(hex.substr(0, 16), "00ffffffffffff00");
    EXPECT_EQ(hex.find_first_of("ABCDEF"), std::string::npos);
  }

  TEST(VdisplayEdidHelpers, ChecksumRejectsBadInput) {
    EXPECT_FALSE(checksum_ok({}));
    EXPECT_FALSE(checksum_ok(std::vector<std::uint8_t>(100, 0)));
    EXPECT_FALSE(checksum_ok(std::vector<std::uint8_t>(128, 0x01)));
  }

  TEST(VdisplayEdidHelpers, Fnv1aKnownValues) {
    EXPECT_EQ(fnv1a_32(""), 2166136261u);
    EXPECT_EQ(fnv1a_32("a"), 0xE40C292Cu);
  }

#endif
